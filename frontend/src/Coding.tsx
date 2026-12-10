import { useEffect, useMemo, useRef, useState, type ComponentPropsWithoutRef, type ReactNode } from "react";
import { ApiError, api, fileOf, once, save } from "./api";
import { ask, get, savePrefs, set, toast, use } from "./state";
import { Dialog, Icon, Level as LevelBadge, Pager, fmt } from "./ui";
import type { Decision, Details, Level, Listing, Mode, SearchPage, SuggestResult, Suggestion, Term, UniqueTerm } from "./types";

type WorkTerm = UniqueTerm & { suggestion?: SuggestResult };
// The current flag rides on the open index signature; name it so comparisons stay typed.
type DecisionRow = Decision & { llt_is_current?: string };
type StatusFilter = "all" | Decision["status"] | "no_match" | "batch_exact";
type ExportKind = "coded" | "exceptions";

interface ExportTicket {
  kind: ExportKind;
  required: ExportKind[];
  session: string;
  revision: number;
}

interface SuggestBatch {
  version: string;
  source_signature: string;
  suggestions: Record<string, SuggestResult>;
}

interface RecodeHit {
  level: "LLT" | "PT";
  code: string;
  en_name: string;
  zh_name: string;
  is_current: string;
}

interface VerifiedPair {
  level: "LLT" | "PT";
  code: string;
  en_name: string;
  zh_name: string;
  is_current: string;
  pt_code: string;
  pt_zh: string;
  pt_en: string;
  primary_soc?: string;
  pairedCurrentLlts?: Term[];
}

const LEGACY_STORAGE_KEYS = ["meddra.coding.session.v1", "meddra.coding.session.v2"];
const SUGGEST_CHUNK_SIZE = 500;
const PAGE_SIZES = [50, 100, 200];

const STATUS_LABEL: Record<Decision["status"], string> = { pending: "待人工确认", accepted: "人工接受", edited: "人工改码", rejected: "人工拒绝" };
const STATUS_TAG: Record<Decision["status"], string> = { pending: "tag", accepted: "tag ok", edited: "tag info", rejected: "tag risk" };
const TYPE_TAG: Record<string, string> = { AE: "tag info", MH: "tag ok", CM: "tag accent", AH: "tag warn" };
const MATCH_TAG: Record<string, string> = { exact: "tag ok", lexical: "tag warn", contains: "tag warn", alias: "tag warn", synonym: "tag info" };

