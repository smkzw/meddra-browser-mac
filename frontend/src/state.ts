import { useSyncExternalStore } from "react";
import { once } from "./api";
import type { Confirm, HistoryEntry, Hit, Level, Mode, Options, Tab, Term, Theme } from "./types";

export interface State {
  boot: "loading" | "ok" | "offline";
  runtime: import("./types").RuntimeInfo | null;
  stopped: boolean; // the portable service was shut down from the workbench
  notice: string;
  index: import("./types").IndexState | null;
  dictionary: import("./types").Dictionary | null;
  releases: import("./types").Release[];
  roots: import("./types").SourceRoot[];
  version: string;
  mode: Mode;
  options: Options;
  tab: Tab;
  theme: Theme;
  selected: { level: Level; code: string } | null;
  drawer: "" | "bin" | "history";
  bin: Hit[];
  history: HistoryEntry[];
  run: { query: string; at: number } | null; // asks the search view to run a query from elsewhere
  clearAt: number; // asks the search view to reset
  toast: { id: number; text: string; risk?: boolean } | null;
  confirm: (Confirm & { done: (value: boolean | string) => void }) | null;
  coding: { dirty: boolean; pending: number; total: number };
  panes: { left: number; right: number };
}

export function createStore<T extends object>(initial: T) {
  let state = initial;
  const listeners = new Set<() => void>();
  return {
    get: () => state,
    set(patch: Partial<T> | ((current: T) => Partial<T>)) {
      state = { ...state, ...(typeof patch === "function" ? patch(state) : patch) };
      listeners.forEach((listener) => listener());
    },
    subscribe(listener: () => void) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}

export const read = <T,>(key: string, fallback: T, valid: (value: unknown) => boolean = () => true): T => {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(key) || "null");
    return value !== null && valid(value) ? (value as T) : fallback;
  } catch {
    return fallback;
  }
};

export const keep = (key: string, value: unknown) => {
  try {
    localStorage.setItem(key, JSON.stringify(value));
  } catch {
    /* a full or blocked storage only costs persistence, never the session */
  }
};

const prefs = read("meddra.prefs", {} as Record<string, unknown>);
const savedOptions = prefs.options && typeof prefs.options === "object" ? (prefs.options as Record<string, unknown>) : {};
const option = (name: keyof Options) => savedOptions[name] !== false; // only an explicit "false" is ever stored
const list = (value: unknown) => Array.isArray(value);
const savedPanes = read("meddra.panes", {} as Record<string, unknown>);
export const DEFAULT_LEVELS: Level[] = ["PT"];

export const store = createStore<State>({
  boot: "loading",
  runtime: null,
  stopped: false,
  notice: "",
  index: null,
  dictionary: null,
  releases: [],
  roots: [],
  version: typeof prefs.version === "string" ? prefs.version : "",
  mode: prefs.mode === "zh" || prefs.mode === "en" ? prefs.mode : "both",
  options: { synonyms: option("synonyms"), diacritics: option("diacritics"), nonCurrent: option("nonCurrent") },
  tab: "search",
  theme: prefs.theme === "light" || prefs.theme === "dark" ? prefs.theme : "system",
  selected: null,
  drawer: "",
  bin: read("meddra.bin", [] as Hit[], list).filter((item) => item && item.code && item.level),
  history: read("meddra.history", [] as HistoryEntry[], list),
  run: null,
  clearAt: 0,
  toast: null,
  confirm: null,
  coding: { dirty: false, pending: 0, total: 0 },
  panes: {
    left: clampPane(savedPanes.left, 200, 420, 280),
    right: clampPane(savedPanes.right, 320, 640, 400), // an older release stored narrower panes
  },
});

function clampPane(value: unknown, low: number, high: number, fallback: number): number {
  return typeof value === "number" && value >= low && value <= high ? value : fallback;
}

export const set = store.set;
export const get = store.get;

/** A slice of the shared state; pick stable values, as a fresh object here would render forever. */
export function use<T>(pick: (state: State) => T): T {
  return useSyncExternalStore(store.subscribe, () => pick(store.get()), () => pick(store.get()));
}

let toastId = 0;
export function toast(text: string, risk = false) {
  set({ toast: { id: (toastId += 1), text, risk } });
}

/** A question with buttons. Resolves with the value of the button pressed (false for the close button). */
export function ask(confirm: Confirm): Promise<unknown> {
  return new Promise((done) =>
    set({
      confirm: {
        ...confirm,
        done: (value: unknown) => {
          set({ confirm: null }); // the question is over whichever button answered it
          done(value);
        },
      },
    }),
  );
}

export function savePrefs() {
  const { mode, options, theme, version } = get();
  keep("meddra.prefs", { mode, options, theme, version });
}

export function log(action: string, text: string, extra: Partial<HistoryEntry> = {}) {
  const history = [{ action, text, at: new Date().toLocaleString("zh-CN"), version: get().version, ...extra }, ...get().history].slice(0, 100);
  set({ history });
  keep("meddra.history", history);
}

export const keyOf = (item: { level: string; code: string }) => `${item.level}:${item.code}`;
export const inBin = (item: { level: string; code: string }) => get().bin.some((saved) => keyOf(saved) === keyOf(item));

export function toggleBin(item: Hit) {
  const bin = get().bin;
  if (inBin(item)) {
    set({ bin: bin.filter((saved) => keyOf(saved) !== keyOf(item)) });
    keep("meddra.bin", get().bin);
    toast("已从 Research Bin 移除");
  } else {
    set({ bin: [...bin, { ...item, version: item.version || get().version || undefined }] });
    keep("meddra.bin", get().bin);
    toast("已加入 Research Bin");
  }
}

export function openDetail(level: Level, code: string) {
  set({ selected: { level, code }, tab: get().tab === "settings" ? "search" : get().tab });
}

/** The folder dialog of the platform (the Mac app has its own), then the folder is remembered and its index starts. */
export async function pickDictionary(): Promise<"added" | "cancelled" | "failed"> {
  try {
    if (window.webkit?.messageHandlers?.chooseDictionary) {
      const picked = String((await window.webkit.messageHandlers.chooseDictionary.postMessage(null)) ?? "");
      if (!picked) {
        toast("已取消选择词典来源");
        return "cancelled";
      }
      await once("POST", "/api/source-roots", {}, { path: picked });
    } else if ((await once<{ status: string }>("POST", "/api/source-roots/pick")).status === "cancelled") {
      toast("已取消选择词典来源");
      return "cancelled";
    }
    toast("已绑定词典文件夹，正在建立本地索引");
    return "added";
  } catch (error) {
    toast((error as Error).message, true);
    return "failed";
  }
}

const ORIGINS: Record<string, string[]> = {
  detail: ["detail", "详情", "详情页", "从详情页加入"],
  browse: ["browse", "层级浏览", "层级浏览", "来自层级浏览"],
  smq: ["smq", "SMQ", "SMQ详情", "从 SMQ 详情加入"],
};

/** A term or SMQ as the row that the Research Bin and the CSV exports keep. */
export const asHit = (term: Term, origin: keyof typeof ORIGINS): Hit => {
  const [category, category_label, matched_field, reason] = ORIGINS[origin];
  return { ...term, category, category_label, matched_field, reason, score: 100, version: get().version || undefined };
};
