import { useEffect, useState } from "react";
import { forget, once } from "./api";
import { ask, get, openDetail, savePrefs, set, toast, use } from "./state";
import { Confirm, Drawer, Icon, Toast, useKey } from "./ui";
import Search from "./Search";
import Browse from "./Browse";
import Coding from "./Coding";
import { Inspector } from "./Detail";
import { BinDrawer, HistoryDrawer, Settings, languageLabel } from "./Misc";
import type { Bootstrap, Mode, RuntimeInfo, Tab } from "./types";

const TABS: [Tab, string][] = [["search", "搜索"], ["browse", "浏览"], ["coding", "编码"]];
const MODES: [Mode, string][] = [["zh", "中文"], ["en", "英文"], ["both", "双语"]];
const MOBILE = /Android|iPhone|iPad|iPod|Mobile/i.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && "ontouchend" in document && window.innerWidth <= 1180);

/** Keep the dictionary state of the selected version current: fast while an index builds, slowly once it is ready. */
function useBootstrap() {
  const version = use((state) => state.version);
  const stopped = use((state) => state.stopped);
  const [round, setRound] = useState(0);
  useEffect(() => {
    if (stopped) return;
    let live = true;
    let timer = 0;
    const poll = async () => {
      try {
        const data = await once<Bootstrap>("GET", "/api/bootstrap", { version: version || undefined });
        if (!live) return;
        if (get().dictionary?.source_signature !== data.dictionary?.source_signature) forget(); // another index answers now
        const chosen = data.releases.some((item) => item.version === version) ? version : data.releases.find((item) => item.usable)?.version || "";
        set({ boot: "ok", runtime: data.runtime, index: data.index, dictionary: data.dictionary, releases: data.releases, roots: data.roots, version: chosen });
        if (chosen !== version) savePrefs();
        timer = window.setTimeout(poll, data.index.state === "ready" ? 15000 : 700);
      } catch (failure) {
        if (!live) return;
        set({ boot: get().runtime ? get().boot : "offline", notice: (failure as Error).message });
        timer = window.setTimeout(poll, 2500);
      }
    };
    void poll();
    return () => {
      live = false;
      window.clearTimeout(timer);
    };
  }, [version, round, stopped]);
  return () => setRound((value) => value + 1);
}

function Progress({ retry, settings }: { retry: () => void; settings: () => void }) {
  const index = use((state) => state.index);
  if (!index || (index.state !== "running" && index.state !== "error")) return null;
  const failed = index.state === "error";
  return (
    <div className={`progress${failed ? " error" : ""}`} role="status">
      <strong>{failed ? "索引失败" : "正在建立本地索引"}</strong>
      <span className="small">
        MedDRA {index.version || "本地词典"} · {index.error || index.message || "准备中"}
      </span>
      <span className="num">{index.percent}%</span>
      <div className="meter">
        <i style={{ width: `${index.percent}%` }} />
      </div>
      {failed && (
        <button className="btn sm" onClick={retry}>
          重试建索引
        </button>
      )}
      {failed && (
        <button className="btn sm ghost" onClick={settings}>
          打开设置
        </button>
      )}
    </div>
  );
}

