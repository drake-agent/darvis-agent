import test from "node:test";
import assert from "node:assert/strict";
import {ambientOnPage, buildAmbient, onMyApps, cleanPatterns, DEFAULT_MY_APPS, ELEMENT_LIMIT} from "./ambient.js";

function element(attributes, parent = null, tagName = "LI") {
  const node = {tagName, parentElement: parent, getAttribute: name => attributes[name] ?? null};
  node.closest = selector => {
    const attribute = selector.match(/\[([a-z-]+)\]/)[1];
    for (let current = node; current; current = current.parentElement) if (current.getAttribute(attribute) !== null) return current;
    return null;
  };
  return node;
}

function page({meta = "0.2.4", elements = [], selection = "", active = null, sensitive = false, url = "about:blank"} = {}) {
  globalThis.document = {
    activeElement: active,
    querySelector: selector => {
      if (selector.startsWith("meta")) return meta === null ? null : {getAttribute: () => meta};
      if (selector.startsWith("[data-ambient-sensitive]")) return sensitive ? {} : null;
      return null;
    },
    querySelectorAll: () => elements,
  };
  globalThis.window = {getSelection: () => ({toString: () => selection})};
  globalThis.location = {href: url};
}

const tab = (url, extra = {}) => ({id: 7, url, title: "Tasks", incognito: false, ...extra});
const win = {id: 1, type: "normal", focused: true, incognito: false};

function find(nodes, id) {
  for (const node of nodes) {
    if (node.id === id) return node;
    const below = find(node.children ?? [], id);
    if (below) return below;
  }
  return null;
}