const newSessionId = () => `cs-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
const keyOf = (item: UniqueTerm) => `${item.coding_type}|${item.term}`;
const messageOf = (error: unknown) => (error instanceof Error ? error.message : "操作失败");
const slugOf = (version: string) => version.replace(/[^0-9A-Za-z._-]+/g, "_");
const stemOf = (filename: string) => (filename || "listing").replace(/\.[^.]+$/, "");

// The Mac app (WKWebView) reports native save results through window events; a plain browser downloads silently.
const isNativeWkWebView = () => {
  const agent = navigator.userAgent;
  return Boolean(window.webkit?.messageHandlers) && agent.includes("Safari") && !agent.includes("Chrome");
};

function displayName(item: { en_name?: string; zh_name?: string } | null | undefined, mode: Mode): string {
  if (!item) return "";
  const zh = item.zh_name || "", en = item.en_name || "";
  if (mode === "en") return en || zh;
  if (mode === "zh") return zh || en;
  return zh && en && zh !== en ? `${zh} / ${en}` : zh || en;
}

const hasCaseDifference = (verbatim: string, item?: { en_name?: string } | null) => {
  const text = (verbatim || "").trim(), en = (item?.en_name || "").trim();
  return Boolean(text && en) && text.toLowerCase() === en.toLowerCase() && text !== en;
};

const hasExactLiteralMatch = (verbatim: string, item?: { zh_name?: string; en_name?: string } | null) => {
  if (!item) return false;
  const text = (verbatim || "").trim();
  return Boolean(text) && (text === (item.zh_name || "").trim() || text === (item.en_name || "").trim());
};

// Batch exact accept is gated to one letter-for-letter current LLT candidate pointing at a single parent PT.
function isStrictBatchExactEligible(item: WorkTerm): boolean {
  const result = item.suggestion;
  const best = result?.best;
  if (!best || best.level !== "LLT" || best.is_current !== "Y") return false;
  if (best.match_type !== "exact" || (best.score ?? 0) < 99 || !hasExactLiteralMatch(item.term, best)) return false;
  const ptCode = result?.pt?.code || best.pt?.code || best.parent_code;
  if (!ptCode) return false;
  const candidates = result?.candidates?.length ? result.candidates : [best];
  const literalCurrentLlts = candidates.filter((row) => row.level === "LLT" && row.is_current === "Y" && hasExactLiteralMatch(item.term, row));
  const parentPts = new Set(
    candidates
      .filter((row) => (row.score ?? 0) >= 99 && hasExactLiteralMatch(item.term, row))
      .map((row) => (row.level === "PT" ? row.code : row.pt?.code || row.parent_code || ptCode))
      .filter(Boolean),
  );
  return literalCurrentLlts.length === 1 && parentPts.size === 1;
}

// Accepted or edited with a complete current LLT: the only rows that may enter the official export.
const confirmedRow = (decision?: DecisionRow) =>
  Boolean((decision?.status === "accepted" || decision?.status === "edited") && decision?.pt_code && decision?.llt_code && decision?.llt_is_current === "Y");

// A decision straight from a suggestion; validate replaces the names with the canonical ones.
function decisionFromSuggestion(item: Suggestion, pt: Suggestion | null | undefined, version: string, identity: string, status: Decision["status"], source: string): DecisionRow {
  const now = new Date().toISOString();
  if (item.level === "PT") {
    return { status, source, meddra_version: version, source_identity: identity, updated_at: now, pt_code: item.code, pt_zh: item.zh_name || "", pt_en: item.en_name || "", llt_code: "", llt_zh: "", llt_en: "", llt_is_current: "" };
  }
  return {
    status, source, meddra_version: version, source_identity: identity, updated_at: now,
    llt_code: item.code, llt_zh: item.zh_name || "", llt_en: item.en_name || "", llt_is_current: item.is_current || "",
    pt_code: pt?.code || item.parent_code || "", pt_zh: pt?.zh_name || "", pt_en: pt?.en_name || "",
  };
}

/** A coding-review banner; `kind` is one of warn / risk, `alert` switches the ARIA role. */
function Banner({ kind = "", alert, children }: { kind?: string; alert?: boolean; children: ReactNode }) {
  return <div className={`banner${kind ? ` ${kind}` : ""}`} role={alert ? "alert" : "status"}>{children}</div>;
}

/** A .btn with an optional leading icon; `sm` and `kind` map to the shared classes. */
function Btn({ kind = "", icon, spin, sm, children, ...rest }: { kind?: string; icon?: string; spin?: boolean; sm?: boolean } & ComponentPropsWithoutRef<"button">) {
  return (
    <button {...rest} className={`btn${kind ? ` ${kind}` : ""}${sm ? " sm" : ""}`}>
      {icon && <Icon name={icon} size={sm ? 11 : 14} className={spin ? "spin" : ""} />}
      {children}
    </button>
  );
}

/** The verified PT + current LLT pair of the recode dialog, with a switch between sibling LLTs. */
function PairBlock({ picked, verifying, mode, pickLlt }: { picked: VerifiedPair | null; verifying: boolean; mode: Mode; pickLlt: (code: string) => void }) {
  if (!picked) return <span className="muted small">请先在上方点选一条经过词典验证的 PT 或 LLT。</span>;
  const siblings = picked.pairedCurrentLlts && picked.pairedCurrentLlts.length > 1 ? picked.pairedCurrentLlts : null;
  return (
    <div className="recode-pair-grid">
      <div>
        <span className="muted small">PT（首选语）</span>
        <div><strong className="num">{picked.pt_code}</strong> {displayName({ zh_name: picked.pt_zh, en_name: picked.pt_en }, mode)}</div>
      </div>
      <div>
        <span className="muted small">LLT（低位语 · 必须为当前术语）</span>
        <div>
          <strong className="num">{picked.code}</strong> {displayName({ zh_name: picked.zh_name, en_name: picked.en_name }, mode)} <span className="tag ok">当前 LLT</span>
        </div>
        {siblings && (
          <select className="input" aria-label="切换该 PT 下的当前 LLT" value={picked.code} onChange={(event) => pickLlt(event.target.value)}>
            {siblings.map((child) => (
              <option key={child.code} value={child.code}>{child.code} · {displayName(child, mode)}</option>
            ))}
          </select>
        )}
      </div>
      {picked.primary_soc && (
        <div>
          <span className="muted small">主 SOC</span>
          <div>{picked.primary_soc}</div>
        </div>
      )}
    </div>
  );
}

export default function Coding({ onOpenDetail }: { onOpenDetail: (level: Level, code: string) => void }): JSX.Element {
  const dictionary = use((state) => state.dictionary);
  const index = use((state) => state.index);
  const liveVersion = use((state) => state.version) || dictionary?.version || "";
  const liveIdentity = dictionary?.source_signature || "";
  const mode = use((state) => state.mode);
  const versionReady = Boolean(dictionary) && index?.state === "ready";

  // Volatile in-memory session only: drafts never reach localStorage, and legacy keys are purged on mount.
  const [sessionId, setSessionId] = useState(newSessionId);
  const [boundVersion, setBoundVersion] = useState("");
  const [boundIdentity, setBoundIdentity] = useState("");
  const [filename, setFilename] = useState("");
  const [stats, setStats] = useState<Listing["stats"] | null>(null);
  const [targets, setTargets] = useState<Listing["coding_targets"]>([]);
  const [terms, setTerms] = useState<WorkTerm[]>([]);
  const [decisions, setDecisions] = useState<Record<string, DecisionRow>>({});
  const [dirty, setDirty] = useState(false);
  const [awaitingNativeSave, setAwaitingNativeSave] = useState(false);
  const [lastExportedAt, setLastExportedAt] = useState("");

  const [importing, setImporting] = useState(false);
  const [suggesting, setSuggesting] = useState(false);
  const [progress, setProgress] = useState<{ completedTerms: number; totalTerms: number } | null>(null);
  const [failedTerms, setFailedTerms] = useState<string[]>([]);
  const [exporting, setExporting] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [dragOver, setDragOver] = useState(false);

  const [filterText, setFilterText] = useState("");
  const [filterStatus, setFilterStatus] = useState<StatusFilter>("all");
  const [filterType, setFilterType] = useState("all");
  const [page, setPage] = useState(1);
  const [pageSize, setPageSize] = useState(100);

  const [pasteText, setPasteText] = useState("");
  const [showPasteBox, setShowPasteBox] = useState(false);

  const [recodeTarget, setRecodeTarget] = useState<WorkTerm | null>(null);
  const [recodeQuery, setRecodeQuery] = useState("");
  const [recodeLevels, setRecodeLevels] = useState<Array<"LLT" | "PT">>(["LLT", "PT"]);
  const [recodeSearching, setRecodeSearching] = useState(false);
  const [recodeVerifying, setRecodeVerifying] = useState(false);
  const [recodeResults, setRecodeResults] = useState<RecodeHit[]>([]);
  const [recodePicked, setRecodePicked] = useState<VerifiedPair | null>(null);
  const [recodeNote, setRecodeNote] = useState("");
  const [recodeError, setRecodeError] = useState("");

  const fileInputRef = useRef<HTMLInputElement | null>(null);
  const sessionIdRef = useRef(sessionId);
  const versionRef = useRef(liveVersion);
  const identityRef = useRef(liveIdentity);
  const suggestSeqRef = useRef(0);
  const suggestAbortRef = useRef<AbortController | null>(null);
  const decisionRequests = useRef(new Map<string, symbol>());
  const recodeAbortRef = useRef<AbortController | null>(null);
  const recodeReqRef = useRef(0);
  const pendingNativeExportRef = useRef<{ url: string; ticket: ExportTicket } | null>(null);
  const revisionRef = useRef(0);
  const savedKindsRef = useRef(new Set<ExportKind>());

  sessionIdRef.current = sessionId;
  versionRef.current = liveVersion;
  identityRef.current = liveIdentity;

  useEffect(() => {
    for (const key of LEGACY_STORAGE_KEYS) {
      try {
        localStorage.removeItem(key);
      } catch {
        /* storage may be blocked; the drafts are memory-only anyway */
      }
    }
  }, []);

  const effectiveVersion = boundVersion || liveVersion;
  const effectiveIdentity = boundIdentity || liveIdentity;
  const versionChanged = Boolean(boundVersion && liveVersion && boundVersion !== liveVersion);
  const sourceChanged = Boolean(boundIdentity && liveIdentity && !versionChanged && boundIdentity !== liveIdentity);
  const contextUnverified = terms.length > 0 && (!versionReady || !boundVersion || !liveVersion || !boundIdentity || !liveIdentity);
  const locked = versionChanged || sourceChanged || contextUnverified;
  const refuse = (message: string) => toast(message, true);

  const typeOptions = useMemo(() => Array.from(new Set(terms.map((item) => item.coding_type))).sort(), [terms]);

  const summary = useMemo(() => {
    let accepted = 0, edited = 0, rejected = 0, pending = 0, noMatch = 0, exactBatchEligible = 0, batchAcceptedCount = 0, exportableConfirmed = 0;
    terms.forEach((item) => {
      const decision = decisions[keyOf(item)];
      const status = decision?.status || "pending";
      if (status === "accepted") accepted += 1;
      else if (status === "edited") edited += 1;
      else if (status === "rejected") rejected += 1;
      else pending += 1;
      if (status === "accepted" && decision?.source === "batch_exact") batchAcceptedCount += 1;
      if (!item.suggestion?.best) noMatch += 1;
      if (status === "pending" && isStrictBatchExactEligible(item)) exactBatchEligible += 1;
      if (confirmedRow(decision)) exportableConfirmed += 1;
    });
    return { accepted, edited, rejected, pending, noMatch, exactBatchEligible, batchAcceptedCount, exportableConfirmed };
  }, [terms, decisions]);

  // Tell the shell about unsaved work: the tab badge and the close/switch guards read this slice.
  const reportDirty = (dirty || awaitingNativeSave) && terms.length > 0;
  useEffect(() => {
    const current = get().coding;
    if (current.dirty !== reportDirty || current.pending !== summary.pending || current.total !== terms.length) {
      set({ coding: { dirty: reportDirty, pending: summary.pending, total: terms.length } });
    }
  }, [reportDirty, summary.pending, terms.length]);

  const visibleTerms = useMemo(() => {
    const query = filterText.trim().toLowerCase();
    return terms.filter((item) => {
      if (filterType !== "all" && item.coding_type !== filterType) return false;
      const decision = decisions[keyOf(item)];
      const status = decision?.status || "pending";
      if (filterStatus === "no_match") {
        if (item.suggestion?.best) return false;
      } else if (filterStatus === "batch_exact") {
        if (!(status === "accepted" && decision?.source === "batch_exact")) return false;
      } else if (filterStatus !== "all" && status !== filterStatus) {
        return false;
      }
      if (!query) return true;
      return [
        item.term, item.coding_type,
        item.suggestion?.best?.zh_name, item.suggestion?.best?.en_name, item.suggestion?.best?.code,
        item.suggestion?.pt?.zh_name, item.suggestion?.pt?.en_name, item.suggestion?.pt?.code,
        decision?.pt_code, decision?.pt_zh, decision?.pt_en, decision?.llt_code, decision?.llt_zh, decision?.llt_en, decision?.note,
      ].filter(Boolean).join(" ").toLowerCase().includes(query);
    });
  }, [terms, decisions, filterText, filterStatus, filterType]);

  const totalPages = Math.max(1, Math.ceil(visibleTerms.length / pageSize));
  const clampedPage = Math.min(page, totalPages);
  const pagedTerms = useMemo(() => visibleTerms.slice((clampedPage - 1) * pageSize, clampedPage * pageSize), [visibleTerms, clampedPage, pageSize]);

  useEffect(() => {
    setPage(1);
  }, [filterText, filterStatus, filterType, pageSize, sessionId]);

  // ---- export tickets: any decision change invalidates both files ---------------------------------

  const currentExport = (ticket: ExportTicket) => ticket.session === sessionIdRef.current && ticket.revision === revisionRef.current;

  function bumpRevision() {
    revisionRef.current += 1;
    savedKindsRef.current.clear();
    pendingNativeExportRef.current = null;
    setAwaitingNativeSave(false);
  }

  function markExportSaved(ticket: ExportTicket, native: boolean) {
    if (!currentExport(ticket)) return;
    savedKindsRef.current.add(ticket.kind);
    setDirty(ticket.required.some((kind) => !savedKindsRef.current.has(kind)));
    setLastExportedAt(new Date().toLocaleTimeString("zh-CN"));
    setNotice(native ? "文件已保存" : "已发起下载");
  }

  useEffect(() => {
    const handleNativeDownload = (event: Event) => {
      const pending = pendingNativeExportRef.current;
      if (!pending || pending.url !== (event as CustomEvent).detail) return;
      pendingNativeExportRef.current = null;
      URL.revokeObjectURL(pending.url);
      setAwaitingNativeSave(false);
      if (event.type === "meddra:native-download-saved") markExportSaved(pending.ticket, true);
      else if (currentExport(pending.ticket)) setNotice("保存未完成，可以重新导出");
    };
    window.addEventListener("meddra:native-download-saved", handleNativeDownload);
    window.addEventListener("meddra:native-download-cancelled", handleNativeDownload);
    return () => {
      window.removeEventListener("meddra:native-download-saved", handleNativeDownload);
      window.removeEventListener("meddra:native-download-cancelled", handleNativeDownload);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // ---- session lifecycle ---------------------------------------------------------------------------

  function startNewSession(params: { terms: WorkTerm[]; filename: string; stats: Listing["stats"] | null; targets: Listing["coding_targets"]; version: string; identity: string }) {
    suggestAbortRef.current?.abort();
    suggestAbortRef.current = null;
    suggestSeqRef.current += 1;
    bumpRevision();
    const freshId = newSessionId();
    sessionIdRef.current = freshId;
    setSessionId(freshId);
    setBoundVersion(params.version);
    setBoundIdentity(params.identity);
    setTerms(params.terms);
    setDecisions({});
    setFilename(params.filename);
    setStats(params.stats);
    setTargets(params.targets);
    setFailedTerms([]);
    setProgress(null);
    setLastExportedAt("");
    setDirty(params.terms.length > 0);
    setPage(1);
    return freshId;
  }

  async function runSuggest(options: { sourceTerms?: WorkTerm[]; filter?: string[]; targetVersion: string; targetIdentity: string; targetSessionId: string }) {
    const names = Array.from(new Set((options.filter?.length ? options.filter : (options.sourceTerms ?? terms).map((item) => item.term)).filter(Boolean)));
    if (!names.length) return;
    if (!versionReady) {
      setError("MedDRA 词典索引尚未就绪，请等待索引完成后再执行自动建议。");
      return;
    }
    suggestAbortRef.current?.abort();
    const controller = new AbortController();
    suggestAbortRef.current = controller;
    const seq = ++suggestSeqRef.current;
    const chunks: string[][] = [];
    for (let at = 0; at < names.length; at += SUGGEST_CHUNK_SIZE) chunks.push(names.slice(at, at + SUGGEST_CHUNK_SIZE));
    setError("");
    setSuggesting(true);
    setFailedTerms([]);
    setProgress({ completedTerms: 0, totalTerms: names.length });
    const collected: Record<string, SuggestResult> = {};
    const failed: string[] = [];
    let done = 0;
    try {
      for (let at = 0; at < chunks.length; at += 1) {
        if (seq !== suggestSeqRef.current || options.targetSessionId !== sessionIdRef.current) return;
        if (controller.signal.aborted) break;
        setProgress({ completedTerms: done, totalTerms: names.length });
        try {
          const data = await once<SuggestBatch>("POST", "/api/coding/suggest", {}, { terms: chunks[at], version: options.targetVersion || null, mode, limit_per_term: 5 }, controller.signal);
          if (seq !== suggestSeqRef.current || options.targetSessionId !== sessionIdRef.current) return;
          if (data.version !== options.targetVersion || data.source_signature !== options.targetIdentity || identityRef.current !== options.targetIdentity) {
            setError("词典版本或索引已变更，请重新生成候选后再审阅。");
            return;
          }
          Object.assign(collected, data.suggestions || {});
        } catch (batchError) {
          if ((batchError as DOMException)?.name === "AbortError") break;
          failed.push(...chunks[at]);
        }
        done += chunks[at].length;
        setProgress({ completedTerms: done, totalTerms: names.length });
      }
      if (seq !== suggestSeqRef.current || options.targetSessionId !== sessionIdRef.current) return;
      setTerms((current) => (current.length ? current : options.sourceTerms ?? []).map((item) => ({ ...item, suggestion: collected[item.term] || item.suggestion })));
      setFailedTerms(failed);
      const matched = Object.values(collected).filter((item) => item?.best).length;
      if (controller.signal.aborted) setNotice(`已取消后续建议，保留 ${Object.keys(collected).length} 个已完成的术语。`);
      else if (!failed.length) setNotice(`已在 MedDRA ${options.targetVersion} 生成 ${Object.keys(collected).length} 个术语参考建议（命中 ${matched} 个；全部待人工确认）`);
    } finally {
      if (suggestAbortRef.current === controller) suggestAbortRef.current = null;
      if (seq === suggestSeqRef.current) setSuggesting(false);
    }
  }

  // ---- import --------------------------------------------------------------------------------------

  async function executeImportFile(file: File) {
    setError("");
    setNotice("");
    const requestedVersion = versionRef.current;
    const requestedIdentity = identityRef.current;
    if (!versionReady || !requestedVersion || !requestedIdentity) {
      setError("当前 MedDRA 词典版本或索引来源尚未就绪，请先等待索引完成后再导入 Data Listing。");
      return;
    }
    setImporting(true);
    try {
      // Raw bytes go straight to the parser; only the file name rides in the query string.
      const response = await fetch(`/api/coding/import?filename=${encodeURIComponent(file.name)}`, { method: "POST", body: file, cache: "no-store" });
      if (!response.ok) throw new ApiError(response.status, await response.json().catch(() => null));
      const parsed = (await response.json()) as Listing;
      const freshId = startNewSession({ terms: parsed.unique_terms, filename: parsed.filename, stats: parsed.stats, targets: parsed.coding_targets, version: requestedVersion, identity: requestedIdentity });
      setShowPasteBox(false);
      setNotice(`已导入 ${parsed.stats.data_rows} 行（${parsed.stats.target_count} 个待编码列，${parsed.stats.unique_term_count} 个唯一术语），全部处于“待人工确认”`);
      if (parsed.stats.unique_term_count > 0) {
        await runSuggest({ sourceTerms: parsed.unique_terms, targetVersion: requestedVersion, targetIdentity: requestedIdentity, targetSessionId: freshId });
      }
    } catch (importError) {
      setError(messageOf(importError));
    } finally {
      setImporting(false);
      if (fileInputRef.current) fileInputRef.current.value = "";
    }
  }

  async function handleImportClick() {
    if ((dirty || awaitingNativeSave) && terms.length > 0) {
      const ok = await ask({
        title: "替换当前编码会话？",
        body: `当前内存会话（${filename || "未命名"}，绑定 MedDRA ${effectiveVersion || "当前"}）存在尚未导出的审阅草稿。导入新 Listing 将开启新会话并丢弃未导出的草稿。`,
        warning: "建议先导出正式编码清单或异常清单，再导入新文件。",
        actions: [{ label: "继续选择文件", kind: "danger", value: true }],
      });
      if (!ok) return;
    }
    fileInputRef.current?.click();
  }

  async function executePasteDryRun() {
    const requestedVersion = versionRef.current;
    const requestedIdentity = identityRef.current;
    if (!versionReady || !requestedVersion || !requestedIdentity) {
      setError("当前 MedDRA 词典版本或索引来源尚未就绪，请等待索引完成后再执行干跑。");
      return;
    }
    const lines = pasteText.split(/[\n,，;；\t]+/).map((line) => line.trim()).filter(Boolean);
    if (!lines.length) {
      setError("请先粘贴术语列表（每行一个，或用逗号分隔）");
      return;
    }
    const pasted = new Map<string, WorkTerm>();
    lines.forEach((term, position) => {
      const occurrence = { sheet: "粘贴列表", column: "verbatim", excel_row: position + 1 };
      const previous = pasted.get(term);
      if (previous) {
        previous.count += 1;
        previous.occurrences.push(occurrence);
      } else {
        pasted.set(term, { term, coding_type: "AE", count: 1, occurrences: [occurrence] });
      }
    });
    const nextTerms = [...pasted.values()];
    const freshId = startNewSession({
      terms: nextTerms,
      filename: `粘贴列表-${nextTerms.length}词`,
      stats: { sheet_count: 1, data_rows: lines.length, target_count: 1, unique_term_count: nextTerms.length, occurrence_count: lines.length },
      targets: [{ sheet: "粘贴列表", column: "verbatim", coding_type: "AE", row_count: lines.length, non_empty_count: lines.length }],
      version: requestedVersion,
      identity: requestedIdentity,
    });
    setShowPasteBox(false);
    setError("");
    setNotice(`已载入 ${nextTerms.length} 个唯一术语，正在基于 MedDRA ${requestedVersion} 生成参考建议`);
    await runSuggest({ sourceTerms: nextTerms, targetVersion: requestedVersion, targetIdentity: requestedIdentity, targetSessionId: freshId });
  }

  async function runPasteDryRun() {
    if ((dirty || awaitingNativeSave) && terms.length > 0) {
      const ok = await ask({
        title: "覆盖当前未导出会话？",
        body: "执行粘贴列表干跑将新建编码会话，并替换当前尚未导出的 Listing 审阅结果。",
        actions: [{ label: "确认新建干跑", kind: "danger", value: true }],
      });
      if (!ok) return;
    }
    await executePasteDryRun();
  }

  async function rebindAndResuggest() {
    if (!versionReady || !liveVersion || !liveIdentity) {
      refuse("请先等待当前 MedDRA 版本索引就绪");
      return;
    }
    const ok = await ask({
      title: `切换到 MedDRA ${liveVersion} 并重置建议？`,
      body: `当前会话绑定在 MedDRA ${boundVersion || "旧版本"}。切换到当前词典状态会把现有人工决定全部重置为“待人工确认”，并用当前索引重新生成参考建议，防止跨版本/跨来源混码。`,
      actions: [{ label: `确认重置并在 ${liveVersion} 重跑`, kind: "primary", value: true }],
    });
    if (!ok) return;
    const cleared = terms.map((item) => ({ ...item, suggestion: undefined }));
    const freshId = startNewSession({ terms: cleared, filename, stats, targets, version: liveVersion, identity: liveIdentity });
    void runSuggest({ sourceTerms: cleared, targetVersion: liveVersion, targetIdentity: liveIdentity, targetSessionId: freshId });
  }

  async function clearSession() {
    const doClear = () => {
      suggestAbortRef.current?.abort();
      suggestAbortRef.current = null;
      suggestSeqRef.current += 1;
      bumpRevision();
      setSessionId(newSessionId());
      setBoundVersion("");
      setBoundIdentity("");
      setTerms([]);
      setDecisions({});
      setStats(null);
      setTargets([]);
      setFilename("");
      setNotice("");
      setError("");
      setDirty(false);
      setLastExportedAt("");
      setFailedTerms([]);
      setProgress(null);
      setShowPasteBox(false);
    };
    if ((dirty || awaitingNativeSave) && terms.length > 0) {
      const ok = await ask({
        title: "清空当前编码会话？",
        body: "当前列表存在尚未导出的审阅决定，清空后将不可恢复。",
        actions: [{ label: "确认清空", kind: "danger", value: true }],
      });
      if (!ok) return;
    }
    doClear();
  }

  // ---- decisions ------------------------------------------------------------------------------------

  function applyDecision(item: WorkTerm, decision: DecisionRow) {
    if (locked) {
      refuse("当前词典版本或来源索引未验证或已变更，请先切回原版本或重置后重跑建议");
      return;
    }
    bumpRevision();
    decisionRequests.current.delete(keyOf(item));
    setDecisions((previous) => ({ ...previous, [keyOf(item)]: decision }));
    setDirty(true);
  }

  async function validateDecision(key: string, decision: DecisionRow, targetVersion: string, targetIdentity: string): Promise<DecisionRow> {
    const data = await once<{ results: Record<string, { ok: boolean; reason?: string; codes?: Partial<DecisionRow> }> }>(
      "POST", "/api/coding/validate", {}, { version: targetVersion, source_signature: targetIdentity, decisions: { [key]: decision } },
    );
    const checked = data.results?.[key];
    if (!checked?.ok || !checked.codes) throw new Error(checked?.reason || "编码校验未通过");
    return { ...decision, ...checked.codes };
  }

  async function confirmCandidate(item: WorkTerm, candidate?: Suggestion | null, alternative = false) {
    if (locked || !candidate) return;
    if (candidate.level === "PT") {
      openRecodeModal(item, candidate.code);
      return;
    }
    if (candidate.level !== "LLT" || candidate.is_current !== "Y") {
      refuse("请选择当前 LLT。");
      return;
    }
    const session = sessionIdRef.current;
    const key = keyOf(item);
    const mark = Symbol();
    decisionRequests.current.set(key, mark);
    const directPt = candidate.pt || (item.suggestion?.pt?.code === candidate.parent_code ? item.suggestion?.pt : null);
    const decision = decisionFromSuggestion(candidate, directPt, boundVersion, boundIdentity, alternative ? "edited" : "accepted", alternative ? "candidate" : "accept_best");
    try {
      const checked = await validateDecision(key, decision, boundVersion, boundIdentity);
      if (session !== sessionIdRef.current || identityRef.current !== boundIdentity || decisionRequests.current.get(key) !== mark) return;
      applyDecision(item, checked);
    } catch (checkError) {
      if (session === sessionIdRef.current && decisionRequests.current.get(key) === mark) refuse(messageOf(checkError));
    } finally {
      if (decisionRequests.current.get(key) === mark) decisionRequests.current.delete(key);
    }
  }

  const rejectTerm = (item: WorkTerm) =>
    applyDecision(item, { status: "rejected", source: "rejected", meddra_version: effectiveVersion, source_identity: effectiveIdentity, note: decisions[keyOf(item)]?.note || "", updated_at: new Date().toISOString() });

  const resetTerm = (item: WorkTerm) => applyDecision(item, { status: "pending", source: "pending", updated_at: new Date().toISOString() });

  function executeBatchExactAccept() {
    if (locked) {
      refuse("当前词典版本或来源索引已变更，请先切回原版本或重置后重跑建议");
      return;
    }
    const next = { ...decisions };
    let count = 0;
    terms.forEach((item) => {
      const key = keyOf(item);
      const status = next[key]?.status;
      if (status === "accepted" || status === "edited" || status === "rejected" || !item.suggestion?.best || !isStrictBatchExactEligible(item)) return;
      next[key] = decisionFromSuggestion(item.suggestion.best, item.suggestion.pt, boundVersion || effectiveVersion, boundIdentity || effectiveIdentity, "accepted", "batch_exact");
      count += 1;
    });
    bumpRevision();
    setDecisions(next);
    setDirty(true);
    setFilterStatus("batch_exact");
    toast(`已人工批量确认 ${count} 个同字面唯一当前精确匹配，已切至可回看筛选`);
  }

  async function requestBatchExactAccept() {
    if (locked) {
      refuse("当前词典版本或来源索引已变更，请先切回原版本或重置后重跑建议");
      return;
    }
    const eligibleItems = terms.filter((item) => {
      const status = decisions[keyOf(item)]?.status;
      return status !== "accepted" && status !== "edited" && status !== "rejected" && isStrictBatchExactEligible(item);
    });
    if (!eligibleItems.length) {
      refuse("没有符合“同字面·唯一·当前·已验证父PT”条件的待审条目");
      return;
    }
    const preview = eligibleItems.slice(0, 5).map((item) => item.term).join("、");
    const ok = await ask({
      title: `确认批量接受 ${eligibleItems.length} 个精确匹配？`,
      body: `仅包含同时满足【同字面（区分大小写）·唯一候选·当前术语·已验证父级PT】的条目（示例：${preview}${eligibleItems.length > 5 ? " 等" : ""}）。非当前 LLT、大小写差异、多候选或无父级 PT 的条目已自动排除。`,
      warning: "确认后可通过状态筛选“仅看批量精确确认”逐条回看或改码。",
      actions: [{ label: `确认接受 ${eligibleItems.length} 条并回看`, kind: "primary", value: true }],
    });
    if (ok) executeBatchExactAccept();
  }

  // ---- manual recode --------------------------------------------------------------------------------

  function openRecodeModal(item: WorkTerm, query = item.term) {
    if (locked) {
      refuse("当前词典版本或来源索引已变更，请先切回原版本或重置后重跑建议");
      return;
    }
    const existing = decisions[keyOf(item)];
    setRecodeTarget(item);
    setRecodeQuery(query);
    setRecodeLevels(["LLT", "PT"]);
    setRecodeResults([]);
    setRecodeError("");
    setRecodeNote(existing?.note || "");
    setRecodePicked(
      existing?.pt_code
        ? {
            level: existing.llt_code ? "LLT" : "PT",
            code: existing.llt_code || existing.pt_code,
            en_name: (existing.llt_code ? existing.llt_en : existing.pt_en) || "",
            zh_name: (existing.llt_code ? existing.llt_zh : existing.pt_zh) || "",
            is_current: existing.llt_is_current || "Y",
            pt_code: existing.pt_code, pt_zh: existing.pt_zh || "", pt_en: existing.pt_en || "",
          }
        : null,
    );
    if (versionReady && effectiveVersion) void searchInRecode(query, ["LLT", "PT"], effectiveVersion);
  }

  function closeRecodeModal() {
    recodeReqRef.current += 1;
    setRecodeVerifying(false);
    setRecodeSearching(false);
    recodeAbortRef.current?.abort();
    recodeAbortRef.current = null;
    setRecodeTarget(null);
    setRecodePicked(null);
    setRecodeResults([]);
    setRecodeError("");
  }

  function toggleRecodeLevel(level: "LLT" | "PT") {
    const next = recodeLevels.includes(level) && recodeLevels.length > 1 ? recodeLevels.filter((item) => item !== level) : recodeLevels.includes(level) ? recodeLevels : [...recodeLevels, level];
    setRecodeLevels(next);
    void searchInRecode(recodeQuery, next);
  }

  const toHit = (row: { level: string; code: string; en_name: string; zh_name: string; is_current: string }): RecodeHit =>
    ({ level: row.level as "LLT" | "PT", code: row.code, en_name: row.en_name, zh_name: row.zh_name, is_current: row.is_current });

  async function searchInRecode(text = recodeQuery, levels = recodeLevels, targetVersion = effectiveVersion) {
    const query = text.trim();
    if (!query) return;
    if (!targetVersion || !versionReady) {
      setRecodeError("当前词典版本尚未就绪，无法检索核对术语。");
      return;
    }
    recodeAbortRef.current?.abort();
    const controller = new AbortController();
    recodeAbortRef.current = controller;
    const reqId = ++recodeReqRef.current;
    setRecodeSearching(true);
    setRecodeError("");
    try {
      if (/^\d{2,}$/.test(query)) {
        const data = await api<{ code: string; matches: Details[] }>("GET", `/api/code/${encodeURIComponent(query)}`, { version: targetVersion }, undefined, controller.signal);
        if (reqId !== recodeReqRef.current) return;
        setRecodeResults((data.matches || []).filter((match) => match.term && (match.term.level === "PT" || match.term.level === "LLT")).map((match) => toHit(match.term)));
        return;
      }
      const data = await api<SearchPage>(
        "POST", "/api/search", {},
        { query, version: targetVersion, mode, levels, soc_codes: [], include_synonyms: true, ignore_diacritics: true, include_non_current: true, limit_per_group: 25, offset_per_group: 0 },
        controller.signal,
      );
      if (reqId !== recodeReqRef.current) return;
      setRecodeResults(data.groups.flatMap((group) => group.results).filter((hit) => hit.level === "LLT" || hit.level === "PT").map(toHit));
    } catch (searchError) {
      if ((searchError as DOMException)?.name !== "AbortError" && reqId === recodeReqRef.current) setRecodeError(messageOf(searchError));
    } finally {
      if (reqId === recodeReqRef.current) setRecodeSearching(false);
    }
  }

  async function verifyAndPickRecodeTerm(level: "LLT" | "PT", code: string) {
    if (!effectiveVersion) return;
    const reqId = ++recodeReqRef.current;
    setRecodeVerifying(true);
    setRecodeError("");
    try {
      const data = await api<Details>("GET", `/api/details/${level}/${encodeURIComponent(code)}`, { version: effectiveVersion });
      if (reqId !== recodeReqRef.current) return;
      const term = data.term;
      if (!data.found || !term) {
        setRecodeError(`在 MedDRA ${effectiveVersion} 中未找到 ${level} ${code}`);
        return;
      }
      const primary = data.hierarchies.find((row) => row.primary_soc === "Y") || data.hierarchies[0];
      const primarySoc = primary ? displayName({ en_name: primary.en_soc_name, zh_name: primary.zh_soc_name }, mode) : undefined;
      if (term.level === "PT") {
        // The children of the PT are already in this answer: prefer the same-code LLT, then the same English name.
        const currentLlts = data.children.filter((child) => child.level === "LLT" && child.is_current === "Y");
        const preferred = currentLlts.find((child) => child.code === term.code) || currentLlts.find((child) => (child.en_name || "").toLowerCase() === (term.en_name || "").toLowerCase()) || null;
        if (!currentLlts.length || !preferred) {
          setRecodePicked(null);
          setRecodeError(`PT ${term.code} 下未找到任何当前 (Current) LLT，请直接检索并选择当前 LLT。`);
          return;
        }
        setRecodePicked({ level: "LLT", code: preferred.code, en_name: preferred.en_name || "", zh_name: preferred.zh_name || "", is_current: "Y", pt_code: term.code, pt_zh: term.zh_name, pt_en: term.en_name, primary_soc: primarySoc, pairedCurrentLlts: currentLlts });
        return;
      }
      if (term.is_current !== "Y") {
        setRecodePicked(null);
        setRecodeError(`LLT ${term.code}（${displayName(term, mode)}）为非当前术语 (Non-current)，按规范不可确认为正式编码；请选择同一父级 PT 下的当前 LLT。`);
        return;
      }
      let ptCode = primary?.pt_code || term.parent_code || "";
      let ptZh = primary?.zh_pt_name || "";
      let ptEn = primary?.en_pt_name || "";
      if (ptCode && !ptZh && !ptEn) {
        const ptDetail = await api<Details>("GET", `/api/details/PT/${encodeURIComponent(ptCode)}`, { version: effectiveVersion });
        if (reqId !== recodeReqRef.current) return;
        if (ptDetail.found && ptDetail.term) {
          ptCode = ptDetail.term.code;
          ptZh = ptDetail.term.zh_name;
          ptEn = ptDetail.term.en_name;
        }
      }
      if (!ptCode) {
        setRecodePicked(null);
        setRecodeError(`LLT ${term.code} 缺少有效父级 PT，无法保存不一致编码。`);
        return;
      }
      setRecodePicked({ level: "LLT", code: term.code, en_name: term.en_name, zh_name: term.zh_name, is_current: "Y", pt_code: ptCode, pt_zh: ptZh, pt_en: ptEn, primary_soc: primarySoc });
    } catch (verifyError) {
      if (reqId === recodeReqRef.current) {
        setRecodeError(verifyError instanceof ApiError && verifyError.status === 404 ? `在 MedDRA ${effectiveVersion} 中未找到 ${level} ${code}` : messageOf(verifyError));
      }
    } finally {
      if (reqId === recodeReqRef.current) setRecodeVerifying(false);
    }
  }

  const pickCurrentLlt = (code: string) => {
    const chosen = recodePicked?.pairedCurrentLlts?.find((child) => child.code === code);
    if (chosen && recodePicked) setRecodePicked({ ...recodePicked, code: chosen.code, en_name: chosen.en_name || "", zh_name: chosen.zh_name || "", is_current: "Y" });
  };

  async function saveManualRecode() {
    if (locked) {
      refuse("当前词典版本或来源索引未验证或已变更，请先切回原版本或重置后重跑建议");
      return;
    }
    if (!recodeTarget || !recodePicked || !recodePicked.pt_code || !recodePicked.code || recodePicked.is_current !== "Y") {
      setRecodeError("正式编码必须包含有效的当前 (Current) LLT 与对应父级 PT。");
      return;
    }
    const session = sessionIdRef.current;
    const reqId = ++recodeReqRef.current;
    const targetVersion = boundVersion || effectiveVersion;
    const targetIdentity = boundIdentity || effectiveIdentity;
    const key = keyOf(recodeTarget);
    const decision: DecisionRow = {
      status: "edited", source: "manual_edit", meddra_version: targetVersion, source_identity: targetIdentity, updated_at: new Date().toISOString(),
      pt_code: recodePicked.pt_code, pt_zh: recodePicked.pt_zh, pt_en: recodePicked.pt_en,
      llt_code: recodePicked.code, llt_zh: recodePicked.zh_name, llt_en: recodePicked.en_name, llt_is_current: "Y",
      note: recodeNote.trim(),
    };
    setRecodeVerifying(true);
    setRecodeError("");
    try {
      const checked = await validateDecision(key, decision, targetVersion, targetIdentity);
      if (reqId !== recodeReqRef.current || session !== sessionIdRef.current || identityRef.current !== targetIdentity) return;
      applyDecision(recodeTarget, checked);
      toast(`已人工改码为 LLT ${recodePicked.code}（PT ${recodePicked.pt_code}）`);
      closeRecodeModal();
    } catch (saveError) {
      if (reqId === recodeReqRef.current) setRecodeError(messageOf(saveError));
    } finally {
      if (reqId === recodeReqRef.current) setRecodeVerifying(false);
    }
  }

  // ---- exports --------------------------------------------------------------------------------------

  function beginExport(kind: ExportKind): ExportTicket {
    const required: ExportKind[] = [];
    if (summary.exportableConfirmed) required.push("coded");
    if (terms.length > summary.exportableConfirmed) required.push("exceptions");
    return { kind, required, revision: revisionRef.current, session: sessionIdRef.current };
  }

  function submitDownload(name: string, blob: Blob, ticket: ExportTicket) {
    if (!currentExport(ticket)) throw new Error("审阅内容已更新，请重新导出。");
    const url = save(blob, name, 120000);
    if (isNativeWkWebView()) {
      pendingNativeExportRef.current = { url, ticket };
      setAwaitingNativeSave(true);
    } else {
      markExportSaved(ticket, false);
    }
  }

  const exportBlocked = () => locked || !versionReady || !boundVersion || liveVersion !== boundVersion || !boundIdentity || liveIdentity !== boundIdentity;

  async function executeOfficialExport() {
    if (exportBlocked()) {
      setError("当前词典版本或来源索引未验证/已变更，已阻止旧决定导出，请切回原版本或重置后重跑建议。");
      return;
    }
    const ticket = beginExport("coded");
    const confirmedTerms = terms.filter((item) => {
      const decision = decisions[keyOf(item)];
      return Boolean(confirmedRow(decision) && decision && decision.meddra_version === boundVersion && decision.source_identity === boundIdentity);
    });
    if (!confirmedTerms.length) {
      setError("尚无已人工确认（接受/改码）且当前 LLT 与父级 PT 完整一致的条目，无法导出正式编码清单。");
      return;
    }
    setError("");
    setExporting(true);
    const slug = slugOf(boundVersion);
    const stem = stemOf(filename);
    const versionedDecisions: Record<string, DecisionRow> = {};
    confirmedTerms.forEach((item) => {
      const decision = decisions[keyOf(item)];
      versionedDecisions[keyOf(item)] = { ...decision, note: [`MedDRA ${boundVersion}`, decision.note].filter(Boolean).join(" | ") };
    });
    try {
      const { blob } = await fileOf("/api/coding/export", {
        export_mode: "coded", dictionary_version: boundVersion, source_signature: boundIdentity,
        unique_terms: confirmedTerms, decisions: versionedDecisions, filename: `meddra_coded_v${slug}.csv`,
      });
      if (identityRef.current !== boundIdentity) throw new Error("词典索引已更新，请重新导出。");
      submitDownload(`meddra_coded_v${slug}_${stem}.csv`, blob, ticket);
    } catch (exportError) {
      setError(messageOf(exportError));
    } finally {
      setExporting(false);
    }
  }

  async function handleOfficialExportClick() {
    if (exportBlocked()) {
      setError("当前词典版本或索引来源未验证/已变更，已阻止跨版本或跨索引导出。");
      return;
    }
    const unconfirmedCount = terms.length - summary.exportableConfirmed;
    if (unconfirmedCount > 0) {
      const ok = await ask({
        title: "确认仅导出已人工确认条目？",
        body: `正式编码清单将仅包含 ${summary.exportableConfirmed} 个已人工接受或改码的条目（共 ${terms.length} 个唯一术语）。其余 ${unconfirmedCount} 个待审/已拒绝条目不会进入正式编码清单，可通过“导出异常清单”单独核查。`,
        actions: [{ label: `导出正式清单 (${summary.exportableConfirmed})`, kind: "primary", value: true }],
      });
      if (!ok) return;
    }
    await executeOfficialExport();
  }

  async function handleExceptionExportClick() {
    const ticket = beginExport("exceptions");
    const exceptionItems = terms.filter((item) => !confirmedRow(decisions[keyOf(item)]));
    if (!exceptionItems.length) {
      refuse("当前没有待审或已拒绝的异常条目");
      return;
    }
    const slug = slugOf(boundVersion || liveVersion || "meddra");
    const stem = stemOf(filename);
    // Suggestions are never exported as codes: only the review status and the note travel to the backend.
    const strippedTerms = exceptionItems.map(({ term, coding_type, count, occurrences }) => ({ term, coding_type, count, occurrences }));
    const strippedDecisions: Record<string, { status: Decision["status"]; note: string }> = {};
    exceptionItems.forEach((item) => {
      const decision = decisions[keyOf(item)];
      strippedDecisions[keyOf(item)] = { status: decision?.status === "rejected" ? "rejected" : "pending", note: decision?.note || "" };
    });
    setError("");
    setExporting(true);
    try {
      const { blob } = await fileOf("/api/coding/export", {
        export_mode: "exceptions", unique_terms: strippedTerms, decisions: strippedDecisions, filename: `meddra_exceptions_v${slug}.csv`,
      });
      submitDownload(`meddra_exceptions_v${slug}_${stem}.csv`, blob, ticket);
    } catch (exportError) {
      setError(messageOf(exportError));
    } finally {
      setExporting(false);
    }
  }

  // ---- render ---------------------------------------------------------------------------------------

  const statusFilters: [StatusFilter, string][] = [
    ["all", "全部状态"], ["pending", "待人工确认"], ["accepted", "人工接受"],
    ["batch_exact", `仅看批量精确 (${summary.batchAcceptedCount})`], ["edited", "人工改码"], ["rejected", "人工拒绝"], ["no_match", "无建议"],
  ];
  const exceptionCount = terms.length - summary.exportableConfirmed;

  return (
    <section className="coding">
      <div className="coding-bar">
        <input
          ref={fileInputRef}
          type="file"
          accept=".xlsx,.xlsm,.csv"
          aria-label="选择 Data Listing 文件"
          hidden
          onChange={(event) => {
            const file = event.target.files?.[0];
            if (file) void executeImportFile(file);
            event.target.value = "";
          }}
        />
        <Btn kind="primary" icon={importing ? "retry" : "upload"} spin={importing} disabled={importing || suggesting || !versionReady} onClick={handleImportClick}>导入 Listing</Btn>
        <Btn icon="clipboard" disabled={importing || suggesting} onClick={() => setShowPasteBox((value) => !value)}>粘贴列表干跑</Btn>
        <Btn
          icon={suggesting ? "retry" : "search"}
          spin={suggesting}
          disabled={suggesting || !terms.length || !versionReady || locked}
          onClick={() => void runSuggest({ sourceTerms: terms, targetVersion: effectiveVersion, targetIdentity: effectiveIdentity, targetSessionId: sessionId })}
        >
          重新建议
        </Btn>
        <Btn icon="check" disabled={!terms.length || !summary.exactBatchEligible || locked} onClick={requestBatchExactAccept}>批量接受精确匹配 ({summary.exactBatchEligible})</Btn>
        <Btn kind="primary" icon={exporting ? "retry" : "download"} spin={exporting} disabled={exporting || awaitingNativeSave || !summary.exportableConfirmed || locked} onClick={handleOfficialExportClick}>
          导出正式编码清单 ({summary.exportableConfirmed})
        </Btn>
        <Btn icon="download" disabled={exporting || awaitingNativeSave || !exceptionCount} onClick={handleExceptionExportClick}>导出异常清单 ({exceptionCount})</Btn>
        <span className="spacer" />
        <Btn kind="ghost danger" icon="trash" disabled={!terms.length} onClick={clearSession}>清空会话</Btn>
      </div>

      <div className="coding-body scroll">
        {!versionReady && (
          <Banner kind="warn">
            <Icon name="alert" size={14} /> MedDRA 词典索引尚未就绪，请先在「设置」中绑定词典并等待索引完成。
          </Banner>
        )}

        {locked && (
          <Banner kind="warn" alert>
            <Icon name="alert" size={15} />
            <strong>
              {versionChanged
                ? `版本锁定提醒：当前会话绑定 MedDRA ${boundVersion}，顶部已切换为 MedDRA ${liveVersion}。已阻止旧决定修改与导出。`
                : sourceChanged
                  ? `索引来源变更提醒：当前 MedDRA ${effectiveVersion} 词典来源或索引签名已更新，已阻止旧决定修改与导出。`
                  : "失败安全锁定：当前词典版本或来源索引尚未完成校验，已暂停决定修改与正式导出。"}
            </strong>
            <span className="spacer" />
            {versionChanged && (
              <Btn kind="primary sm" onClick={() => { set({ version: boundVersion }); savePrefs(); }}>切回 MedDRA {boundVersion}</Btn>
            )}
            <Btn sm disabled={!versionReady || !liveVersion || !liveIdentity} onClick={rebindAndResuggest}>重置决定并在 {liveVersion || "当前版本"} 重跑建议</Btn>
          </Banner>
        )}

        {suggesting && progress && (
          <Banner aria-live="polite">
            <span>正在生成候选 · 已处理 {fmt(progress.completedTerms)} / {fmt(progress.totalTerms)} 个术语</span>
            <div className="meter">
              <i style={{ width: `${Math.round((progress.completedTerms * 100) / Math.max(1, progress.totalTerms))}%` }} />
            </div>
            <Btn sm onClick={() => suggestAbortRef.current?.abort()}>取消建议</Btn>
          </Banner>
        )}

        {failedTerms.length > 0 && !suggesting && (
          <Banner kind="risk" alert>
            <Icon name="alert" size={14} /> 有 {failedTerms.length} 个术语建议请求失败（已完成部分已保留）。
            <span className="spacer" />
            <Btn
              sm
              disabled={!versionReady || locked}
              onClick={() => void runSuggest({ sourceTerms: terms, filter: failedTerms, targetVersion: effectiveVersion, targetIdentity: effectiveIdentity, targetSessionId: sessionId })}
            >
              重试失败批次 ({failedTerms.length})
            </Btn>
          </Banner>
        )}

        {error && !failedTerms.length && (
          <Banner kind="risk" alert>
            <Icon name="alert" size={14} /> {error}
          </Banner>
        )}

        {!suggesting && !error && (notice || dirty || awaitingNativeSave) && (
          <Banner>
            <span>{awaitingNativeSave ? "等待系统保存确认" : notice || "草稿仅保存在当前页面"}</span>
            {dirty && <span className="tag" title="关闭或刷新页面会清除草稿">未导出草稿</span>}
            {lastExportedAt && <span className="tag">最近导出 {lastExportedAt}</span>}
          </Banner>
        )}

        {stats && !terms.length && !importing && (
          <Banner kind="warn">已导入文件，但未识别到任何待编码列或唯一术语（AETERM、MHTERM、CMINDC、AHDESC、ALRTERM、DSDECOD），请检查表头命名后重新导入。</Banner>
        )}

        {showPasteBox && terms.length > 0 && (
          <div className="coding-paste">
            <label htmlFor="coding-paste-inline">新建粘贴列表干跑（每行一个术语，将新建会话）</label>
            <textarea id="coding-paste-inline" value={pasteText} onChange={(event) => setPasteText(event.target.value)} rows={3} placeholder={"头痛\n高血压\n过敏性结膜炎\nrh incompatibility"} />
            <div className="inline">
              <Btn kind="primary" disabled={suggesting || !pasteText.trim() || !versionReady} onClick={runPasteDryRun}>执行粘贴干跑</Btn>
              <Btn onClick={() => setShowPasteBox(false)}>收起</Btn>
            </div>
          </div>
        )}

        {stats && (
          <div className="stats strip">
            <div className="stat"><b className="file" title={filename}>{filename || "—"}</b><span>文件</span></div>
            <div className="stat"><b>MedDRA {boundVersion || liveVersion || "未绑定"}</b><span>绑定词典</span></div>
            <div className="stat"><b>{fmt(stats.unique_term_count)} / {fmt(stats.data_rows)}</b><span>唯一术语 / 行</span></div>
            <div className="stat accent"><b>{fmt(summary.accepted)}</b><span>人工接受</span></div>
            <div className="stat"><b>{fmt(summary.edited)}</b><span>人工改码</span></div>
            <div className="stat"><b>{fmt(summary.pending)}</b><span>待确认</span></div>
            <div className="stat risk"><b>{fmt(summary.rejected)} / {fmt(summary.noMatch)}</b><span>已拒绝 / 无建议</span></div>
          </div>
        )}

        {targets.length > 0 && (
          <div className="targets">
            {targets.map((target) => (
              <span key={`${target.sheet}:${target.column}`} className="tag">
                {target.sheet} · {target.column} · {target.coding_type} · {fmt(target.non_empty_count)}
              </span>
            ))}
          </div>
        )}

        {!terms.length && !importing && (
          <div
            className={`drop${dragOver ? " over" : ""}`}
            onDragOver={(event) => {
              event.preventDefault();
              setDragOver(true);
            }}
            onDragLeave={() => setDragOver(false)}
            onDrop={(event) => {
              event.preventDefault();
              setDragOver(false);
              const file = event.dataTransfer.files?.[0];
              if (file) void executeImportFile(file);
            }}
          >
            <h2>尚未导入 Data Listing</h2>
            <p>支持多 Sheet Excel（xlsx / xlsm）及 CSV，自动识别 AETERM、MHTERM、CMINDC、AHDESC、ALRTERM、DSDECOD。草稿仅保存在当前内存会话中，不写入持久化本地存储。</p>
            <p className="small">也可将 xlsx / xlsm / csv 文件直接拖到此区域导入。</p>
            <label htmlFor="coding-paste">或直接粘贴术语列表（每行一个，用于干跑建议）</label>
            <textarea id="coding-paste" value={pasteText} onChange={(event) => setPasteText(event.target.value)} rows={4} placeholder={"头痛\n高血压\n过敏性结膜炎\nrh incompatibility"} />
            <Btn kind="primary" icon={suggesting ? "retry" : "check"} spin={suggesting} disabled={suggesting || !pasteText.trim() || !versionReady} onClick={runPasteDryRun}>粘贴列表干跑</Btn>
          </div>
        )}

        {terms.length > 0 && (
          <>
            <div className="filters">
              <input className="input sm" value={filterText} onChange={(event) => setFilterText(event.target.value)} placeholder="筛选原文 / PT / LLT / 代码 / 备注" aria-label="筛选术语" />
              <select className="input sm" value={filterStatus} onChange={(event) => setFilterStatus(event.target.value as StatusFilter)} aria-label="按状态筛选">
                {statusFilters.map(([value, label]) => (
                  <option key={value} value={value}>{label}</option>
                ))}
              </select>
              <select className="input sm" value={filterType} onChange={(event) => setFilterType(event.target.value)} aria-label="按类型筛选">
                <option value="all">全部类型</option>
                {typeOptions.map((type) => (
                  <option key={type} value={type}>{type}</option>
                ))}
              </select>
              <span className="muted small num">筛选命中 {fmt(visibleTerms.length)} / {fmt(terms.length)} · 绑定 MedDRA {boundVersion || liveVersion || "—"}</span>
            </div>

            <div className="review">
              <table className="table">
                <thead>
                  <tr>
                    <th>类型</th>
                    <th>原文术语 (Verbatim)</th>
                    <th>次</th>
                    <th>PT (首选语)</th>
                    <th>LLT (低位语)</th>
                    <th>匹配参考</th>
                    <th>审阅状态</th>
                    <th>人工审阅操作</th>
                  </tr>
                </thead>
                <tbody>
                  {pagedTerms.map((item) => {
                    const key = keyOf(item);
                    const decision = decisions[key];
                    const status = decision?.status || "pending";
                    const confirmed = status === "accepted" || status === "edited";
                    const best = item.suggestion?.best;
                    const pt = item.suggestion?.pt || (best?.level === "PT" ? best : null);
                    const llt = best?.level === "LLT" ? best : null;
                    const ptCode = confirmed && decision?.pt_code ? decision.pt_code : pt?.code || "";
                    const ptName = confirmed && decision?.pt_code ? displayName({ zh_name: decision.pt_zh, en_name: decision.pt_en }, mode) : displayName(pt, mode);
                    const lltCode = confirmed && decision?.llt_code ? decision.llt_code : llt?.code || "";
                    const lltName = confirmed && decision?.llt_code ? displayName({ zh_name: decision.llt_zh, en_name: decision.llt_en }, mode) : displayName(llt, mode);
                    const lltCurrent = confirmed && decision?.llt_code ? decision.llt_is_current : llt?.is_current;
                    const caseDiff = hasCaseDifference(item.term, best) || hasCaseDifference(item.term, pt);
                    const sample = item.occurrences?.[0];
                    return (
                      <tr key={key} className={status !== "pending" ? `st-${status}` : undefined}>
                        <td><span className={TYPE_TAG[item.coding_type] || "tag"}>{item.coding_type}</span></td>
                        <td className="verbatim" title={sample ? `示例位置：${sample.sheet || ""} ${sample.column || ""} 行 ${String(sample.excel_row ?? "")}` : item.term}>
                          {item.term}
                          {caseDiff && <span className="tag warn" title="原文与英文词典条目的大小写不一致，请核对医学语义（如 Rh 等专有名词）">大小写差异</span>}
                          {decision?.source === "batch_exact" && status === "accepted" && <span className="sub">来源：批量精确确认</span>}
                          {decision?.note && <span className="sub">备注: {decision.note}</span>}
                        </td>
                        <td className="num">{fmt(item.count)}</td>
                        <td>
                          {ptCode || ptName ? (
                            <>
                              <span>{ptName || "—"}</span>
                              <span className="cell-code">{ptCode}{status === "pending" ? "（待确认）" : ""}</span>
                            </>
                          ) : (
                            "—"
                          )}
                        </td>
                        <td>
                          {lltCode || lltName ? (
                            <>
                              <span>{lltName || "—"}</span>
                              <span className="cell-code">
                                {lltCode} {lltCurrent === "N" && <span className="tag risk">非当前LLT</span>}
                              </span>
                            </>
                          ) : (
                            "—"
                          )}
                        </td>
                        <td>
                          {best ? <span className={MATCH_TAG[best.match_type] || "tag"} title={best.reason}>{best.match_type} · {best.score}</span> : <span className="tag risk">无建议</span>}
                        </td>
                        <td><span className={STATUS_TAG[status]}>{STATUS_LABEL[status]}</span></td>
                        <td>
                          <div className="actions">
                            <Btn
                              sm
                              kind="primary"
                              onClick={() => void confirmCandidate(item, best)}
                              disabled={!best || (best.level === "LLT" && best.is_current !== "Y") || status === "accepted" || locked}
                              title={best?.level === "LLT" && best.is_current !== "Y" ? "非当前 LLT 不可直接确认，请点击「改码」选用当前 LLT" : undefined}
                            >
                              {best?.level === "PT" ? "选 LLT" : "接受"}
                            </Btn>
                            <Btn sm icon="edit" onClick={() => openRecodeModal(item)} disabled={locked}>改码</Btn>
                            <Btn sm onClick={() => rejectTerm(item)} disabled={status === "rejected" || locked}>拒绝</Btn>
                            <Btn sm onClick={() => resetTerm(item)} disabled={status === "pending" || locked}>重置</Btn>
                            {(item.suggestion?.candidates?.length || 0) > 1 && (
                              <details>
                                <summary>候选({item.suggestion?.candidates?.length})</summary>
                                <div className="candidates">
                                  {(item.suggestion?.candidates || []).slice(0, 6).map((candidate) => (
                                    <button
                                      key={`${candidate.level}:${candidate.code}`}
                                      disabled={locked || (candidate.level === "LLT" && candidate.is_current !== "Y")}
                                      onClick={() => void confirmCandidate(item, candidate, true)}
                                      title={candidate.level === "LLT" && candidate.is_current !== "Y" ? "非当前 LLT 不可确认为正式编码" : candidate.reason}
                                    >
                                      <strong>{candidate.level} {candidate.code}</strong> {displayName(candidate, mode)}
                                      {candidate.level === "LLT" && candidate.is_current === "N" ? " [非当前]" : ""}
                                    </button>
                                  ))}
                                </div>
                              </details>
                            )}
                            {best && <Btn sm onClick={() => onOpenDetail(best.level, best.code)}>详情</Btn>}
                          </div>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>

            <div className="filters">
              <span className="muted small num">
                第 {fmt((clampedPage - 1) * pageSize + 1)}–{fmt(Math.min(clampedPage * pageSize, visibleTerms.length))} 条 / 共 {fmt(visibleTerms.length)} 条
              </span>
              <span className="spacer" />
              <label className="check">
                每页
                <select className="input sm" value={pageSize} onChange={(event) => setPageSize(Number(event.target.value))} aria-label="每页显示条数">
                  {PAGE_SIZES.map((size) => (
                    <option key={size} value={size}>{size} 条</option>
                  ))}
                </select>
              </label>
              <Pager page={clampedPage} pages={totalPages} go={setPage} />
            </div>
          </>
        )}
      </div>

      {recodeTarget && (
        <Dialog
          wide
          title={`人工改码核对 · MedDRA ${effectiveVersion}`}
          close={closeRecodeModal}
          foot={
            <>
              <Btn onClick={closeRecodeModal}>取消</Btn>
              <Btn kind="primary" icon="check" disabled={!recodePicked || !recodePicked.pt_code || !recodePicked.code || recodePicked.is_current !== "Y" || recodeVerifying} onClick={saveManualRecode}>
                保存改码决定
              </Btn>
            </>
          }
        >
          <div className="recode-card">
            <div className="inline">
              <span className={TYPE_TAG[recodeTarget.coding_type] || "tag"}>{recodeTarget.coding_type}</span>
              <strong>原文：{recodeTarget.term}</strong>
              <span className="muted small">出现 {fmt(recodeTarget.count)} 次</span>
            </div>
            {recodeTarget.occurrences?.[0] && (
              <span className="muted small">示例来源：{recodeTarget.occurrences[0].sheet} · {recodeTarget.occurrences[0].column} · 行 {String(recodeTarget.occurrences[0].excel_row ?? "-")}</span>
            )}
          </div>

          <div className="recode-search">
            <input
              className="input"
              value={recodeQuery}
              onChange={(event) => setRecodeQuery(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === "Enter") {
                  event.preventDefault();
                  void searchInRecode();
                }
              }}
              placeholder="输入 PT/LLT 中英文或 8 位代码在当前绑定版本检索"
              aria-label="改码检索"
            />
            {(["LLT", "PT"] as const).map((level) => (
              <button key={level} className={`chip${recodeLevels.includes(level) ? " active" : ""}`} onClick={() => toggleRecodeLevel(level)}>
                {level}
              </button>
            ))}
            <Btn kind="primary" icon={recodeSearching ? "retry" : "search"} spin={recodeSearching} disabled={recodeSearching || !versionReady} onClick={() => void searchInRecode()}>检索校验</Btn>
          </div>

          {recodeError && <Banner kind="risk" alert>{recodeError}</Banner>}

          <div className="recode-results" aria-label="词典检索候选">
            {recodeResults.map((hit) => (
              <button
                key={`${hit.level}:${hit.code}`}
                className={`pick${recodePicked?.level === hit.level && recodePicked?.code === hit.code ? " picked" : ""}`}
                onClick={() => void verifyAndPickRecodeTerm(hit.level, hit.code)}
              >
                <LevelBadge level={hit.level} />
                <span className="name">
                  {displayName(hit, mode)}
                  {hit.level === "LLT" && hit.is_current === "N" && <> <span className="tag risk">非当前LLT</span></>}
                </span>
                <small className="num">{hit.code}</small>
              </button>
            ))}
            {!recodeResults.length && !recodeSearching && (
              <p className="muted small">输入中英文症状、首选语或 8 位 MedDRA 代码并点击“检索校验”，点选条目后将自动校验父级 PT 一致性。</p>
            )}
          </div>

          <div className="recode-pair">
            <strong>已验证编码归属{recodeVerifying ? "（正在校验 PT↔LLT 层级…）" : ""}</strong>
            <PairBlock picked={recodePicked} verifying={recodeVerifying} mode={mode} pickLlt={pickCurrentLlt} />
          </div>

          <label className="coding-field">
            <span>改码原因 / 审阅备注</span>
            <input className="input" value={recodeNote} onChange={(event) => setRecodeNote(event.target.value)} placeholder="例如：口语映射确认 / 选用当前LLT / 结合临床上下文改码" />
          </label>
        </Dialog>
      )}
    </section>
  );
}