export default function App() {
  const boot = use((state) => state.boot);
  const runtime = use((state) => state.runtime);
  const stopped = use((state) => state.stopped);
  const notice = use((state) => state.notice);
  const index = use((state) => state.index);
  const dictionary = use((state) => state.dictionary);
  const releases = use((state) => state.releases);
  const version = use((state) => state.version);
  const mode = use((state) => state.mode);
  const tab = use((state) => state.tab);
  const theme = use((state) => state.theme);
  const drawer = use((state) => state.drawer);
  const selected = use((state) => state.selected);
  const bin = use((state) => state.bin);
  const coding = use((state) => state.coding);
  const refresh = useBootstrap();
  const closeDrawer = () => set({ drawer: "" });

  useEffect(() => {
    // "system" is resolved here, so the style sheet needs one dark set of tokens
    const media = window.matchMedia("(prefers-color-scheme: dark)");
    const apply = () => {
      document.documentElement.dataset.theme = theme === "system" ? (media.matches ? "dark" : "light") : theme;
    };
    apply();
    media.addEventListener("change", apply);
    return () => media.removeEventListener("change", apply);
  }, [theme]);

  useEffect(() => {
    window.__meddraHasUnsavedWork = coding.dirty && !stopped; // the Mac app asks before it closes
    const guard = (event: BeforeUnloadEvent) => {
      event.preventDefault();
      event.returnValue = "";
    };
    if (coding.dirty && !stopped) window.addEventListener("beforeunload", guard);
    return () => window.removeEventListener("beforeunload", guard);
  }, [coding.dirty, stopped]);

  useKey((event) => {
    // the physical key: with Option held, a Mac reports the character it typed (™, £, …), not the digit
    const digit = /^Digit([1-8])$/.exec(event.code)?.[1] ?? "";
    const at = ["1", "2", "3"].indexOf(digit);
    if (event.altKey && !event.metaKey && !event.ctrlKey && !event.shiftKey) {
      if (at >= 0) return set({ tab: TABS[at][0] as Tab, drawer: "" });
      if (digit === "4") return set({ drawer: drawer === "bin" ? "" : "bin" });
      if (digit === "5") return set({ drawer: drawer === "history" ? "" : "history" });
      if (digit === "8") return set({ tab: "settings", drawer: "" });
    }
    const typing = (event.target as HTMLElement | null)?.closest("input, textarea, select, [contenteditable]");
    if (event.key === "/" && !typing && !get().confirm) {
      event.preventDefault();
      set({ tab: "search" });
      document.querySelector<HTMLElement>("[data-search]")?.focus();
    }
  });

  const changeVersion = async (next: string) => {
    if (next === version) return;
    const choice = get().coding.dirty
      ? await ask({
          title: `切换至 MedDRA ${next}？`,
          body: "当前批量编码会话绑定在另一个词典版本上。切换后，旧版本的审阅决定将不能修改或导出，直到切回原版本。",
          actions: [{ label: `切换到 ${next}`, value: true }],
        })
      : true;
    if (choice !== true) return;
    set({ version: next, selected: null, drawer: "" });
    savePrefs();
  };
  const pickMode = (next: Mode) => {
    set({ mode: next });
    savePrefs();
  };
  const reindex = async () => {
    try {
      await once("POST", "/api/reindex", { version });
      toast(`已开始重建 MedDRA ${version} 索引`);
      refresh();
    } catch (failure) {
      toast((failure as Error).message, true);
    }
  };
  const exitPortable = async () => {
    const dirty = get().coding.dirty;
    const choice = await ask({
      title: "退出 MedDRA Browser 便携版？",
      body: "确认后将安全停止本地 Python 服务，页面内不再继续轮询。你的词典文件不会受影响。",
      warning: dirty ? "当前批量编码工作区仍有未导出的审阅草稿（仅保存在内存中，关闭后将丢失）。建议先返回导出。" : undefined,
      actions: dirty ? [{ label: "返回批量编码导出", value: "back" }, { label: "仍要退出便携版", value: true }] : [{ label: "确认退出便携版", value: true }],
    });
    if (choice === "back") return set({ tab: "coding" });
    if (choice !== true) return;
    try {
      await once("POST", "/api/runtime/shutdown", {}, {});
    } catch {
      /* the service may already be gone */
    }
    const deadline = Date.now() + 6000;
    for (;;) {
      await new Promise((resolve) => setTimeout(resolve, 150));
      try {
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 600);
        const info = await once<RuntimeInfo>("GET", "/api/runtime-info", {}, undefined, controller.signal);
        clearTimeout(timer);
        if (info.instance_id !== runtime?.instance_id || Date.now() >= deadline) break;
      } catch {
        break;
      }
    }
    if (Date.now() >= deadline) toast("本地服务仍在退出，可在启动窗口查看状态。");
    set({ stopped: true, drawer: "", selected: null });
  };
  const reconnect = async () => {
    try {
      await once("GET", "/api/runtime-info");
      set({ stopped: false, boot: "ok", notice: "" });
      refresh();
    } catch {
      toast("暂未检测到本地服务，请先重新运行第一步启动器。", true);
    }
  };

  if (MOBILE) {
    return (
      <main className="full">
        <img src="brand/app-icon-256.png" alt="" />
        <h1>建议使用电脑端打开</h1>
        <p>MedDRA 编码查询需要同时查看层级树、详情关系、Research Bin 和导出结果。手机或小尺寸平板会影响医学编码判断，请在 Mac 或 Windows 的桌面浏览器中使用。</p>
        <span>本地词典数据不会上传；请在电脑端启动同一套 MedDRA Browser。</span>
      </main>
    );
  }
  if (stopped || boot === "offline") {
    return (
      <main className="full">
        <img src="brand/app-icon-256.png" alt="MedDRA Browser" />
        <h1>{stopped ? "MedDRA Browser 便携版服务已停止" : "暂时连不上本地服务"}</h1>
        <p>{stopped ? "所有后端轮询已暂停 · 词典目录及本机环境完好保留。" : "页面已打开，但本地词典服务没有应答。"}</p>
        {stopped && (
          <p>
            可以关闭此标签页；如需重新使用，请重新运行第一步启动器（Windows：<code>【Windows】第一步：请双击我运行.bat</code>，Mac：<code>【Mac】第一步：请双击我运行.command</code>），或重新打开第二步 HTML 入口页。
          </p>
        )}
        <button className="btn primary" onClick={reconnect}>
          <Icon name="retry" size={14} />
          重新检测连接
        </button>
        <Toast />
      </main>
    );
  }

  const portable = runtime?.distribution_mode === "portable" && runtime.shutdown_available;
  const languages = dictionary?.available_languages || releases.find((item) => item.version === version)?.available_languages || [];
  const missing = (wanted: Mode) => wanted !== "both" && dictionary && !languages.includes(wanted);
  return (
    <div className="app">
      <header className="bar">
        <div className="brand">
          <img src="brand/app-icon-256.png" alt="" />
          <b>MedDRA Browser</b>
          {dictionary && (
            <span className="pill accent">
              MedDRA {dictionary.version} · {languages.length > 1 ? "双语" : languages.includes("zh") ? "仅中文" : "仅英文"}
            </span>
          )}
        </div>
        <nav className="tabs" role="tablist" aria-label="工作区">
          {TABS.map(([key, label]) => (
            <button
              key={key}
              role="tab"
              aria-selected={tab === key}
              className={`tab${tab === key ? " active" : ""}${coding.dirty ? " dirty" : ""}`}
              onClick={() => set({ tab: key as Tab, drawer: "", ...(key === "coding" ? { selected: null } : {}) })} // the coding tab has no inspector column: a selection made elsewhere must not open as a drawer here
            >
              {label}
              {key === "coding" && coding.total > 0 && <span className="count">{coding.pending || coding.total}</span>}
            </button>
          ))}
        </nav>
        <div className="bar-right">
          <div className="seg" role="group" aria-label="显示语言">
            {MODES.map(([value, label]) => (
              <button key={value} className={mode === value ? "active" : ""} title={missing(value) ? `当前版本仅含${value === "zh" ? "英文" : "中文"}词典，将回退显示${value === "zh" ? "英文" : "中文"}` : undefined} onClick={() => pickMode(value)}>
                {label}
              </button>
            ))}
          </div>
          <select className="input sm" title="选择MedDRA版本" aria-label="MedDRA 版本" value={version} onChange={(event) => void changeVersion(event.target.value)}>
            {!releases.length && <option value="">未绑定词典</option>}
            {releases.map((release) => (
              <option key={release.version} value={release.version}>
                MedDRA {release.version}（{release.complete ? languageLabel(release) : `缺少 ${release.missing_languages.join("、")}`}）
              </option>
            ))}
          </select>
          <span className="vr" />
          <button className={`icon-btn${drawer === "bin" ? " active" : ""}`} title="Research Bin（Alt+4）" aria-label="Research Bin" onClick={() => set({ drawer: drawer === "bin" ? "" : "bin" })}>
            <Icon name="bookmark" />
            {!!bin.length && <span className="count">{bin.length}</span>}
          </button>
          <button className={`icon-btn${drawer === "history" ? " active" : ""}`} title="历史记录（Alt+5）" aria-label="历史记录" onClick={() => set({ drawer: drawer === "history" ? "" : "history" })}>
            <Icon name="history" />
          </button>
          {tab === "search" && selected && (
            <button className="icon-btn" title="清空搜索" aria-label="清空搜索" onClick={() => set({ clearAt: Date.now(), selected: null })}>
              <Icon name="x" />
            </button>
          )}
          <button className={`icon-btn${tab === "settings" ? " active" : ""}`} title="词典来源与索引设置（Alt+8）" aria-label="设置" onClick={() => set({ tab: "settings", drawer: "" })}>
            <Icon name="settings" />
          </button>
          {portable && (
            <button className="icon-btn danger" title="停止本地便携版服务并关闭后端" aria-label="退出便携版" onClick={() => void exitPortable()}>
              <Icon name="power" />
            </button>
          )}
        </div>
      </header>
      <Progress retry={() => void reindex()} settings={() => set({ tab: "settings" })} />
      <div className="workspace">
        {tab === "search" && <Search />}
        {tab === "browse" && <Browse />}
        {tab === "settings" && <Settings exit={() => set({ tab: "search" })} refresh={refresh} changeVersion={(next) => void changeVersion(next)} exitPortable={() => void exitPortable()} />}
        <main className="main fill" hidden={tab !== "coding"}>
          <Coding onOpenDetail={openDetail} />
        </main>
      </div>
      {tab === "coding" && selected && (
        <Drawer title="详情" close={() => set({ selected: null })}>
          <Inspector />
        </Drawer>
      )}
      {drawer === "bin" && <BinDrawer close={closeDrawer} />}
      {drawer === "history" && <HistoryDrawer close={closeDrawer} />}
      <Confirm />
      <Toast />
    </div>
  );
}
