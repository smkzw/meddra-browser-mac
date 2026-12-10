import { useEffect, useMemo, useRef, useState } from "react";
import { api, csvFile } from "./api";
import { DEFAULT_LEVELS, get, keep, log, pickDictionary, set, toast, use } from "./state";
import { Drawer, Icon, LEVELS, OptionsGroup, Pager, Resizer, ResultRow, display, useApi, useWide } from "./ui";
import { Inspector } from "./Detail";
import type { AdvancedPage, Group, HistoryEntry, Hit, Level as LevelName, SearchPage, Term } from "./types";

const PAGE = 30; // rows shown at once inside one group
const BATCH = 60; // rows asked of the service per group
const HINTS: Record<string, string> = {
  exact: "术语文本与查询完全一致",
  lexical: "词元相同，词序或词形不同",
  synonym: "经同义词表或口语映射改写后命中",
  contains: "术语名称包含查询",
  code: "MedDRA 代码等于或包含这串数字",
  fuzzy: "拼写或近似文本候选，数字是相似度",
  smq: "SMQ 名称、代码、描述或内容术语匹配",
};
const OPERATORS: [string, string][] = [["contains", "包含"], ["begins", "开头为"], ["exact", "完全等于"], ["ends", "结尾为"]];
const EXAMPLES = ["头痛", "myocardial infarction", "10019211", "横纹肌溶解", "haemorrhage"];

const merge = (loaded: Group[], more: Group[]) =>
  more.map((group) => {
    const known = loaded.find((item) => item.category === group.category);
    return known ? { ...group, results: [...known.results, ...group.results] } : group;
  });

function LevelFilter({ levels, change }: { levels: LevelName[]; change: (next: LevelName[]) => void }) {
  return (
    <>
      <span className="muted small">搜索层级</span>
      {LEVELS.map(([level, hint]) => {
        const on = levels.includes(level);
        return (
          <button
            key={level}
            className={`chip${on ? " active" : ""}`}
            aria-pressed={on}
            onClick={() => change((on ? levels.filter((item) => item !== level) : [...levels, level]).slice(0) as LevelName[]) }
          >
            {level}
            <small>{hint}</small>
          </button>
        );
      })}
    </>
  );
}

