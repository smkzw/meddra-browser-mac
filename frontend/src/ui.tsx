import { memo, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { api, settled, type Query } from "./api";
import { openModal } from "./modal";
import { savePrefs, set, toggleBin, toast, use } from "./state";
import type { Level as LevelName, Mode } from "./types";

// One stroke weight, drawn here: no icon package to ship.
const PATHS: Record<string, string> = {
  search: "M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM16 16l4.5 4.5",
  x: "M6 6l12 12M18 6L6 18",
  right: "M9 5l7 7-7 7",
  down: "M5 9l7 7 7-7",
  left: "M15 5l-7 7 7 7",
  check: "M5 12.5l4.5 4.5L19 7",
  copy: "M9 9h11v12H9zM15 9V3H4v12h5",
  plus: "M12 5v14M5 12h14",
  trash: "M4 7h16M9 7V4h6v3M7 7l1 14h8l1-14M10 11v6M14 11v6",
  bookmark: "M7 3h10v18l-5-4-5 4z",
  history: "M4 12a8 8 0 1 0 2.3-5.7M4 4v5h5M12 8v4.5l3 2",
  settings: "M4 7h9M17 7h3M4 17h3M11 17h9M15 4.5v5M9 14.5v5",
  download: "M12 3v12M7 10l5 5 5-5M4 20h16",
  upload: "M12 15V3M7 8l5-5 5 5M4 20h16",
  power: "M12 3v8M6.3 6.3a8 8 0 1 0 11.4 0",
  file: "M7 2.5h7l5 5V21.5H7zM14 2.5v5h5",
  edit: "M4 20h4L20 8l-4-4L4 16v4zM13.5 6.5l4 4",
  retry: "M20 12a8 8 0 1 1-2.3-5.7M20 4v5h-5",
  alert: "M12 3l10 18H2zM12 10v4.5M12 17.5v.5",
  info: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM12 11v6M12 7.5v.5",
  sun: "M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8zM12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8",
  moon: "M20 14.5A8.5 8.5 0 0 1 9.5 4a8.5 8.5 0 1 0 10.5 10.5z",
  filter: "M3 5h18l-7 8v6l-4 2v-8z",
  external: "M14 4h6v6M20 4l-9 9M19 14v6H5V6h6",
  stop: "M6 6h12v12H6z",
  tree: "M4 4h6v4H4zM4 16h6v4H4zM14 10h6v4h-6zM10 6h2v6h2M10 18h2v-6",
  clipboard: "M9 4h6v3H9zM6 6H4.5v15h15V6H18M8 12h8M8 16h5",
  table: "M3.5 5h17v14h-17zM3.5 10h17M9.5 10v9",
};

export function Icon({ name, size = 16, className = "" }: { name: string; size?: number; className?: string }) {
  return (
    <svg className={className} width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={1.7} strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={PATHS[name]} />
    </svg>
  );
}

export const LEVELS: [LevelName, string][] = [["PT", "默认"], ["LLT", "含非当前"], ["HLT", "上位"], ["HLGT", "上位"], ["SOC", "顶层"], ["SMQ", "广义/狭义"]];
export const fmt = (value: number) => value.toLocaleString("zh-CN");

/** The name to lead with, and the other one when the mode shows both. */
export function names(item: { en_name: string; zh_name: string }, mode: Mode): [string, string] {
  const zh = item.zh_name || item.en_name, en = item.en_name || item.zh_name;
  return mode === "en" ? [en, ""] : mode === "zh" ? [zh, ""] : [zh, en === zh ? "" : en];
}

export const Level = ({ level }: { level: string }) => <span className={`lvl lvl-${level}`}>{level}</span>;

export function Title({ item, mode, className = "row-title" }: { item: { en_name: string; zh_name: string }; mode: Mode; className?: string }) {
  const [main, other] = names(item, mode);
  return (
    <span className={className}>
      {main}
      {other && <small>{other}</small>}
    </span>
  );
}

export function Copy({ text, label = "复制" }: { text: string; label?: string }) {
  return (
    <button
      className="btn sm"
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(text);
          toast("已复制");
        } catch {
          toast("复制失败", true);
        }
      }}
    >
      <Icon name="copy" size={13} />
      {label}
    </button>
  );
}

export function useKey(handler: (event: KeyboardEvent) => void) {
  const latest = useRef(handler);
  latest.current = handler;
  useEffect(() => {
    const listener = (event: KeyboardEvent) => latest.current(event);
    window.addEventListener("keydown", listener);
    return () => window.removeEventListener("keydown", listener);
  }, []);
}

