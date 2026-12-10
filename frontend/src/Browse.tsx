import { useMemo, useState } from "react";
import { api } from "./api";
import { asHit, keyOf, keep, log, pickDictionary, set, toast, toggleBin, use } from "./state";
import { Drawer, Icon, Level, Pager, Resizer, Title, names, useApi, useWide } from "./ui";
import { Inspector } from "./Detail";
import type { Level as LevelName, Term } from "./types";

const PAGE = 48;
// a node without children only has its own details to show
const leaf = (node: Term) => node.level === "LLT" || node.has_children === false;

type Target = { level: LevelName; code: string };
const args = (view: string, node: Term | undefined, version: string) => ({ ...(node ? (view === "soc" ? { level: node.level, code: node.code } : { code: node.code }) : {}), version });

function Cards({ nodes, enter, pick, save }: { nodes: Term[]; enter: (node: Term) => void; pick: (node: Term) => void; save: (node: Term) => void }) {
  const mode = use((state) => state.mode);
  const [page, setPage] = useState(1);
  if (!nodes.length) return <p className="empty">当前节点没有可展开的下层级。</p>;
  return (
    <>
      <div className="cards">
        {nodes.slice((page - 1) * PAGE, page * PAGE).map((node) => (
          <article key={keyOf(node)} className="card">
            <button className="card-body" onClick={() => (leaf(node) ? pick(node) : enter(node))}>
              <span className="inline">
                <Level level={node.level} />
                <Title item={node} mode={mode} />
              </span>
              <span className="row-sub">
                <span className="code">{node.code}</span>
                {node.level === "LLT" && node.is_current === "N" && <span className="tag warn">非当前LLT</span>}
                {node.level !== "LLT" && <span>{node.children_count ?? 0} 个子级</span>}
              </span>
            </button>
            <div className="card-foot">
              {leaf(node) ? (
                <button className="btn sm primary" onClick={() => pick(node)}>
                  详情
                </button>
              ) : (
                <>
                  <button className="btn sm primary" onClick={() => enter(node)}>
                    进入下级
                  </button>
                  <button className="btn sm" onClick={() => pick(node)}>
                    详情
                  </button>
                </>
              )}
              <span className="spacer" />
              <button className="btn sm ghost" onClick={() => save(node)}>
                收藏
              </button>
            </div>
          </article>
        ))}
      </div>
      <Pager page={page} pages={Math.ceil(nodes.length / PAGE)} go={setPage} text={`显示 ${(page - 1) * PAGE + 1}–${Math.min(page * PAGE, nodes.length)} / 共 ${nodes.length} 项`} />
    </>
  );
}

