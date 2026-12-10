// Behaviour tests of the workbench's own logic: the API cache, CSV files and the shared store.
// They run under Node without a browser; the two modules are transpiled on the fly.
//   node frontend/tests/run.mjs      (needs `npm install` in frontend first)
import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import ts from "typescript";

const here = path.dirname(fileURLToPath(import.meta.url));
const modules = path.join(here, "../node_modules");
let work;
try {
  work = await mkdtemp(path.join(modules, ".meddra-test-")); // inside node_modules, so "react" resolves from here
} catch {
  console.error("找不到 frontend/node_modules：请先在 frontend 下运行 npm install。");
  process.exit(1);
}

const checks = [];
const test = (name, body) => checks.push([name, body]);
const storage = () => {
  const data = new Map();
  return {
    getItem: (key) => (data.has(key) ? data.get(key) : null),
    setItem: (key, value) => void data.set(key, String(value)),
    removeItem: (key) => void data.delete(key),
    dump: () => Object.fromEntries(data),
  };
};
const reply = (status, body, headers = {}) => ({ ok: status < 400, status, json: async () => body, blob: async () => new Blob([JSON.stringify(body)]), headers: { get: (name) => headers[name.toLowerCase()] || null } });

try {
  for (const name of ["api", "state"]) {
    const { outputText } = ts.transpileModule(await readFile(path.join(here, "../src", `${name}.ts`), "utf8"), {
      compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022, verbatimModuleSyntax: false },
    });
    await writeFile(path.join(work, `${name}.mjs`), outputText.replace(/from "\.\/api"/, 'from "./api.mjs"'));
  }
  globalThis.localStorage = storage();
  const load = (file, tag = "") => import(pathToFileURL(path.join(work, file)).href + tag);
  const { ApiError, api, forget, settled, once, fileOf, save, csvFile, jsonFile, parseCsv } = await load("api.mjs");

  // ---- API errors -------------------------------------------------------------------------------
  test("an API error names the server's own reason and keeps its status and index", async () => {
    const index = { state: "running", percent: 40 };
    const failing = new ApiError(425, { detail: { error: "index_not_ready", message: "索引仍在准备", index } }); // the service's shape
    assert.equal(failing.status, 425);
    assert.equal(failing.message, "索引仍在准备");
    assert.equal(failing.index, index);
    assert.deepEqual(failing.detail, { error: "index_not_ready", message: "索引仍在准备", index });
    const sentence = new ApiError(400, { detail: "这个文件夹里没有 MedDRA 词典文件" });
    assert.equal(sentence.message, "这个文件夹里没有 MedDRA 词典文件"); // the user is told why, not only that it failed
    assert.equal(sentence.detail, "这个文件夹里没有 MedDRA 词典文件");
    assert.equal(sentence.index, null);
    assert.equal(new ApiError(500, { error: "internal_error" }).message, "internal_error");
    assert.equal(new ApiError(403, "不允许的来源").message, "不允许的来源");
    assert.equal(new ApiError(502, null).message, "请求失败（HTTP 502）");
  });

  // ---- session cache ----------------------------------------------------------------------------
  let calls = [];
  const answers = new Map();
  globalThis.fetch = async (url, init = {}) => {
    calls.push(`${init.method} ${url}`);
    const key = `${init.method} ${url}`;
    if (answers.has(key)) return answers.get(key);
    return reply(200, { url, n: calls.length });
  };
  test("an identical request is sent once and answered from memory afterwards", async () => {
    forget();
    calls = [];
    const first = await api("GET", "/api/tree/soc", { version: "29.1" });
    const second = await api("GET", "/api/tree/soc", { version: "29.1" });
    assert.equal(first, second);
    assert.equal(calls.length, 1);
    assert.equal(settled("GET", "/api/tree/soc", { version: "29.1" }), first);
    assert.equal(settled("GET", "/api/tree/soc", { version: "28.0" }), undefined);
    forget(); // the index changed: every kept answer is out of date
    assert.equal(settled("GET", "/api/tree/soc", { version: "29.1" }), undefined);
    await api("GET", "/api/tree/soc", { version: "29.1" });
    assert.equal(calls.length, 2);
  });
  test("two requests still in flight share one answer", async () => {
    forget();
    calls = [];
    const [a, b] = await Promise.all([api("GET", "/api/releases"), api("GET", "/api/releases")]);
    assert.equal(a, b);
    assert.equal(calls.length, 1);
  });
  test("empty and undefined query values do not make a second request", async () => {
    forget();
    calls = [];
    await api("GET", "/api/synonyms", { lang: "zh", limit: 120, q: undefined, empty: "" });
    await api("GET", "/api/synonyms", { q: undefined, lang: "zh", empty: undefined, limit: 120 });
    assert.equal(calls.length, 1);
    assert.equal(calls[0], "GET /api/synonyms?lang=zh&limit=120");
  });
  test("a query is encoded, and a different body or method is a different request", async () => {
    forget();
    calls = [];
    await api("POST", "/api/search", {}, { query: "头痛", levels: ["PT"] });
    await api("POST", "/api/search", {}, { query: "头痛", levels: ["PT"] });
    await api("POST", "/api/search", {}, { query: "头痛", levels: ["PT", "LLT"] });
    assert.deepEqual(calls, ["POST /api/search", "POST /api/search"]);
  });
  test("a failed request is not kept, and an answer that may change is always asked again", async () => {
    forget();
    calls = [];
    answers.set("GET /api/once", reply(500, { detail: "失败" }));
    await assert.rejects(api("GET", "/api/once"), (error) => error instanceof ApiError && error.status === 500 && error.message === "失败");
    answers.delete("GET /api/once");
    await api("GET", "/api/once");
    assert.equal(calls.length, 2);
    calls = [];
    await once("GET", "/api/bootstrap");
    await once("GET", "/api/bootstrap");
    assert.equal(calls.length, 2);
    assert.equal(settled("GET", "/api/bootstrap"), undefined);
  });
  test("the kept answers stay within their limit, the oldest leaves first", async () => {
    forget();
    calls = [];
    for (let n = 0; n < 801; n += 1) await api("GET", `/api/many/${n}`);
    assert.equal(calls.length, 801);
    assert.equal(settled("GET", "/api/many/0"), undefined); // evicted by the 801st answer
    await api("GET", "/api/many/0");
    await api("GET", "/api/many/800"); // still kept
    assert.equal(calls.length, 802);
  });

  // ---- files ------------------------------------------------------------------------------------
  test("a download takes its name from the server, preferring the UTF-8 form", async () => {
    globalThis.fetch = async () => reply(200, {}, { "content-disposition": 'attachment; filename="meddra_coded.csv"; filename*=UTF-8\'\'%E6%AD%A3%E5%BC%8F.csv' });
    const file = await fileOf("/api/coding/export", {});
    assert.equal(file.name, "正式.csv");
    assert.ok(file.blob instanceof Blob);
    globalThis.fetch = async () => reply(200, {}, { "content-disposition": 'attachment; filename="meddra_research_bin.csv"' });
    assert.equal((await fileOf("/api/export/csv", {})).name, "meddra_research_bin.csv");
    globalThis.fetch = async () => reply(200, {});
    assert.equal((await fileOf("/api/export/csv", {})).name, "导出.csv");
    globalThis.fetch = async () => reply(409, { detail: { error: "empty_export" } });
    await assert.rejects(fileOf("/api/coding/export", {}), (error) => error.status === 409 && error.message === "empty_export");
  });
  test("a CSV for Excel starts with a byte-order mark, keeps the column order and cannot run a formula", async () => {
    let handed;
    handed = {};
    URL.createObjectURL = (blob) => ((handed.blob = blob), "blob:kept");
    URL.revokeObjectURL = () => void (handed.revoked = true);
    const link = { click() { (handed.links ||= []).push(this); }, remove() {} };
    globalThis.document = { createElement: () => ({ ...link }), body: { append() {} } };
    const text = async (blob) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(await blob.arrayBuffer()); // blob.text() would hide the mark
    const url = csvFile("搜索结果", [
      { level: "PT", code: "10019211", zh_name: "头痛", note: '=HYPERLINK("x")' },
      { level: "LLT", code: "10008011", zh_name: "头痛, 慢性", note: "+1", extra: "后出现的列" },
      { level: "PT", code: "10008012", zh_name: '带"引号"的名称', note: "-12.5" },
    ]);
    assert.equal(url, "blob:kept");
    assert.equal(handed.links[0].download, "搜索结果.csv");
    assert.equal(handed.links[0].href, "blob:kept");
    assert.equal(
      await text(handed.blob),
      "\ufefflevel,code,zh_name,note,extra\nPT,10019211,头痛,\"'=HYPERLINK(\"\"x\"\")\",\nLLT,10008011,\"头痛, 慢性\",'+1,后出现的列\nPT,10008012,\"带\"\"引号\"\"的名称\",-12.5,",
    );
    jsonFile("收藏", [{ a: 1 }]);
    assert.equal(handed.links[1].download, "收藏.json");
    assert.equal(await text(handed.blob), '[\n  {\n    "a": 1\n  }\n]');
    csvFile("空", []);
    assert.equal(await text(handed.blob), "\ufeff"); // no rows: the mark alone, so Excel still reads the file as text
  });
  test("CSV is read back the way it was written, whatever its line endings", async () => {
    assert.deepEqual(parseCsv('a,b\r\n1,"x,y"\r\n""""\r\n2,"line\nbreak"\r\n'), [["a", "b"], ["1", "x,y"], ['"'], ["2", "line\nbreak"]]);
    assert.deepEqual(parseCsv("\ufeffa,b\n\"x,y\",\"he said \"\"hi\"\"\"\n"), [["a", "b"], ["x,y", 'he said "hi"']]); // a file written by csvFile reads back, mark included
    assert.deepEqual(parseCsv("a,b\n1,2\n\n3,4"), [["a", "b"], ["1", "2"], ["3", "4"]]);
    assert.deepEqual(parseCsv("a,b\n1,2"), [["a", "b"], ["1", "2"]]); // no final newline
    assert.deepEqual(parseCsv(""), []);
    assert.deepEqual(parseCsv("只,有\n表头\n"), [["只", "有"], ["表头"]]);
  });

  // ---- shared store -----------------------------------------------------------------------------
  const prefs = { version: "29.1", mode: "en", theme: "dark", options: { synonyms: false, diacritics: true, nonCurrent: true } };
  const saved = storage();
  saved.setItem("meddra.prefs", JSON.stringify(prefs));
  saved.setItem("meddra.panes", JSON.stringify({ left: 520, right: 280 })); // widths an older release allowed
  saved.setItem("meddra.bin", JSON.stringify([{ level: "PT", code: "10019211" }, { level: "PT" }, null]));
  saved.setItem("meddra.history", "not json");
  globalThis.localStorage = saved;
  const state = await load("state.mjs");
  test("saved preferences come back, with impossible pane widths and broken entries dropped", async () => {
    const current = state.get();
    assert.equal(current.version, "29.1");
    assert.equal(current.mode, "en");
    assert.equal(current.theme, "dark");
    assert.deepEqual(current.options, prefs.options);
    assert.deepEqual(current.panes, { left: 280, right: 400 }); // 520 and 280 are outside today's limits
    assert.deepEqual(current.bin.map((item) => item.code), ["10019211"]);
    assert.deepEqual(current.history, []);
  });
  test("a question is over as soon as any button answers it, and answers with that button", async () => {
    assert.equal(state.get().confirm, null);
    const question = state.ask({ title: "清空？", body: "确定吗", actions: [{ label: "确认", kind: "danger", value: true }] });
    assert.equal(state.get().confirm.title, "清空？");
    let settled = false;
    question.then(() => (settled = true));
    await Promise.resolve();
    assert.equal(settled, false); // nothing answered yet
    state.get().confirm.done(true);
    assert.equal(await question, true);
    assert.equal(state.get().confirm, null); // the dialog closes
    const cancelled = state.ask({ title: "退出？", body: "", actions: [{ label: "退出" }] });
    state.get().confirm.done(false); // the close button
    assert.equal(await cancelled, false);
    assert.equal(state.get().confirm, null);
  });
  test("the bin toggles by level and code and survives a reload", async () => {
    const { asHit, inBin, toggleBin, keyOf } = state;
    const term = { level: "LLT", code: "10019211", zh_name: "头痛", en_name: "Headache" };
    assert.equal(keyOf(term), "LLT:10019211");
    assert.equal(inBin(term), false); // the saved PT has the same code but is another row
    toggleBin(asHit(term, "detail"));
    assert.equal(inBin(term), true);
    assert.equal(state.get().toast.text, "已加入 Research Bin");
    const again = await load("state.mjs", "?again");
    assert.equal(again.inBin(term), true);
    assert.equal(again.get().bin.at(-1).category_label, "详情");
    again.toggleBin(term);
    assert.equal(again.inBin(term), false);
    assert.equal(JSON.parse(saved.getItem("meddra.bin")).length, 1);
  });
  test("history keeps the newest hundred entries and the preferences are written whole", async () => {
    for (let n = 0; n < 130; n += 1) state.log("术语搜索", `查询 ${n}`);
    const history = state.get().history;
    assert.equal(history.length, 100);
    assert.equal(history[0].text, "查询 129"); // newest first
    assert.equal(history[0].version, "29.1");
    assert.equal(JSON.parse(saved.getItem("meddra.history")).length, 100);
    state.set({ mode: "zh", theme: "light" });
    state.savePrefs();
    assert.deepEqual(JSON.parse(saved.getItem("meddra.prefs")), { ...prefs, mode: "zh", theme: "light" });
  });
  test("a term opened from the settings page lands in the search view", async () => {
    state.set({ tab: "settings" });
    state.openDetail("SMQ", "20000001");
    assert.deepEqual([state.get().tab, state.get().selected], ["search", { level: "SMQ", code: "20000001" }]);
    state.set({ tab: "browse" });
    state.openDetail("PT", "10019211");
    assert.equal(state.get().tab, "browse"); // everywhere else the view stays
    state.toast("已复制");
    assert.deepEqual([state.get().toast.text, state.get().toast.risk], ["已复制", false]);
    state.toast("复制失败", true);
    assert.equal(state.get().toast.risk, true);
  });

  let failed = 0;
  for (const [name, body] of checks) {
    try {
      await body();
      console.log(`ok    ${name}`);
    } catch (error) {
      failed += 1;
      console.log(`FAIL  ${name}\n      ${String(error.message).split("\n").join("\n      ")}`);
    }
  }
  console.log(`\n${checks.length - failed}/${checks.length} 项通过`);
  process.exitCode = failed ? 1 : 0;
} finally {
  await rm(work, { recursive: true, force: true });
}
