import { useMemo, useRef, useState } from "react";
import { csvFile, jsonFile, once, parseCsv } from "./api";
import { ask, keep, openDetail, pickDictionary, savePrefs, set, toast, use } from "./state";
import { Drawer, Icon, OptionsRow, ResultRow, fmt, useApi } from "./ui";
import type { Hit, HistoryEntry, Release, SynonymRow } from "./types";

export const languageLabel = (release: Release) => (release.complete ? "双语" : release.available_languages.includes("zh") ? "仅中文" : "仅英文");

export function BinDrawer({ close }: { close: () => void }) {
  const bin = use((state) => state.bin);
  const [filter, setFilter] = useState("");
  const file = useRef<HTMLInputElement>(null);
  const shown = useMemo(() => (filter ? bin.filter((item) => `${item.en_name} ${item.zh_name} ${item.code} ${item.level} ${item.category_label}`.toLowerCase().includes(filter.toLowerCase())) : bin), [bin, filter]);
  const clear = async () => {
    if (await ask({ title: "清空 Research Bin？", body: `确定要清空当前保存的 ${bin.length} 条收藏术语吗？`, actions: [{ label: "确认清空", kind: "danger" }] })) {
      set({ bin: [] });
      keep("meddra.bin", []);
      toast("已清空 Research Bin");
    }
  };
  const load = async (picked?: File) => {
    if (!picked) return;
    let rows: Record<string, unknown>[] = [];
    try {
      const text = (await picked.text()).replace(/^\ufeff/, "");
      if (text.trim().startsWith("[")) rows = JSON.parse(text);
      else {
        const [head, ...body] = parseCsv(text);
        rows = body.map((line) => Object.fromEntries(head.map((key, at) => [key, line[at] ?? ""])));
      }
    } catch {
      rows = [];
    }
    const clean = rows
      .filter((row) => row && row.code && row.level)
      .map((row) => ({ ...row, category: row.category || "import", category_label: row.category_label || "导入", matched_field: row.matched_field || "Research Bin", score: Number(row.score) || 0, reason: row.reason || "Research Bin导入" }) as Hit);
    if (!clean.length) return toast("导入失败：文件不是有效 JSON 或 CSV", true);
    set({ bin: clean });
    keep("meddra.bin", clean);
    toast("Research Bin 已导入");
  };
  return (
    <Drawer
      title={`Research Bin`}
      close={close}
      foot={
        <>
          <button className="btn" disabled={!bin.length} onClick={() => jsonFile("meddra_research_bin", bin)}>
            导出JSON
          </button>
          <button className="btn" disabled={!bin.length} onClick={() => csvFile("meddra_research_bin", bin as unknown as Record<string, unknown>[])}>
            导出CSV
          </button>
          <button className="btn" onClick={() => file.current?.click()}>
            导入 Bin
          </button>
          <span className="spacer" />
          <button className="btn danger" disabled={!bin.length} onClick={clear}>
            清空
          </button>
          <input ref={file} type="file" accept=".json,.csv,text/csv" hidden onChange={(event) => load(event.target.files?.[0])} />
        </>
      }
    >
      <input className="input wide" aria-label="筛选收藏" placeholder="筛选已收藏术语名称、级别或代码" value={filter} onChange={(event) => setFilter(event.target.value)} />
      <p className="muted small gap">
        已收藏 {bin.length} 条 · 当前显示 {shown.length} 条（本地持久保存）
      </p>
      {bin.length === 0 ? (
        <p className="empty">Research Bin 为空，可在搜索或详情页点击加入。</p>
      ) : shown.length === 0 ? (
        <p className="empty">当前筛选下无匹配收藏项</p>
      ) : (
        <div className="list">
          {shown.map((item) => (
            <ResultRow
              key={`${item.level}:${item.code}`}
              hit={item}
              remove
              pick={() => {
                openDetail(item.level as keyof typeof LEVELS, item.code);
                set({ drawer: "" });
              }}
            />
          ))}
        </div>
      )}
    </Drawer>
  );
}
const LEVELS = { SOC: 1, HLGT: 1, HLT: 1, PT: 1, LLT: 1, SMQ: 1 } as const;