/** Run a loader whenever its inputs change. A stale answer never lands, and the answer of earlier inputs is never shown. */
export function useLoad<T>(load: () => Promise<T>, deps: unknown[], instant: () => T | undefined = () => undefined) {
  const fresh = useMemo(() => {
    const known = instant();
    return { data: known ?? null, error: "", loading: known === undefined };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  const [answer, setAnswer] = useState<{ for: typeof fresh; data: T | null; error: string; loading: boolean } | null>(null);
  useEffect(() => {
    let live = true;
    load().then(
      (data) => live && setAnswer({ for: fresh, data, error: "", loading: false }),
      (error: Error) => live && setAnswer({ for: fresh, data: null, error: error.message, loading: false }),
    );
    return () => {
      live = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, deps);
  return answer?.for === fresh ? answer : fresh;
}

export function Dialog({ title, close, children, foot, wide }: { title: string; close: () => void; children: ReactNode; foot?: ReactNode; wide?: boolean }) {
  const ref = useRef<HTMLDialogElement>(null);
  const done = useRef(close);
  done.current = close;
  const [legacy, setLegacy] = useState(false);
  useEffect(() => {
    const dialog = ref.current;
    if (!dialog) return;
    const dismiss = (event: Event) => {
      event.preventDefault();
      done.current();
    };
    dialog.addEventListener("cancel", dismiss);
    let restore: (() => void) | undefined;
    if (typeof dialog.showModal === "function") dialog.showModal();
    else {
      setLegacy(true); // Safari before 15.4 has no modal <dialog>: focus is trapped by hand instead
      restore = openModal(dialog, () => done.current()) || undefined;
    }
    return () => {
      dialog.removeEventListener("cancel", dismiss);
      restore?.();
      if (dialog.open) dialog.close();
    };
  }, []);
  return (
    <>
      {legacy && <div className="scrim" onClick={close} />}
      <dialog
        ref={ref}
        className={`dialog${wide ? " wide" : ""}`}
        onClose={close}
        onClick={(event) => !legacy && event.target === event.currentTarget && close()}
      >
        <header className="dialog-head">
          <h2>{title}</h2>
          <button className="icon-btn" onClick={close} aria-label="关闭">
            <Icon name="x" />
          </button>
        </header>
        <div className="dialog-body">{children}</div>
        {foot && <footer className="dialog-foot">{foot}</footer>}
      </dialog>
    </>
  );
}

export function Confirm() {
  const confirm = use((state) => state.confirm);
  const close = () => confirm?.done(false);
  if (!confirm) return null;
  return (
    <Dialog
      title={confirm.title}
      close={close}
      foot={
        <>
          <button className="btn" onClick={close}>
            取消
          </button>
          {confirm.actions.map((action) => (
            <button key={action.label} className={`btn ${action.kind === "primary" ? "primary" : action.kind === "danger" ? "danger" : ""}`} onClick={() => confirm.done(action.value ?? true)}>
              {action.label}
            </button>
          ))}
        </>
      }
    >
      <p>{confirm.body}</p>
      {confirm.warning && <div className="note">{confirm.warning}</div>}
    </Dialog>
  );
}

export function Drawer({ title, close, children, foot }: { title: string; close: () => void; children: ReactNode; foot?: ReactNode }) {
  const done = useRef(close);
  done.current = close;
  useEffect(() => {
    const listener = (event: KeyboardEvent) => event.key === "Escape" && done.current();
    window.addEventListener("keydown", listener);
    return () => window.removeEventListener("keydown", listener);
  }, []);
  return (
    <>
      <div className="scrim" onClick={close} />
      <aside className="drawer" role="dialog" aria-label={title}>
        <header className="drawer-head">
          <h2>{title}</h2>
          <button className="icon-btn" onClick={close} aria-label="关闭">
            <Icon name="x" />
          </button>
        </header>
        <div className="drawer-body">{children}</div>
        {foot && <footer className="drawer-foot">{foot}</footer>}
      </aside>
    </>
  );
}

export function Toast() {
  const current = use((state) => state.toast);
  useEffect(() => {
    if (!current) return;
    const timer = setTimeout(() => set({ toast: null }), 2600);
    return () => clearTimeout(timer);
  }, [current]);
  if (!current) return null;
  return (
    <div key={current.id} className={`toast${current.risk ? " risk" : ""}`} role="status" aria-live="polite">
      {current.text}
    </div>
  );
}

/** A drag handle between two panes. The keyboard moves it too: arrows by 24 px (48 with Shift), Home back to the default. */
export function Resizer({ value, change, min, max, home, grow, label }: { value: number; change: (next: number) => void; min: number; max: () => number; home: number; grow: 1 | -1; label: string }) {
  const drag = useRef<{ x: number; width: number } | null>(null);
  const clamp = (next: number) => change(Math.min(max(), Math.max(min, next)));
  return (
    <div
      className="resizer"
      role="separator"
      aria-orientation="vertical"
      aria-label={label}
      aria-valuenow={value}
      tabIndex={0}
      onPointerDown={(event) => {
        drag.current = { x: event.clientX, width: value };
        event.currentTarget.setPointerCapture(event.pointerId);
        document.body.classList.add("resizing");
      }}
      onPointerMove={(event) => drag.current && clamp(drag.current.width + (event.clientX - drag.current.x) * grow)}
      onPointerUp={() => {
        drag.current = null;
        document.body.classList.remove("resizing");
      }}
      onKeyDown={(event) => {
        const step = (event.key === "ArrowRight" ? 24 : event.key === "ArrowLeft" ? -24 : 0) * (event.shiftKey ? 2 : 1) * grow;
        if (step) clamp(value + step);
        else if (event.key === "Home") clamp(home);
        else return;
        event.preventDefault();
      }}
    />
  );
}

export function Pager({ page, pages, go, text }: { page: number; pages: number; go: (page: number) => void; text?: string }) {
  if (pages <= 1) return null;
  return (
    <nav className="pager" aria-label="分页">
      <button className="btn sm ghost" disabled={page <= 1} onClick={() => go(1)}>
        首页
      </button>
      <button className="btn sm ghost" disabled={page <= 1} onClick={() => go(page - 1)}>
        上一页
      </button>
      <span className="num">
        第 {page} / {pages} 页{text ? ` · ${text}` : ""}
      </span>
      <button className="btn sm ghost" disabled={page >= pages} onClick={() => go(page + 1)}>
        下一页
      </button>
      <button className="btn sm ghost" disabled={page >= pages} onClick={() => go(pages)}>
        末页
      </button>
    </nav>
  );
}

/** The three search switches, shared by the search filters and the settings page. */
export function OptionsRow() {
  const options = use((state) => state.options);
  const flip = (name: keyof import("./types").Options) => {
    set((current) => ({ options: { ...current.options, [name]: !current.options[name] } }));
    savePrefs();
  };
  return (
    <>
      <label className="check">
        <input type="checkbox" checked={options.synonyms} onChange={() => flip("synonyms")} />
        使用同义词表
      </label>
      <label className="check">
        <input type="checkbox" checked={options.diacritics} onChange={() => flip("diacritics")} />
        忽略变音符号
      </label>
      <label className="check">
        <input type="checkbox" checked={options.nonCurrent} onChange={() => flip("nonCurrent")} />
        显示非当前LLT/非活动SMQ条目
      </label>
    </>
  );
}

/** The same three switches as one unbreakable group. */
export function OptionsGroup() {
  return (
    <div className="inline options">
      <OptionsRow />
    </div>
  );
}

/** Whether side panes get a column of their own (above 1100 px) or open as drawers. */
export function useWide() {
  const [wide, setWide] = useState(() => window.innerWidth > 1100);
  useEffect(() => {
    const measure = () => setWide(window.innerWidth > 1100);
    window.addEventListener("resize", measure);
    return () => window.removeEventListener("resize", measure);
  }, []);
  return wide;
}

export const display = (item: { en_name: string; zh_name: string }, mode: Mode) => names(item, mode)[0];

/** Cached API data as a hook: asked again when the inputs change, shown at once when it was fetched before. */
export function useApi<T, R = T>(method: "GET" | "POST", path: string, query: Query, deps: unknown[], pick?: (data: T) => R) {
  const choose = pick || ((data: T) => data as unknown as R);
  const { data, error, loading } = useLoad(() => api<T>(method, path, query).then(choose), deps, () => {
    const known = settled<T>(method, path, query);
    return known === undefined ? undefined : choose(known);
  });
  return { data, error, loading };
}

function BinButton({ hit }: { hit: import("./types").Hit }) {
  const saved = use((state) => state.bin.some((item) => item.code === hit.code && item.level === hit.level));
  return (
    <button
      className={`icon-btn${saved ? " active" : ""}`}
      title={saved ? "已在 Research Bin，点击移除" : "加入 Research Bin"}
      aria-label={saved ? "从 Research Bin 移除" : "加入 Research Bin"}
      onClick={(event) => {
        event.stopPropagation();
        toggleBin(hit);
      }}
    >
      <Icon name="bookmark" size={15} />
    </button>
  );
}

/** One search result or saved term: level, names, code, why it matched, and the bin. */
export const ResultRow = memo(function ResultRow({ hit, active, pick, remove }: { hit: import("./types").Hit; active?: boolean; pick: (hit: import("./types").Hit) => void; remove?: boolean }) {
  const mode = use((state) => state.mode);
  return (
    <div className={`row${active ? " active" : ""}`} role="button" tabIndex={0} onClick={() => pick(hit)} onKeyDown={(event) => event.key === "Enter" && pick(hit)}>
      <Level level={hit.level} />
      <div className="row-main">
        <Title item={hit} mode={mode} />
        <div className="row-sub">
          <span className="code">{hit.code}</span>
          {hit.level === "LLT" && hit.is_current === "N" && <span className="tag warn">非当前LLT</span>}
          {hit.reason && <span>{hit.reason}</span>}
        </div>
      </div>
      <div className="row-side">
        {hit.category === "fuzzy" && <span className="score">相似度 {hit.score}</span>}
        {hit.category === "smq" && hit.matched_field === "SMQ描述" && <span className="tag">描述命中</span>}
        {remove ? (
          <button
            className="btn sm danger"
            onClick={(event) => {
              event.stopPropagation();
              toggleBin(hit);
            }}
          >
            移除
          </button>
        ) : (
          <BinButton hit={hit} />
        )}
      </div>
    </div>
  );
});
