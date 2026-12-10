import type { IndexState } from "./types";

export type Query = Record<string, string | number | boolean | undefined>;

export class ApiError extends Error {
  status: number;
  detail: unknown;
  index: IndexState | null;

  constructor(status: number, body: unknown) {
    // The service answers {"detail": ...}: a sentence, or an object that may carry error, message and index.
    const detail = body && typeof body === "object" && "detail" in body ? (body as { detail: unknown }).detail : body;
    const data = detail && typeof detail === "object" ? (detail as Record<string, unknown>) : {};
    super(typeof detail === "string" && detail ? detail : String(data.message || data.error || `请求失败（HTTP ${status}）`));
    this.status = status;
    this.detail = detail;
    this.index = (data.index as IndexState) || null;
  }
}

// Answers that cannot change while the index does not are kept for the session, most recent last.
const memory = new Map<string, Promise<unknown>>();
const ready = new Map<string, unknown>();
const MEMORY_LIMIT = 800;

export const forget = () => {
  memory.clear();
  ready.clear();
};

function remember<T>(key: string, load: () => Promise<T>): Promise<T> {
  const known = memory.get(key);
  if (known) {
    memory.delete(key);
    memory.set(key, known);
    return known as Promise<T>;
  }
  if (memory.size >= MEMORY_LIMIT) memory.delete(memory.keys().next().value as string);
  const pending = load().then(
    (data) => {
      if (ready.size >= MEMORY_LIMIT) ready.delete(ready.keys().next().value as string);
      ready.set(key, data);
      return data;
    },
    (error: unknown) => {
      memory.delete(key);
      throw error;
    },
  );
  memory.set(key, pending);
  return pending;
}

/** The answer of an identical request that has already arrived, without waiting for a promise. */
export function settled<T>(method: "GET" | "POST", path: string, query: Query = {}, body?: unknown): T | undefined {
  return ready.get(method + path + search(query) + (body === undefined ? "" : JSON.stringify(body))) as T | undefined;
}

const search = (query: Query) => {
  const parts = Object.entries(query).filter(([, value]) => value !== undefined && value !== "").map(([key, value]) => `${key}=${encodeURIComponent(String(value))}`);
  return parts.length ? `?${parts.join("&")}` : "";
};

async function send<T>(method: "GET" | "POST", path: string, query: Query = {}, body?: unknown, signal?: AbortSignal): Promise<T> {
  const response = await fetch(path + search(query), {
    method,
    signal,
    cache: "no-store",
    headers: body === undefined ? undefined : { "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!response.ok) throw new ApiError(response.status, await response.json().catch(() => null));
  return response.json() as Promise<T>;
}

/** A JSON request. Identical requests share one answer for as long as the index is unchanged. */
export function api<T>(method: "GET" | "POST", path: string, query: Query = {}, body?: unknown, signal?: AbortSignal): Promise<T> {
  return remember(method + path + search(query) + (body === undefined ? "" : JSON.stringify(body)), () => send<T>(method, path, query, body, signal));
}

/** A JSON request whose answer may change every time (reindex, settings, a new listing). */
export const once = send;

export async function fileOf(path: string, body: unknown, signal?: AbortSignal): Promise<{ blob: Blob; name: string }> {
  const response = await fetch(path, { method: "POST", cache: "no-store", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body), signal });
  if (!response.ok) throw new ApiError(response.status, await response.json().catch(() => null));
  const disposition = response.headers.get("Content-Disposition") || "";
  const star = /filename\*=UTF-8''([^;]+)/i.exec(disposition);
  return {
    blob: await response.blob(),
    name: star ? decodeURIComponent(star[1]) : /filename="?([^";]+)"?/i.exec(disposition)?.[1] || "导出.csv",
  };
}

/** Hand a file to the browser or, in the Mac app, to the native save panel. The URL is what native events report. */
export function save(blob: Blob, name: string, keep = 10000): string {
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  link.rel = "noopener";
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), keep);
  return url;
}

const cell = (value: unknown) => {
  let text = value === null || value === undefined ? "" : String(value);
  if (/^[=+\-@\t\r]/.test(text) && !/^-?\d+(\.\d+)?$/.test(text)) text = `'${text}`; // never a spreadsheet formula
  return /[",\n\r]/.test(text) ? `"${text.replace(/"/g, '""')}"` : text;
};

/** CSV with a byte-order mark so Excel keeps Chinese readable; the columns are every key in order of first appearance. */
export function csvFile(name: string, rows: Record<string, unknown>[]): string {
  const keys = [...new Set(rows.flatMap(Object.keys))];
  const text = rows.length ? [keys, ...rows.map((row) => keys.map((key) => cell(row[key])))].map((line) => line.join(",")).join("\n") : "";
  return save(new Blob(["\ufeff" + text], { type: "text/csv;charset=utf-8" }), `${name}.csv`);
}

export const jsonFile = (name: string, data: unknown) => save(new Blob([JSON.stringify(data, null, 2)], { type: "application/json;charset=utf-8" }), `${name}.json`);

export function parseCsv(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [], field = "", quoted = false;
  const bom = text.startsWith("\ufeff") ? 1 : 0; // Excel and csvFile both mark a UTF-8 file this way
  for (let at = bom; at < text.length; at += 1) {
    const char = text[at];
    if (quoted) {
      if (char === '"' && text[at + 1] === '"') {
        field += '"';
        at += 1;
      } else if (char === '"') quoted = false;
      else field += char;
    } else if (char === '"') quoted = true;
    else if (char === ",") {
      row.push(field);
      field = "";
    } else if (char === "\n" || char === "\r") {
      if (char === "\r" && text[at + 1] === "\n") at += 1;
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else field += char;
  }
  if (field || row.length) {
    row.push(field);
    rows.push(row);
  }
  return rows.filter((line) => line.some((value) => value.trim()));
}