export function HistoryDrawer({ close }: { close: () => void }) {
  const history = use((state) => state.history);
  const open = (row: HistoryEntry) => {
    if (row.action.includes("搜索")) {
      lastRun += 1;
      set({ run: { query: row.text, at: lastRun }, tab: "search", drawer: "" });
    } else if (row.level && row.code) {
      openDetail(row.level, row.code);
      set({ drawer: "" });
    }
  };
  return (
    <Drawer
      title={`操作历史 (${history.length})`}
      close={close}
      foot={
        <>
          <span className="muted small">最多保留 100 条，保存在本机</span>
          <span className="spacer" />
          <button
            className="btn danger"
            disabled={!history.length}
            onClick={() => {
              set({ history: [] });
              keep("meddra.history", []);
            }}
          >
            清空历史
          </button>
        </>
      }
    >
      {!history.length ? (
        <p className="empty">暂无搜索或浏览历史记录</p>
      ) : (
        <div className="list">
          {history.map((row, at) => (
            <button key={`${row.at}:${at}`} className="row" onClick={() => open(row)}>
              <span className="tag">{row.action}</span>
              <div className="row-main">
                <span className="row-title">{row.text}</span>
                <span className="row-sub">
                  {row.version ? `v${row.version}` : ""}
                  <span>{row.at}</span>
                </span>
              </div>
              <Icon name="right" size={14} />
            </button>
          ))}
        </div>
      )}
    </Drawer>
  );
}
let lastRun = 0;