export default function Browse() {
  const version = use((state) => state.version);
  const mode = use((state) => state.mode);
  const selected = use((state) => state.selected);
  const dictionary = use((state) => state.dictionary);
  const index = use((state) => state.index);
  const panes = use((state) => state.panes);
  const wide = useWide();
  const [view, setView] = useState<"soc" | "smq">("soc");
  const [filter, setFilter] = useState("");
  const [stack, setStack] = useState<Term[]>([]);
  const [open, setOpen] = useState<Record<string, boolean>>({});
  const [loaded, setLoaded] = useState<Record<string, Term[]>>({});
  const [busy, setBusy] = useState("");
  const [tree, setTree] = useState(false); // the tree is a drawer on a narrow window

  const ready = !!dictionary && dictionary.version === version && index?.state === "ready";
  const node = stack[stack.length - 1];
  const roots = useApi<{ nodes: Term[] }, Term[]>("GET", `/api/tree/${view}`, { version }, [version, view], (data) => data.nodes);
  const kids = useApi<{ nodes: Term[] }, Term[]>("GET", `/api/tree/${view}`, args(view, node, version), [version, view, node], (data) => data.nodes);

  const rows = useMemo(() => {
    // every node loaded so far, parents kept above a matching child while a filter is on
    const out: { node: Term; depth: number; expanded: boolean }[] = [];
    const needle = filter.trim().toLowerCase();
    const walk = (nodes: Term[], depth: number) =>
      nodes.forEach((item) => {
        const key = keyOf(item);
        const found = loaded[key];
        const hit = !needle || `${item.en_name} ${item.zh_name} ${item.code}`.toLowerCase().includes(needle);
        const expanded = needle ? !!found?.length : !!open[key];
        if (hit || found?.length) out.push({ node: item, depth, expanded });
        if (found && expanded) walk(found, depth + 1);
      });
    walk(roots.data || [], 0);
    return out;
  }, [roots.data, loaded, open, filter]);

  const toggle = async (item: Term) => {
    const key = keyOf(item);
    if (loaded[key]) {
      setOpen((current) => ({ ...current, [key]: !current[key] }));
      return;
    }
    setBusy(key);
    try {
      const data = await api<{ nodes: Term[] }>("GET", `/api/tree/${view}`, args(view, item, version));
      setLoaded((current) => ({ ...current, [key]: data.nodes }));
      setOpen((current) => ({ ...current, [key]: true }));
    } catch (failure) {
      toast((failure as Error).message, true);
    } finally {
      setBusy("");
    }
  };
  const choose = (item: Term) => {
    if (view === "soc") enter(item);
    else pick(item);
  };
  const select = (target: Target) => {
    set({ selected: target });
    setTree(false);
  };
  const pick = (item: Term) => select({ level: item.level, code: item.code });
  const enter = (item: Term) => {
    setStack([...stack, item]);
    pick(item);
    log("层级浏览", names(item, mode)[0], { level: item.level, code: item.code });
  };
  const save = (item: Term) => toggleBin(asHit(item, "browse"));
  const close = () => set({ selected: null });
  // the two hierarchies share nothing but the window: a path or an open branch of one is meaningless in the other
  const switchView = (next: "soc" | "smq") => {
    setView(next);
    setStack([]);
    setLoaded({});
    setOpen({});
    setFilter("");
  };

  const treePane = (
    <>
      <div className="pane-head">
        <div className="seg" role="tablist" aria-label="层级树">
          <button className={view === "soc" ? "active" : ""} onClick={() => switchView("soc")}>
            SOC层级
          </button>
          <button className={view === "smq" ? "active" : ""} onClick={() => switchView("smq")}>
            SMQ层级
          </button>
        </div>
        <input className="input sm" aria-label="筛选层级" placeholder={`筛选 ${view === "soc" ? "SOC" : "SMQ"} 名称或代码`} value={filter} onChange={(event) => setFilter(event.target.value)} />
        {filter && (
          <button className="icon-btn" aria-label="清空层级筛选" onClick={() => setFilter("")}>
            <Icon name="x" size={14} />
          </button>
        )}
      </div>
      <div className="scroll" role="tree" aria-label={view === "soc" ? "SOC 层级" : "SMQ 层级"}>
        {!ready && <p className="muted small pad">{dictionary ? "词典索引正在准备，完成后这里会显示SOC/SMQ层级。" : "请先绑定本地 MedDRA ASCII 词典文件夹。"}</p>}
        {ready && !rows.length && <p className="muted small pad">{filter ? "当前筛选下无匹配节点（筛选范围是已展开的层级）" : "没有可显示的层级。"}</p>}
        {rows.map(({ node: item, depth, expanded }) => (
          <button
            key={keyOf(item)}
            className={`tree-row${selected?.code === item.code && selected.level === item.level ? " active" : ""}`}
            style={{ paddingLeft: 4 + depth * 14 }}
            role="treeitem"
            aria-expanded={item.has_children ? expanded : undefined}
            onClick={() => choose(item)}
          >
            <span
              className={`toggle${busy === keyOf(item) ? " spin" : ""}`}
              aria-hidden="true"
              onClick={(event) => {
                event.stopPropagation();
                if (item.has_children !== false && item.level !== "LLT") toggle(item);
              }}
            >
              {item.level !== "LLT" && item.has_children !== false && <Icon name={expanded ? "down" : "right"} size={12} />}
            </span>
            <Level level={item.level} />
            <span className="name">{names(item, mode)[0]}</span>
            <span className="code">{item.code}</span>
          </button>
        ))}
      </div>
    </>
  );

  const [main, other] = node ? names(node, mode) : ["", ""];
  const body = (
    <main className="main">
      {!dictionary ? (
        <div className="empty">
          <img src="brand/app-icon-256.png" alt="" />
          <h2>还没有可浏览的词典</h2>
          <p>请先绑定本地 MedDRA ASCII 词典文件夹。</p>
          <button className="btn primary" onClick={() => void pickDictionary()}>
            选择词典文件夹
          </button>
        </div>
      ) : (
        <>
          {!wide && (
            <div className="filters">
              <button className="btn" onClick={() => setTree(true)}>
                <Icon name="tree" size={14} />
                层级树
              </button>
              <span className="muted small">{view === "soc" ? "SOC 层级" : "SMQ 层级"}</span>
            </div>
          )}
          <nav className="crumbs" aria-label="浏览路径">
            <button onClick={() => setStack([])}>{view === "soc" ? "全部 SOC" : "全部 SMQ"}</button>
            {stack.map((item, at) => (
              <span key={keyOf(item)} className="inline">
                <Icon name="right" size={12} />
                <button onClick={() => setStack(stack.slice(0, at + 1))}>{names(item, mode)[0]}</button>
              </span>
            ))}
          </nav>
          {node && (
            <div className="hero">
              <div className="hero-body">
                <div className="tags">
                  <Level level={node.level} />
                  {node.level === "LLT" && node.is_current === "N" && <span className="tag risk">非当前LLT</span>}
                </div>
                <h1 className="hero-title">
                  {main}
                  {other && <small>{other}</small>}
                </h1>
                <div className="hero-meta">
                  <span className="code">{node.code}</span>
                  <span>
                    下级共 {kids.data?.length ?? node.children_count ?? 0} 项{kids.loading ? " · 载入中…" : ""}
                  </span>
                  {kids.error && <span className="tag risk">{kids.error}</span>}
                </div>
              </div>
              <div className="hero-actions">
                <button className="btn" onClick={() => setStack(stack.slice(0, -1))}>
                  <Icon name="left" size={13} />
                  返回上级
                </button>
                <button className="btn" onClick={() => pick(node)}>
                  打开详情
                </button>
                <button className="btn ghost" onClick={() => save(node)}>
                  收藏
                </button>
              </div>
            </div>
          )}
          {!node && (
            <div className="empty tight">
              <h2>{view === "soc" ? "从系统器官分类开始" : "标准 MedDRA 查询"}</h2>
              <p>{view === "soc" ? "选一个 SOC，逐级向下到 HLGT、HLT、PT，最后是 LLT。" : "按治疗领域整理的术语集合，点击查看它包含的术语和子查询。"}</p>
            </div>
          )}
          {ready && <Cards key={`${view}:${node ? keyOf(node) : "root"}`} nodes={node ? kids.data || [] : roots.data || []} enter={enter} pick={pick} save={save} />}
          {ready && !(node ? kids.data : roots.data) && <div role="status" aria-label="正在载入">{[0, 1, 2].map((item) => <div key={item} className="skeleton" />)}</div>}
        </>
      )}
    </main>
  );

  const inspector =
    selected &&
    (wide ? (
      <>
        <Resizer value={panes.right} grow={-1} min={320} max={() => window.innerWidth - 520} home={400} label="详情面板宽度" change={(right) => { set({ panes: { ...panes, right } }); keep("meddra.panes", { ...panes, right }); }} />
        <div className="pane inspector" style={{ width: panes.right }}>
          <div className="scroll">
            <Inspector />
          </div>
        </div>
      </>
    ) : (
      <Drawer title="详情" close={close}>
        <Inspector />
      </Drawer>
    ));

  return wide ? (
    <div className={`view with-tree${selected ? "" : " no-inspector"}`}>
      <aside className="pane tree-pane" style={{ width: panes.left }}>
        {treePane}
      </aside>
      <Resizer value={panes.left} grow={1} min={200} max={() => window.innerWidth - 640} home={280} label="层级树宽度" change={(left) => { set({ panes: { ...panes, left } }); keep("meddra.panes", { ...panes, left }); }} />
      {body}
      {inspector}
    </div>
  ) : (
    <div className="view no-inspector">
      {body}
      {tree && (
        <Drawer title="层级" close={() => setTree(false)}>
          <div className="pane">{treePane}</div>
        </Drawer>
      )}
      {inspector}
    </div>
  );
}