test("an opted-in localhost page reports its selected row, nested by DOM, and is not sensitive", () => {
  const list = element({"data-ambient-id": "tasks", "data-ambient-role": "List", "data-ambient-title": "할 일"}, null, "UL");
  const row = element({"data-ambient-id": "row-2", "data-ambient-role": "Row", "data-ambient-selected": "true", "data-ambient-title": "보고서 쓰기"}, list);
  page({elements: [list, row], url: "http://localhost:5173/tasks"});
  const answer = buildAmbient({tab: tab("http://localhost:5173/tasks"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(answer.sensitive, false);
  const [document] = answer.nodes;
  assert.deepEqual([document.id, document.role, document.url, document.focused], ["t-7", "Document", "http://localhost:5173/tasks", true]);
  const found = find(answer.nodes, "row-2");
  assert.deepEqual(found, {id: "row-2", role: "Row", title: "보고서 쓰기", selected: true});
  assert.equal(find(answer.nodes, "tasks").children[0], found);
  assert.deepEqual(answer.display, {title: "Tasks", detail: "localhost:5173"});
});

test("a selection on example.com is sent as sensitive Text with its tab id", () => {
  page({meta: null, selection: "  Example Domain  ", url: "https://example.com/"});
  const answer = buildAmbient({tab: tab("https://example.com/"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS, selectionNumber: 3});
  assert.equal(answer.sensitive, true);
  assert.deepEqual(answer.nodes[0].children, [{id: "sel-7-3", role: "Text", text: "Example Domain", selected: true, focused: true}]);
});

test("pages that are not opted in, not on my apps, or marked sensitive stay sensitive", () => {
  const row = element({"data-ambient-id": "row-1", "data-ambient-selected": "true"});
  page({meta: null, elements: [row], url: "http://localhost:3000/"});
  let answer = buildAmbient({tab: tab("http://localhost:3000/"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(answer.sensitive, true);
  assert.equal(find(answer.nodes, "row-1"), null, "no meta tag: the page tree is not read");
  page({elements: [row], url: "https://team-workspace.ai.example.com.evil.example/"});
  answer = buildAmbient({tab: tab("https://team-workspace.ai.example.com.evil.example/"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(answer.sensitive, true);
  page({elements: [row], sensitive: true, url: "https://team-workspace.ai.example.com/inbox"});
  answer = buildAmbient({tab: tab("https://team-workspace.ai.example.com/inbox"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(answer.sensitive, true);
  page({meta: "0.1", elements: [row], url: "http://localhost:3000/"});
  answer = buildAmbient({tab: tab("http://localhost:3000/"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(answer.sensitive, true, "another meta version is not an opt-in");
});

test("a page that changed under the read is dropped, so it never borrows the earlier URL's sensitivity", () => {
  page({selection: "private staging selection", elements: [element({"data-ambient-id": "row-9", "data-ambient-selected": "true"})],
    url: "https://staging.example/"});
  const answer = buildAmbient({tab: tab("http://localhost:5173/"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(answer.sensitive, true);
  assert.equal(JSON.stringify(answer).includes("private staging selection"), false);
  assert.equal(find(answer.nodes, "row-9"), null);
});

test("a selection inside a form field is never read", () => {
  page({meta: null, selection: "hunter2", active: {tagName: "INPUT"}, url: "https://example.com/login"});
  const answer = buildAmbient({tab: tab("https://example.com/login"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(JSON.stringify(answer).includes("hunter2"), false);
});

test("incognito or no normal window gives Application only", () => {
  assert.deepEqual(buildAmbient({tab: tab("https://example.com/", {incognito: true}), window: {...win, incognito: true}, page: null, myApps: []}),
    {sensitive: false, nodes: []});
  assert.deepEqual(buildAmbient({tab: null, window: null, page: null, myApps: []}), {sensitive: false, nodes: []});
});

test("ids, roles, the element cap and one focus path", () => {
  const table = element({"data-ambient-id": "grid", "data-ambient-role": "Table", "data-ambient-focused": "true"}, null, "TABLE");
  const rows = Array.from({length: 250}, (_, index) =>
    element({"data-ambient-id": index === 0 ? "bad id" : `r${index}`, "data-ambient-role": index === 1 ? "Widget" : "Row",
      "data-ambient-focused": index === 2 || index === 3 ? "true" : null}, table));
  page({elements: [table, ...rows], url: "http://localhost:8080/"});
  const read = ambientOnPage();
  assert.equal(read.elements[0].children.length, ELEMENT_LIMIT - 1, "the page side stops at 200 elements");
  const answer = buildAmbient({tab: tab("http://localhost:8080/"), window: win, page: read, myApps: DEFAULT_MY_APPS});
  const grid = find(answer.nodes, "grid");
  assert.equal(find(answer.nodes, "bad id"), null);
  assert.equal(find(answer.nodes, "r1").role, "Group");
  assert.equal(grid.focused, true);
  assert.deepEqual(grid.children.filter(child => child.focused).map(child => child.id), ["r2"]);
  page({elements: [table, ...rows.slice(0, 5)], selection: "picked", url: "http://localhost:8080/"});
  const withSelection = buildAmbient({tab: tab("http://localhost:8080/"), window: win, page: ambientOnPage(), myApps: DEFAULT_MY_APPS});
  assert.equal(find(withSelection.nodes, "grid").focused, undefined);
  assert.equal(withSelection.nodes[0].children[0].focused, true);
});

test("a long selection is cut to 20,000 characters without a lone surrogate, and credentials leave the URL", () => {
  page({meta: null, selection: "가".repeat(19999) + "📰 more", url: "https://user:pw@example.com/a"});
  const answer = buildAmbient({tab: tab("https://user:pw@example.com/a"), window: win, page: ambientOnPage(), myApps: []});
  const text = answer.nodes[0].children[0].text;
  assert.equal(text.length, 19999);
  assert.equal(answer.nodes[0].url, "https://example.com/a");
});

test("my apps patterns match scheme, host and port exactly", () => {
  assert.equal(onMyApps("http://localhost:5173/x", DEFAULT_MY_APPS), true);
  assert.equal(onMyApps("http://localhost/x", DEFAULT_MY_APPS), true);
  assert.equal(onMyApps("https://localhost:5173/x", DEFAULT_MY_APPS), false);
  assert.equal(onMyApps("https://team-workspace.ai-dev.example.com/a", DEFAULT_MY_APPS), true);
  assert.equal(onMyApps("https://team-workspace.ai-dev.example.com:8443/a", DEFAULT_MY_APPS), false);
  assert.equal(onMyApps("https://evil.team-workspace.ai.example.com/", DEFAULT_MY_APPS), false);
  assert.deepEqual(cleanPatterns(["HTTP://LOCALHOST:*", "javascript:alert(1)", "https://a.example/path", 3]), ["http://localhost:*"]);
});

test("the background answers the bridge's ambientCurrent with the active tab, and answers it without a granted tab", async () => {
  let native, startup, changed, posted = [];
  const row = element({"data-ambient-id": "row-2", "data-ambient-role": "Row", "data-ambient-selected": "true"});
  globalThis.chrome = {
    windows: {getLastFocused: async options => { assert.deepEqual(options, {windowTypes: ["normal"]}); return win; }},
    tabs: {query: async query => (query.windowId === 1 ? [tab("http://localhost:5173/")] : []),
      onRemoved: {addListener: () => {}}, onUpdated: {addListener: () => {}}},
    scripting: {executeScript: async request => {
      assert.deepEqual(request.target, {tabId: 7, frameIds: [0]});
      page({elements: [row], url: "http://localhost:5173/"});
      return [{frameId: 0, result: request.func()}];
    }},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({missionAllowed: true})}, onChanged: {addListener: value => { changed = value; }}},
    runtime: {id: "fixture", getURL: path => `chrome-extension://fixture/${path}`, getManifest: () => ({version: "0"}),
      onStartup: {addListener: value => { startup = value; }}, onInstalled: {addListener: () => {}}, onMessage: {addListener: () => {}},
      connectNative: () => ({onMessage: {addListener: value => { native = value; }}, onDisconnect: {addListener: () => {}},
        disconnect: () => {}, postMessage: message => posted.push(message)})},
  };
  const background = await import(`./background.js?ambient=${Date.now()}`);
  startup();
  await new Promise(resolve => setTimeout(resolve, 0));
  assert.ok(native, "mission allowed wakes the native connection");
  const id = "6F9619FF-8B86-D011-B42D-00CF4FC964FF";
  await native({operation: "ambientCurrent", id});
  assert.equal(posted.length, 1);
  assert.equal(posted[0].id, id);
  assert.equal(posted[0].ambient.sensitive, false, "the stored list is missing: the defaults apply");
  assert.ok(find(posted[0].ambient.nodes, "row-2")?.selected);
  await native({operation: "ambientCurrent", id: "not-a-uuid"});
  assert.equal(posted.length, 1, "a malformed id gets no answer");
  changed({ambientApps: {newValue: []}}, "local");
  assert.equal((await background.ambientCurrent()).ambient.sensitive, true);
  changed({ambientApps: {newValue: ["http://localhost:5173"]}}, "local");
  assert.equal((await background.ambientCurrent()).ambient.sensitive, false);
  chrome.scripting.executeScript = async () => { throw new Error("cannot access"); };
  const blocked = await background.ambientCurrent();
  assert.equal(blocked.ambient.sensitive, true);
  assert.equal(blocked.ambient.nodes[0].id, "t-7");
});