export default function Search() {
  const version = use((state) => state.version);
  const mode = use((state) => state.mode);
  const options = use((state) => state.options);
  const dictionary = use((state) => state.dictionary);
  const index = use((state) => state.index);
  const selected = use((state) => state.selected);
  const history = use((state) => state.history);
  const external = use((state) => state.run);
  const clearAt = use((state) => state.clearAt);
  const panes = use((state) => state.panes);
  const wide = useWide();
  const ready = !!dictionary && dictionary.version === version && index?.state === "ready";

  const [text, setText] = useState("");
  const [soc, setSoc] = useState("");
  const [levels, setLevels] = useState<LevelName[]>(DEFAULT_LEVELS);
  const [groups, setGroups] = useState<Group[]>([]);
  const [next, setNext] = useState<number | null>(null);
  const [loading, setLoading] = useState(false);
  const [moreBusy, setMoreBusy] = useState(false);
  const [error, setError] = useState("");
  const [done, setDone] = useState(false);
  const [pages, setPages] = useState<Record<string, number>>({});
  const [advanced, setAdvanced] = useState(false);
  const [builder, setBuilder] = useState({ a: "", opA: "contains", bool: "AND", opB: "contains", b: "" });
  const [advRows, setAdvRows] = useState<Hit[]>([]);
  const [advTotal, setAdvTotal] = useState(0);
  const [advNext, setAdvNext] = useState<number | null>(null);
  const [advPage, setAdvPage] = useState(1);
  const [advDone, setAdvDone] = useState(false);

  const request = useRef<AbortController | null>(null);
  const last = useRef(""); // the query and filters already shown, so a repeated trigger costs nothing
  const silent = useRef(false); // the next search comes from the history list and is not logged again
  const [cursor, setCursor] = useState<HistoryEntry | null>(null);
  const first = useRef(""); // the index the shown first page came from
  const logged = useRef(""); // the query already in the history list
  const input = useRef<HTMLInputElement>(null);

  const searches = useMemo(() => history.filter((row) => row.action.includes("搜索")), [history]);
  const socs = useApi<{ nodes: Term[] }, Term[]>("GET", "/api/tree/soc", { version }, [version, ready], (data) => data.nodes);
  const total = useMemo(() => groups.reduce((sum, group) => sum + group.total_count, 0), [groups]);
  const loaded = groups.reduce((sum, group) => sum + group.results.length, 0);

  const reset = () => {
    request.current?.abort(); // an answer still on its way belongs to a question nobody asked any more
    last.current = ""; // nothing is on screen any more, so the same question may be asked again
    setGroups([]);
    setNext(null);
    setError("");
    setDone(false);
    setPages({});
  };

  const keyOf = (query: string) => JSON.stringify([query, version, mode, levels, soc, options]); // one question, filters included

  const run = async (query: string, more = false) => {
    if (!ready) {
      toast("词典索引仍在准备，请等待上方进度条完成后再搜索。");
      return;
    }
    request.current?.abort();
    const current = (request.current = new AbortController());
    const signature = dictionary?.source_signature || "";
    if (!more) {
      const key = keyOf(query);
      const quiet = silent.current;
      silent.current = false;
      if (key === last.current) return;
      last.current = key;
      first.current = signature;
      setDone(true);
      setPages({});
      if (!quiet) {
        setCursor(null);
        if (query !== logged.current) log(/^\d+$/.test(query) ? "代码搜索" : "术语搜索", query);
        logged.current = query;
      }
    } else if (first.current !== dictionary?.source_signature) {
      toast("词典索引已更新，请重新搜索。", true);
      last.current = "";
      return run(query);
    }
    setLoading(true);
    setMoreBusy(more); // the shown rows only dim for a new search, not while a further batch arrives
    setError("");
    try {
      const page = await api<SearchPage>(
        "POST",
        "/api/search",
        {},
        {
          query,
          version,
          mode,
          levels,
          soc_codes: soc ? [soc] : [],
          include_synonyms: options.synonyms,
          ignore_diacritics: options.diacritics,
          include_non_current: options.nonCurrent,
          limit_per_group: BATCH,
          offset_per_group: more ? next || 0 : 0,
        },
        current.signal,
      );
      if (current.signal.aborted) return;
      setGroups((previous) => (more ? merge(previous, page.groups) : page.groups));
      setNext(page.next_offset);
      if (/^\d{8}$/.test(query) && !more) {
        // an exact code is a question about one term: open it
        const code = await api<{ matches: { term: Term }[] }>("GET", `/api/code/${query}`, { version }).catch(() => null);
        if (code?.matches[0]) set({ selected: { level: code.matches[0].term.level, code: query } });
      }
    } catch (failure) {
      if (!current.signal.aborted) {
        setError((failure as Error).message);
        last.current = "";
      }
    } finally {
      if (!current.signal.aborted) setLoading(false);
    }
  };

  const latest = useRef(run);
  latest.current = run;

  useEffect(() => {
    // searching follows typing: a short pause, then the index answers
    if (advanced) return;
    const timer = window.setTimeout(() => {
      if (!text.trim()) return reset();
      if (ready) latest.current(text.trim());
    }, 180);
    return () => window.clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [text, advanced, levels, soc, ready, mode, options]);

  useEffect(() => {
    if (external) {
      setAdvanced(false);
      setText(external.query);
    }
  }, [external]);

  const wasReady = useRef(ready);
  useEffect(() => {
    // the index of another version came online: an advanced result set belongs to the version it was asked of
    const cameOnline = ready && !wasReady.current;
    wasReady.current = ready;
    if (cameOnline && advanced && advDone) void runAdvanced();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [ready]);

  useEffect(() => {
    if (!clearAt) return;
    setText("");
    setSoc("");
    setLevels(DEFAULT_LEVELS);
    reset();
    setAdvDone(false);
    set({ selected: null });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [clearAt]);

  useEffect(() => input.current?.focus(), []);

  const runAdvanced = async (more = false) => {
    if (!ready) {
      toast("词典索引仍在准备，请等待上方进度条完成后再高级搜索。");
      return;
    }
    request.current?.abort();
    const current = (request.current = new AbortController());
    if (!more) {
      setAdvPage(1);
      log("高级搜索", `${builder.a} ${builder.bool} ${builder.b}`);
    }
    setLoading(true);
    setMoreBusy(more); // the shown rows only dim for a new search, not while a further batch arrives
    setError("");
    try {
      const page = await api<AdvancedPage>(
        "POST",
        "/api/advanced-search",
        {},
        {
          mode,
          version,
          levels,
          boolean: builder.bool,
          conditions: [{ value: builder.a, operator: builder.opA }, { value: builder.b, operator: builder.opB }].filter((item) => item.value.trim()),
          offset: more ? advNext || 0 : 0,
          limit: 200,
        },
        current.signal,
      );
      if (current.signal.aborted) return;
      setAdvRows((previous) => (more ? [...previous, ...page.results] : page.results));
      setAdvTotal(page.total_count);
      setAdvNext(page.next_offset);
      setAdvDone(true);
    } catch (failure) {
      if (!current.signal.aborted) setError((failure as Error).message);
    } finally {
      if (!current.signal.aborted) setLoading(false);
    }
  };

  const pick = (hit: Hit) => {
    set({ selected: { level: hit.level as LevelName, code: hit.code } });
    log(hit.level === "SMQ" ? "打开SMQ" : "打开详情", hit.en_name || hit.zh_name, { level: hit.level, code: hit.code });
  };
  const loosen = () => {
    setSoc("");
    setLevels(["PT", "LLT"]);
    set((current) => ({ options: { ...current.options, nonCurrent: true } }));
  };
  const walk = (step: number) => {
    const target = searches[(cursor ? searches.indexOf(cursor) : -1) + step];
    if (target) {
      silent.current = true;
      setCursor(target);
      setText(target.text);
    }
  };
  const changeLevels = (next: LevelName[]) => setLevels(next.length ? next : DEFAULT_LEVELS);
  const field = (name: keyof typeof builder, value: string) => setBuilder((current) => ({ ...current, [name]: value }));
  const close = () => set({ selected: null });
  const inspector = selected && (
    <>
      {wide && <Resizer value={panes.right} grow={-1} min={320} max={() => window.innerWidth - 520} home={400} label="详情面板宽度" change={(right) => { set({ panes: { ...panes, right } }); keep("meddra.panes", { ...panes, right }); }} />}
      {wide ? (
        <div className="pane inspector" style={{ width: panes.right }}>
          <div className="scroll">
            <Inspector />
          </div>
        </div>
      ) : (
        <Drawer title="详情" close={close}>
          <Inspector />
        </Drawer>
      )}
    </>
  );

  // while the typing pause lasts, the rows on screen still answer the previous question
  const stale = !advanced && !loading && groups.length > 0 && last.current !== keyOf(text.trim());
  return (
    <div className={`view${selected && wide ? "" : " no-inspector"}`}>
      <main className={`main${loading && !moreBusy ? " busy" : ""}${stale ? " stale" : ""}`} aria-busy={loading}>
        {!dictionary ? (
          <div className="empty">
            <img src="brand/app-icon-256.png" alt="" />
            <h2>尚未绑定本地 MedDRA 词典目录</h2>
            <p>首次使用可直接在此选择本机词典文件夹（如 MedDRA_29_0_English / MedDRA_29_0_Chinese 或其上级目录），索引完全在本地生成。</p>
            <div className="examples">
              <button className="btn primary" onClick={pickDictionary}>
                选择词典文件夹
              </button>
              <button className="btn" onClick={() => set({ tab: "settings" })}>
                查看来源与设置
              </button>
            </div>
          </div>
        ) : (
          <>
            <div className="command">
              <div className="seg" role="tablist" aria-label="搜索方式">
                <button className={!advanced ? "active" : ""} onClick={() => setAdvanced(false)}>
                  常规
                </button>
                <button className={advanced ? "active" : ""} onClick={() => setAdvanced(true)}>
                  高级
                </button>
              </div>
              <div className="field">
                <Icon name="search" size={17} />
                <input
                  ref={input}
                  data-search
                  value={text}
                  placeholder="输入中英文术语、代码或 SMQ 名称"
                  aria-label="搜索"
                  onChange={(event) => setText(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === "Enter") {
                      event.preventDefault();
                      if (advanced) runAdvanced();
                      else run(text.trim());
                    }
                  }}
                />
                {text && (
                  <button className="icon-btn" aria-label="清空" onClick={() => { setText(""); input.current?.focus(); }}>
                    <Icon name="x" size={14} />
                  </button>
                )}
                <kbd>/</kbd>
              </div>
              <button className="btn primary" disabled={!ready || loading} onClick={() => (advanced ? runAdvanced() : run(text.trim()))}>
                {loading ? "检索中…" : "搜索"}
              </button>
              {loading && (
                <button className="btn ghost" onClick={() => request.current?.abort()}>
                  取消
                </button>
              )}
            </div>

            {advanced ? (
              <div className="builder">
                <select className="input" aria-label="条件一运算符" value={builder.opA} onChange={(event) => field("opA", event.target.value)}>
                  {OPERATORS.map(([value, label]) => (
                    <option key={value} value={value}>
                      {label}
                    </option>
                  ))}
                </select>
                <input className="input" aria-label="条件一" placeholder="中英文术语片段或代码" value={builder.a} onChange={(event) => field("a", event.target.value)} />
                <select className="input" aria-label="布尔关系" value={builder.bool} onChange={(event) => field("bool", event.target.value)}>
                  {["AND", "OR", "NOT"].map((value) => (
                    <option key={value}>{value}</option>
                  ))}
                </select>
                <select className="input" aria-label="条件二运算符" value={builder.opB} onChange={(event) => field("opB", event.target.value)}>
                  {OPERATORS.map(([value, label]) => (
                    <option key={value} value={value}>
                      {label}
                    </option>
                  ))}
                </select>
                <input
                  className="input"
                  aria-label="条件二"
                  placeholder="中英文术语片段或代码"
                  value={builder.b}
                  onChange={(event) => field("b", event.target.value)}
                  onKeyDown={(event) => event.key === "Enter" && runAdvanced()}
                />
              </div>
            ) : (
              <div className="filters">
                <LevelFilter levels={levels} change={changeLevels} />
                <select className="input sm soc" aria-label="SOC 过滤" value={soc} onChange={(event) => setSoc(event.target.value)}>
                  <option value="">全部SOC</option>
                  {(socs.data || []).map((node) => (
                    <option key={node.code} value={node.code}>
                      {display(node, mode)}
                    </option>
                  ))}
                </select>
                <span className="inline">
                  <button className="btn sm ghost" disabled={!searches.length} title="上一条搜索" onClick={() => walk(1)}>
                    <Icon name="left" size={13} />
                    上一条
                  </button>
                  <button className="btn sm ghost" disabled={!cursor || searches.indexOf(cursor) <= 0} title="下一条搜索" onClick={() => walk(-1)}>
                    下一条
                    <Icon name="right" size={13} />
                  </button>
                </span>
                <span className="spacer" />
                <OptionsGroup />
              </div>
            )}

            {error && (
              <div className="banner risk" role="alert">
                {error}
                <span className="spacer" />
                <button className="btn sm" onClick={() => (advanced ? runAdvanced() : run(text.trim()))}>
                  重试
                </button>
              </div>
            )}
            {advanced ? (
              <Advanced results={advRows} total={advTotal} page={advPage} go={setAdvPage} done={advDone} loading={loading} more={advNext} loadMore={() => runAdvanced(true)} pick={pick} selected={selected}
                exportRows={() => csvFile("meddra_advanced_results", advRows.map((row) => ({ ...row, version })))} />
            ) : (
              <Results groups={groups} total={total} loaded={loaded} pages={pages} setPages={setPages} done={done} loading={loading} next={next} loadMore={() => run(text.trim(), true)} pick={pick} selected={selected}
                example={setText} loosen={loosen} levels={levels} exportRows={() => csvFile("meddra_search_results", groups.flatMap((group) => group.results.map((row) => ({ ...row, version }))))} />
            )}
          </>
        )}
      </main>
      {inspector}
    </div>
  );
}

function Results({ groups, total, loaded, pages, setPages, done, loading, next, loadMore, pick, selected, example, loosen, levels, exportRows }: {
  groups: Group[]; total: number; loaded: number; pages: Record<string, number>; setPages: (next: Record<string, number>) => void;
  done: boolean; loading: boolean; next: number | null; loadMore: () => void; pick: (hit: Hit) => void; selected: { code: string } | null;
  example: (text: string) => void; loosen: () => void; levels: LevelName[]; exportRows: () => void;
}) {
  if (!done && !loading) {
    return (
      <div className="empty">
        <img src="brand/app-icon-256.png" alt="" />
        <h2>查一个术语，从症状到代码</h2>
        <p>支持中英文、MedDRA 代码和 SMQ 名称；拼错一个字母或用口语说法也能找到。按 / 随时回到这里。</p>
        <div className="examples">
          {EXAMPLES.map((text) => (
            <button key={text} className="chip" onClick={() => example(text)}>
              {text}
            </button>
          ))}
        </div>
      </div>
    );
  }
  if (loading && !loaded) {
    return (
      <div aria-label="正在检索" role="status">
        {[0, 1, 2, 3, 4, 5].map((item) => (
          <div key={item} className="skeleton" />
        ))}
      </div>
    );
  }
  if (!groups.length) {
    return (
      <div className="empty">
        <h2>未找到匹配结果</h2>
        <p>已按当前层级 {levels.join(" / ")} 与筛选条件过滤。</p>
        <button className="btn" onClick={loosen}>
          放宽层级与 SOC 筛选
        </button>
      </div>
    );
  }
  return (
    <>
      <div className="summary">
        <span className="num">
          已加载 {loaded} / {total} 条
        </span>
        {next !== null && (
          <button className="btn sm" onClick={loadMore}>
            加载下一批
          </button>
        )}
        <span className="spacer" />
        <button className="btn sm ghost" onClick={exportRows}>
          <Icon name="download" size={13} />
          导出
        </button>
      </div>
      {groups.map((group) => {
        const page = pages[group.category] || 1;
        const pagesOf = Math.ceil(group.results.length / PAGE);
        return (
          <section key={group.category} className="group" aria-label={group.label}>
            <header className="group-head">
              <span className={`dot ${group.category}`} />
              <h3>{group.label}</h3>
              <span className="count">{group.total_count} 条</span>
              <span className="hint">{HINTS[group.category] || ""}</span>
              <span className="spacer" />
              {group.total_count > group.results.length && (
                <button className="btn sm ghost" onClick={loadMore}>
                  加载下一批
                </button>
              )}
            </header>
            <div className="list">
              {group.results.slice((page - 1) * PAGE, page * PAGE).map((hit) => (
                <ResultRow key={`${hit.level}:${hit.code}`} hit={hit} active={selected?.code === hit.code} pick={pick} />
              ))}
            </div>
            <Pager page={page} pages={pagesOf} go={(next) => setPages({ ...pages, [group.category]: next })} text={`${PAGE} 条一页`} />
          </section>
        );
      })}
    </>
  );
}

function Advanced({ results, total, page, go, done, loading, more, loadMore, pick, selected, exportRows }: {
  results: Hit[]; total: number; page: number; go: (page: number) => void; done: boolean; loading: boolean; more: number | null;
  loadMore: () => void; pick: (hit: Hit) => void; selected: { code: string } | null; exportRows: () => void;
}) {
  const pages = Math.ceil(results.length / 40);
  if (!done) return <div className="empty"><h2>组合两个条件</h2><p>各选「包含 / 开头为 / 完全等于 / 结尾为」，再用 AND、OR、NOT 连接，回车检索。</p></div>;
  if (loading && !results.length) return <div role="status" aria-label="正在检索">{[0, 1, 2, 3, 4, 5].map((item) => <div key={item} className="skeleton" />)}</div>;
  if (!results.length) return <div className="empty"><h2>没有符合当前组合条件的术语</h2></div>;
  return (
    <>
      <div className="summary">
        <span className="num">已加载 {results.length} / {total} 条</span>
        {more !== null && <button className="btn sm" onClick={loadMore}>加载下一批</button>}
        <span className="spacer" />
        <button className="btn sm ghost" onClick={exportRows}><Icon name="download" size={13} />导出</button>
      </div>
      <section className="group">
        <header className="group-head"><span className="dot advanced" /><h3>高级搜索</h3><span className="count">{total} 条</span></header>
        <div className="list">
          {results.slice((page - 1) * 40, page * 40).map((hit) => <ResultRow key={`${hit.level}:${hit.code}`} hit={hit} active={selected?.code === hit.code} pick={pick} />)}
        </div>
        <Pager page={page} pages={pages} go={go} text="40 条一页" />
      </section>
    </>
  );
}
