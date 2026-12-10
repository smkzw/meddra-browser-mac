import { useState } from "react";
import { csvFile } from "./api";
import { asHit, set, toggleBin, use } from "./state";
import { Copy, Icon, Level, Pager, names, useApi } from "./ui";
import type { Details, Hierarchy, Level as LevelName, Mode, SmqDetails, Term } from "./types";

const STEPS: [string, string][] = [["soc", "SOC"], ["hlgt", "HLGT"], ["hlt", "HLT"], ["pt", "PT"]];
const LIMIT = 50;
const COLUMNS: Record<string, string> = {
  primary_soc: "主SOC",
  soc_code: "SOC代码",
  en_soc_name: "SOC英文",
  zh_soc_name: "SOC中文",
  soc_abbrev: "SOC缩写",
  hlgt_code: "HLGT代码",
  en_hlgt_name: "HLGT英文",
  zh_hlgt_name: "HLGT中文",
  hlt_code: "HLT代码",
  en_hlt_name: "HLT英文",
  zh_hlt_name: "HLT中文",
  pt_code: "PT代码",
  en_pt_name: "PT英文",
  zh_pt_name: "PT中文",
};

/** One way down from a SOC to the term: a labelled thread with every term on it, each one a link. */
function Path({ path, term, mode, pick }: { path: Hierarchy; term: Term; mode: Mode; pick: (level: LevelName, code: string) => void }) {
  const row = path as unknown as Record<string, string>;
  const steps = STEPS.filter(([key]) => row[`${key}_code`]).map(([key, level]) => ({ level, code: row[`${key}_code`], en_name: row[`en_${key}_name`], zh_name: row[`zh_${key}_name`] }));
  if (term.level === "LLT") steps.push({ level: "LLT", code: term.code, en_name: term.en_name, zh_name: term.zh_name });
  return (
    <div className={`path${path.primary_soc === "Y" ? " primary" : ""}`}>
      <div className="path-label">
        {path.primary_soc === "Y" ? "主SOC" : "次SOC"}
        {path.soc_abbrev && <span className="code">{path.soc_abbrev}</span>}
      </div>
      <ol>
        {steps.map((step) => (
          <li key={step.level} className={step.level === term.level && step.code === term.code ? "current" : undefined}>
            <Level level={step.level} />
            <button onClick={() => pick(step.level as LevelName, step.code)} title={step.en_name}>
              {(mode === "en" ? step.en_name : step.zh_name) || step.en_name}
            </button>
            <span className="code">{step.code}</span>
          </li>
        ))}
      </ol>
    </div>
  );
}

function Fold({ title, count, open, toggle, children }: { title: string; count: number; open: boolean; toggle: () => void; children?: React.ReactNode }) {
  return (
    <section className="section">
      <div className="section-head">
        <button className="icon-btn" aria-expanded={open} aria-label={`${open ? "收起" : "展开"}${title}`} onClick={toggle}>
          <Icon name={open ? "down" : "right"} size={14} />
        </button>
        <h3>{title}</h3>
        <span className="count">{count}</span>
      </div>
      {open && children}
    </section>
  );
}

const Scopes = ({ scope, set, labels }: { scope: string; set: (scope: string) => void; labels: [string, string][] }) => (
  <div className="filters">
    {labels.map(([value, label]) => (
      <button key={value} className={`chip${scope === value ? " active" : ""}`} onClick={() => set(value)}>
        {label}
      </button>
    ))}
  </div>
);

const Skeleton = () => (
  <div role="status" aria-label="正在载入">
    {[0, 1, 2, 3].map((item) => (
      <div key={item} className="skeleton" style={{ margin: 12 }} />
    ))}
  </div>
);

function Head({ term, title, sub, tags, actions }: { term: { code: string }; title: [string, string]; sub?: string; tags: React.ReactNode; actions: React.ReactNode }) {
  const [main, other] = title;
  return (
    <header className="detail-head">
      <div className="tags">{tags}</div>
      <h1 className="detail-title">
        {main}
        {other && <small>{other}</small>}
      </h1>
      <div className="detail-code">
        <code>{term.code}</code>
        {sub && <span>{sub}</span>}
      </div>
      <div className="detail-actions">{actions}</div>
    </header>
  );
}