export function Settings({ exit, refresh, changeVersion, exitPortable }: { exit: () => void; refresh: () => void; changeVersion: (version: string) => void; exitPortable: () => void }) {
  const version = use((state) => state.version);
  const dictionary = use((state) => state.dictionary);
  const releases = use((state) => state.releases);
  const roots = use((state) => state.roots);
  const runtime = use((state) => state.runtime);
  const theme = use((state) => state.theme);
  const [path, setPath] = useState("");
  const [lang, setLang] = useState<"zh" | "en">("zh");
  const synonyms = useApi<{ results: SynonymRow[] }, SynonymRow[]>("GET", "/api/synonyms", { lang, limit: 120, version }, [lang, version], (data) => data.results);
  const bound = async (added: Promise<"added" | "cancelled" | "failed">) => {
    if ((await added) === "added") refresh();
  };
  return (
    <main className="main">
      <div className="settings">
        <div className="page-title">
          <button className="btn ghost" onClick={exit}>
            <Icon name="left" size={14} />
            返回
          </button>
          <h1 className="hero-title">设置</h1>
        </div>
        {!releases.length && (
          <div className="banner warn">
            还没有绑定 MedDRA 词典。请点击下方「选择词典文件夹」，在 Windows 文件管理器或 Mac Finder 里选择你的 MedDRA 文件夹，选中上级文件夹也可以。
          </div>
        )}
        <div className="settings-grid">
          <section className="card">
            <h2>绑定 MedDRA 词典文件夹</h2>
            <p>
              选择包含 <code>soc.asc</code>、<code>pt.asc</code>、<code>llt.asc</code>、<code>mdhier.asc</code> 等文件的目录，或包含多语言、多版本词典的上级目录（如 MedDRA_29_0_Chinese、MedDRA_29_0_English、MedAscii、ascii-290）。索引完全在本机生成。
            </p>
            <div className="inline">
              {["soc.asc", "pt.asc", "llt.asc", "mdhier.asc", "smq_list.asc", "smq_content.asc"].map((name) => (
                <span key={name} className="tag">
                  {name}
                </span>
              ))}
            </div>
            <button className="btn primary" onClick={() => bound(pickDictionary())}>
              选择词典文件夹
            </button>
            <div className="inline">
              <input className="input" aria-label="词典文件夹路径" placeholder="找不到选择窗口时，可把词典文件夹路径粘贴到这里" value={path} onChange={(event) => setPath(event.target.value)} />
              <button
                className="btn"
                onClick={async () => {
                  if (!path.trim()) return toast("请先输入词典文件夹路径");
                  try {
                    await once("POST", "/api/source-roots", {}, { path: path.trim() });
                    toast("已绑定词典文件夹，正在建立本地索引");
                    setPath("");
                    refresh();
                  } catch (failure) {
                    toast((failure as Error).message, true);
                  }
                }}
              >
                手动加入路径
              </button>
            </div>
          </section>

          <section className="card">
            <h2>已识别 MedDRA 版本 ({releases.length})</h2>
            <div className="versions">
              {releases.map((release) => (
                <div key={release.version} className="link">
                  <span className="name">
                    MedDRA {release.version}
                    <span className="muted small"> · {release.complete ? languageLabel(release) : `${languageLabel(release)}，缺少 ${release.missing_languages.join("、")}`}</span>
                  </span>
                  {release.version === version ? (
                    <span className="tag ok">当前使用</span>
                  ) : (
                    <button className="btn sm" onClick={() => changeVersion(release.version)}>
                      切换
                    </button>
                  )}
                </div>
              ))}
              {!releases.length && <p>未识别到 MedDRA 版本。</p>}
            </div>
            {roots.some((root) => !root.exists) && <p className="tag risk">有词典文件夹不可读取，请重新选择词典文件夹。</p>}
          </section>

          <section className="card">
            <h2>索引状态</h2>
            {dictionary ? (
              <>
                <div className="tiles">
                  <div className="tile">
                    <b>{fmt(dictionary.smq_count)}</b>
                    <span>SMQ数量</span>
                  </div>
                  {dictionary.term_counts.map((row) => (
                    <div key={row.level} className="tile">
                      <b>{fmt(row.n)}</b>
                      <span>{row.level}</span>
                    </div>
                  ))}
                </div>
                <p>
                  MedDRA {dictionary.version} · {dictionary.available_languages.includes("zh") && dictionary.available_languages.includes("en") ? "双语" : "单语"}
                  {dictionary.skipped_rows > 0 && ` · 跳过 ${dictionary.skipped_rows} 行无法识别的记录`}
                </p>
              </>
            ) : (
              <p className="muted">词典就绪后显示术语数量。</p>
            )}
            <button className="btn" disabled={!version} onClick={() => reindex(version, refresh)}>
              重建当前版本
            </button>
          </section>

          <section className="card">
            <h2>检索选项</h2>
            <p>同义词表放在词典文件夹旁边（MDB4 文件夹）时自动启用。</p>
            <div className="inline">
              <OptionsRow />
            </div>
          </section>

          <section className="card">
            <h2>同义词表预览</h2>
            <div className="inline">
              <button className={`btn${lang === "zh" ? " on" : ""}`} onClick={() => setLang("zh")}>
                查看中文同义词表
              </button>
              <button className={`btn${lang === "en" ? " on" : ""}`} onClick={() => setLang("en")}>
                查看英文同义词表
              </button>
            </div>
            {synonyms.data?.length ? (
              <>
                <p className="muted small">已载入{lang === "zh" ? "中文" : "英文"}同义词表预览（前 {synonyms.data.length} 条）</p>
                <div className="syn">
                  {[...synonyms.data.reduce((groups, row) => groups.set(row.synonym_group, [...(groups.get(row.synonym_group) || []), row.phrase]), new Map<string, string[]>())].map(([group, phrases]) => (
                    <div key={group} className="syn-row">
                      <code>{group}</code>
                      <span>{phrases.join(" · ")}</span>
                    </div>
                  ))}
                </div>
              </>
            ) : (
              !synonyms.loading && !synonyms.error && <p>未找到{lang === "zh" ? "中文" : "英文"}同义词表；如需启用，请把 MDB4 或 MDB41_D241_B123 同义词文件夹放在词典文件夹旁边。</p>
            )}
          </section>

          <section className="card">
            <h2>外观与服务</h2>
            <div className="inline">
              <span className="muted small">主题</span>
              <div className="seg" role="group" aria-label="主题">
                {(["system", "light", "dark"] as const).map((value) => (
                  <button key={value} className={theme === value ? "active" : ""} onClick={() => { set({ theme: value }); savePrefs(); }}>
                    {{ system: "跟随系统", light: "浅色", dark: "深色" }[value]}
                  </button>
                ))}
              </div>
            </div>
            <p>
              MedDRA Browser {runtime?.version}
              {runtime?.distribution_mode === "portable" ? " · 便携版" : runtime?.distribution_mode === "free_mac" ? " · Mac App" : " · 本地开发服务"}
              。所有检索与编码都在本机完成，词典与审阅结果不会上传。
            </p>
            {runtime?.distribution_mode === "portable" && runtime.shutdown_available && (
              <>
                <p>不用时点击「退出便携版」安全关闭本地后端，不留后台端口进程。</p>
                <button className="btn danger" onClick={exitPortable}>
                  <Icon name="power" size={14} />
                  退出便携版
                </button>
              </>
            )}
          </section>
        </div>
      </div>
    </main>
  );
}

async function reindex(version: string, refresh: () => void) {
  try {
    await once("POST", "/api/reindex", { version });
    toast(`已开始重建 MedDRA ${version} 索引`);
    refresh();
  } catch (failure) {
    toast((failure as Error).message, true);
  }
}