function TermDetail({ level, code, version, mode }: { level: LevelName; code: string; version: string; mode: Mode }) {
  const { data, error } = useApi<Details, Details>("GET", `/api/details/${level}/${code}`, { version }, [level, code, version]);
  const [scope, setScope] = useState("all");
  const [page, setPage] = useState(1);
  const [open, setOpen] = useState(true);
  const inBin = use((state) => state.bin.some((item) => item.level === level && item.code === code));
  const pick = (at: LevelName, id: string) => set({ selected: { level: at, code: id } });
  if (error) {
    return (
      <div className="empty">
        <Icon name="alert" size={22} />
        <p>{error}</p>
      </div>
    );
  }
  if (!data) return <Skeleton />;
  const { term, hierarchies, children, smq_memberships } = data;
  const count = (value: string) => smq_memberships.filter((item) => item.scope === value).length;
  const shown = smq_memberships.filter((item) => scope === "all" || item.scope === scope);
  return (
    <article>
      <Head
        term={term}
        title={names(term, mode)}
        sub={term.abbrev ? `缩写 ${term.abbrev}` : undefined}
        tags={
          <>
            <Level level={term.level} />
            {term.level === "LLT" ? <span className={`tag ${term.is_current === "N" ? "risk" : "ok"}`}>{term.is_current === "N" ? "非当前LLT" : "当前LLT"}</span> : <span className="tag ok">当前术语</span>}
            {inBin && <span className="tag accent">已收藏</span>}
          </>
        }
        actions={
          <>
            <Copy text={term.code} label="复制代码" />
            <Copy text={names(term, mode)[0]} label="复制术语" />
            <button className={`btn sm${inBin ? " on" : ""}`} onClick={() => toggleBin(asHit(term, "detail"))}>
              <Icon name="bookmark" size={13} />
              {inBin ? "已在 Bin" : "加入 Bin"}
            </button>
          </>
        }
      />
      <div className="stats">
        <div className="stat">
          <b>{hierarchies.length}</b>
          <span>层级路径数</span>
        </div>
        <div className="stat">
          <b>{children.length}</b>
          <span>直接子级</span>
        </div>
        <div className="stat">
          <b>{count("2")}</b>
          <span>狭义 SMQ</span>
        </div>
        <div className="stat">
          <b>{count("1")}</b>
          <span>广义 SMQ</span>
        </div>
      </div>
      <section className="section">
        <div className="section-head">
          <h3>父系层级路径</h3>
          <span className="count">{hierarchies.length}</span>
          <span className="spacer" />
          <button
            className="btn sm ghost"
            onClick={() =>
              csvFile(
                `meddra_hierarchy_${term.level}_${term.code}`,
                hierarchies.map((path) => Object.fromEntries(Object.entries(path).map(([key, value]) => [COLUMNS[key] || key, value]))),
              )
            }
          >
            <Icon name="download" size={13} />
            导出路径CSV
          </button>
        </div>
        {hierarchies.map((path, at) => (
          <Path key={at} path={path} term={term} mode={mode} pick={pick} />
        ))}
        {!hierarchies.length && <p className="muted small">没有层级路径记录。</p>}
      </section>
      {term.level !== "LLT" && (
        <Fold title="直接子级" count={children.length} open={open} toggle={() => setOpen(!open)}>
          <div className="links">
            {children.map((child) => (
              <button key={child.code} className="link" onClick={() => pick(child.level, child.code)}>
                <Level level={child.level} />
                <span className="name">{names(child, mode)[0]}</span>
                <span className="code">{child.code}</span>
                {!!child.children_count && <span className="more">{child.children_count} 个子级</span>}
              </button>
            ))}
          </div>
        </Fold>
      )}
      <section className="section">
        <div className="section-head">
          <h3>SMQ成员关系</h3>
          <span className="count">{smq_memberships.length}</span>
        </div>
        {smq_memberships.length > 0 && <Scopes scope={scope} set={(value) => { setScope(value); setPage(1); }} labels={[["all", "全部"], ["2", `狭义 (${count("2")})`], ["1", `广义 (${count("1")})`]]} />}
        <div className="links">
          {shown.slice((page - 1) * LIMIT, page * LIMIT).map((item) => (
            <button key={item.smq_code} className="link" onClick={() => pick("SMQ", item.smq_code)}>
              <Level level="SMQ" />
              <span className="name">{(mode === "en" ? item.smq_en_name : item.smq_zh_name) || item.smq_en_name}</span>
              <span className="code">{item.smq_code}</span>
              <span className={`tag${item.scope === "2" ? " accent" : ""}`}>{item.scope_label}</span>
              <span className={`tag ${item.status === "A" ? "ok" : "risk"}`}>{item.status_label}</span>
            </button>
          ))}
        </div>
        <Pager page={page} pages={Math.ceil(shown.length / LIMIT)} go={setPage} />
      </section>
    </article>
  );
}

function SmqDetail({ code, version, mode }: { code: string; version: string; mode: Mode }) {
  const { data, error } = useApi<SmqDetails, SmqDetails>("GET", `/api/smq/${code}`, { version }, [code, version]);
  const [scope, setScope] = useState("all");
  const [page, setPage] = useState(1);
  const inBin = use((state) => state.bin.some((item) => item.level === "SMQ" && item.code === code));
  const pick = (level: LevelName, id: string) => set({ selected: { level, code: id } });
  if (error) {
    return (
      <div className="empty">
        <Icon name="alert" size={22} />
        <p>{error}</p>
      </div>
    );
  }
  if (!data) return <Skeleton />;
  const { smq, parents, children, content } = data;
  const count = (value: string) => content.filter((item) => item.scope === value).length;
  const shown = content.filter((item) => scope === "all" || item.scope === scope);
  const description = (mode === "en" ? smq.en_description : smq.zh_description) || smq.en_description;
  const note = (mode === "en" ? smq.en_note : smq.zh_note) || smq.en_note;
  const saved = asHit({ ...smq, is_current: smq.status } as unknown as Term, "smq");
  return (
    <article>
      <Head
        term={smq}
        title={names(smq, mode)}
        sub={`MedDRA ${smq.version} · 层级 ${smq.smq_level}`}
        tags={
          <>
            <Level level="SMQ" />
            <span className={`tag ${smq.status === "A" ? "ok" : "risk"}`}>{smq.status === "A" ? "当前" : "非当前"}</span>
            {smq.algorithmic === "Y" && <span className="tag info">算法式</span>}
            {inBin && <span className="tag accent">已收藏</span>}
          </>
        }
        actions={
          <>
            <Copy text={smq.smq_code} label="复制代码" />
            <Copy text={names(smq, mode)[0]} label="复制术语" />
            <button className="btn sm" onClick={() => csvFile(`smq_${smq.smq_code}`, content as unknown as Record<string, unknown>[])}>
              导出SMQ
            </button>
            <button className={`btn sm${inBin ? " on" : ""}`} onClick={() => toggleBin(saved)}>
              <Icon name="bookmark" size={13} />
              {inBin ? "已在 Bin" : "加入 Bin"}
            </button>
          </>
        }
      />
      <div className="stats">
        <div className="stat">
          <b>{content.length}</b>
          <span>包含总数</span>
        </div>
        <div className="stat">
          <b>{count("2")}</b>
          <span>狭义 Narrow</span>
        </div>
        <div className="stat">
          <b>{count("1")}</b>
          <span>广义 Broad</span>
        </div>
        <div className="stat">
          <b>{count("0")}</b>
          <span>子级 SMQ</span>
        </div>
      </div>
      <section className="section">
        <div className="section-head">
          <h3>SMQ说明</h3>
        </div>
        <p>{description || "无说明"}</p>
        {note && <p className="muted small">备注：{note}</p>}
      </section>
      {parents.length > 0 && (
        <section className="section">
          <div className="section-head">
            <h3>上级 SMQ</h3>
            <span className="count">{parents.length}</span>
          </div>
          <div className="links">
            {parents.map((parent) => (
              <button key={parent.smq_code} className="link" onClick={() => pick("SMQ", parent.smq_code)}>
                <Level level="SMQ" />
                <span className="name">{names(parent, mode)[0]}</span>
                <span className="code">{parent.smq_code}</span>
              </button>
            ))}
          </div>
        </section>
      )}
      <section className="section">
        <div className="section-head">
          <h3>包含术语</h3>
          <span className="count">{content.length}</span>
        </div>
        {content.length > 0 && (
          <Scopes
            scope={scope}
            set={(value) => {
              setScope(value);
              setPage(1);
            }}
            labels={[["all", "全部"], ["2", `狭义 (${count("2")})`], ["1", `广义 (${count("1")})`], ["0", `子SMQ (${count("0")})`]]}
          />
        )}
        <div className="links">
          {shown.slice((page - 1) * LIMIT, page * LIMIT).map((item) => (
            <button key={`${item.smq_code}:${item.term_code}`} className="link" onClick={() => pick(item.term_level as LevelName, item.term_code)}>
              <Level level={item.term_level} />
              <span className="name">{(mode === "en" ? item.en_name : item.zh_name) || item.en_name || item.zh_name}</span>
              <span className="code">{item.term_code}</span>
              <span className={`tag${item.scope === "2" ? " accent" : ""}`}>{item.scope_label}</span>
              <span className={`tag ${item.status === "A" ? "ok" : "risk"}`}>{item.status_label}</span>
            </button>
          ))}
        </div>
        <Pager page={page} pages={Math.ceil(shown.length / LIMIT)} go={setPage} />
      </section>
    </article>
  );
}

/** The inspector: everything known about the selected term or SMQ. */
export function Inspector() {
  const selected = use((state) => state.selected);
  const version = use((state) => state.version);
  const mode = use((state) => state.mode);
  if (!selected) return null;
  return selected.level === "SMQ" ? <SmqDetail key={selected.code} code={selected.code} version={version} mode={mode} /> : <TermDetail key={`${selected.level}:${selected.code}`} level={selected.level} code={selected.code} version={version} mode={mode} />;
}
