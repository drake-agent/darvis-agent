import test, {mock} from "node:test";
import assert from "node:assert/strict";

const store = {};
const on = {};
const tabs = new Map();
const calls = {connect: 0, create: [], update: [], scripts: [], posted: [], captures: []};
const handTab = {id: 7, windowId: 1, url: "https://example.com/article", title: "Article", incognito: false, status: "complete"};
tabs.set(handTab.id, handTab);
let nextTab = 100, nextWindow = 50, autoComplete = true, badge = "", port = null;
const defaultPage = request => ({
  url: tabs.get(request.target.tabId).url, title: "Page", text: "Visible text", truncated: false,
  links: [{text: "Next", href: "https://example.com/next"}], capturedAt: Date.now(), atEnd: false,
});
const defaultOverlay = command => command.action === "mark" ? {marked: true} : {shown: true};
const sensitiveTargets = [];
const plainFrame = (options = {}) => ({sensitive: false, frames: 0, depth: 0, shown: true, ...(options.check ? {changed: false} : {})});
const defaultSensitive = request => plainFrame(request.args?.[0]);
let pageResult = defaultPage, overlayResult = defaultOverlay, sensitiveResult = defaultSensitive;
const windowUpdates = [];
let windowFacts = {left: 40, top: 60, width: 1180, height: 860, state: "normal", focused: false};
const smallJPEG = "data:image/jpeg;base64," + Buffer.from([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 0xFF, 0xD9]).toString("base64");
let captureResult = () => smallJPEG, onCapture = () => {};

const listen = name => ({addListener: fn => { on[name] = fn; }});
function finishLoad(id, url) {
  const tab = tabs.get(id);
  if (!tab) return;
  Object.assign(tab, {url, status: "complete", title: `Title of ${url}`});
  delete tab.pendingUrl;
  on.updated(id, {status: "complete"}, {...tab});
}
function startLoad(id, url) { if (autoComplete) setTimeout(() => finishLoad(id, url), 1); }

globalThis.chrome = {
  runtime: {
    id: "fixture", getURL: path => `chrome-extension://fixture/${path}`, getManifest: () => ({version: "0.3.0"}),
    onMessage: listen("message"), onStartup: listen("startup"), onInstalled: listen("installed"),
    connectNative: name => {
      assert.equal(name, "app.darvis.chrome");
      calls.connect++;
      const connection = {open: true, onMessage: listen("native"), onDisconnect: listen("disconnect"),
        disconnect() { connection.open = false; }, postMessage: message => calls.posted.push(message)};
      port = connection;
      return connection;
    },
  },
  storage: {
    local: {
      get: async defaults => ({...defaults, ...store}),
      set: async values => {
        const changes = {};
        for (const [key, value] of Object.entries(values)) { changes[key] = {oldValue: store[key], newValue: value}; store[key] = value; }
        on.storage?.(changes, "local");
      },
    },
    onChanged: listen("storage"),
  },
  tabs: {
    query: async () => [{...tabs.get(handTab.id)}],
    get: async id => { if (!tabs.has(id)) throw new Error(`No tab with id: ${id}.`); return {...tabs.get(id)}; },
    update: async (id, properties) => {
      calls.update.push({id, ...properties});
      const tab = tabs.get(id);
      if (!tab) throw new Error(`No tab with id: ${id}.`);
      Object.assign(tab, {status: "loading", pendingUrl: properties.url});
      startLoad(id, properties.url);
      return {...tab};
    },
    captureVisibleTab: async (windowId, options) => {
      calls.captures.push({windowId, ...options});
      await onCapture(windowId);
      return captureResult();
    },
    onRemoved: listen("removed"), onUpdated: listen("updated"), onDetached: listen("detached"), onAttached: listen("attached"),
    onActivated: listen("activated"), onHighlighted: listen("highlighted"), onMoved: listen("moved"), onReplaced: listen("replaced"),
  },
  windows: {
    create: async options => {
      calls.create.push(options);
      const tab = {id: nextTab++, windowId: nextWindow++, url: "", pendingUrl: options.url, status: "loading", title: "", incognito: false};
      tabs.set(tab.id, tab);
      startLoad(tab.id, options.url);
      return {id: tab.windowId, focused: false, type: "normal", tabs: [{...tab}]};
    },
    get: async id => ({id, ...windowFacts}),
    update: async (id, properties) => { windowUpdates.push({id, ...properties}); return {id}; },
    onFocusChanged: listen("focus"), onBoundsChanged: listen("bounds"), onRemoved: listen("windowRemoved"),
  },
  scripting: {
    executeScript: async request => {
      calls.scripts.push(request);
      const tab = tabs.get(request.target.tabId);
      if (!tab) throw new Error("No tab");
      if (request.func.name === "readMissionPage") return [{frameId: 0, documentId: "mission", result: await pageResult(request)}];
      if (request.func.name === "missionTabSensitive") {
        sensitiveTargets.push(request.target);
        const reply = sensitiveResult(request);
        return Array.isArray(reply) ? reply : [{frameId: 0, documentId: "mission", result: reply}];
      }
      if (request.func.name === "missionOverlay") return [{frameId: 0, documentId: "mission", result: overlayResult(request.args[0])}];
      if (request.func.name === "capturePage") {
        return [{frameId: 0, documentId: "hand", result: {title: "Article", url: tab.url, text: "Hand text", capturedAt: Date.now(), truncated: false}}];
      }
      return [{frameId: 0, documentId: "hand", result: tab.url}];
    },
  },
  action: {setBadgeText: ({text}) => { badge = text; }, setBadgeBackgroundColor: () => {}},
};

const {readCurrentTab, missionFramesSensitive, missionTabSensitive, missionUrlSensitive, shotJPEG} = await import("./background.js");
const AGENT = ["agentStatus", "agentOpen", "agentRead", "agentScroll", "agentMark", "agentNote", "agentRelease"];
const flush = () => new Promise(resolve => setImmediate(resolve));
let sequence = 0;
async function call(operation, fields = {}) {
  const id = `00000000-0000-4000-8000-${String(++sequence).padStart(12, "0")}`;
  const before = calls.posted.length;
  await on.native({id, operation, ...fields});
  const replies = calls.posted.slice(before).filter(reply => reply.id === id);
  assert.equal(replies.length, 1, `${operation} must answer exactly once`);
  const {id: _, ...reply} = replies[0];
  return reply;
}
const popup = message => new Promise(resolve => on.message(message, {id: "fixture", url: "chrome-extension://fixture/popup.html"}, resolve));
const stopFrom = (tab, frameId = 0) => new Promise(resolve =>
  on.message({type: "missionStop"}, {id: "fixture", url: tab.url, frameId, tab: {id: tab.id, windowId: tab.windowId}}, resolve));
const agentScripts = () => calls.scripts.filter(request => ["readMissionPage", "missionOverlay"].includes(request.func.name));
const lastOverlay = () => agentScripts().filter(request => request.func.name === "missionOverlay").at(-1);
const missionTabs = () => calls.create.map((_, index) => 100 + index);
const currentMission = () => [...tabs.values()].filter(tab => tab.id >= 100).at(-1);

test("switch off: agent operations answer mission_off and touch nothing", async () => {
  assert.equal((await popup({type: "wake"})).missionAllowed, false);
  assert.equal(calls.connect, 0, "the switch is off, so waking must not open the link");
  await popup({type: "connect"});
  await on.native({event: "ready"});
  assert.equal(badge, "ON");
  for (const operation of AGENT) {
    assert.deepEqual(await call(operation, {url: "https://example.com/", direction: "down", quote: "q", label: "l", note: "n", count: 1}),
      {error: "mission_off"}, operation);
  }
  assert.equal(calls.scripts.length, 0);
  assert.equal(calls.create.length, 0);
  assert.equal(calls.update.length, 0);
  assert.equal((await readCurrentTab()).text, "Hand text");
  assert.ok(calls.scripts.every(request => request.target.tabId === handTab.id));
  const state = await popup({type: "disconnect"});
  assert.equal(state.connected, false);
  assert.equal(port.open, false, "with the switch off, releasing the tab closes the link as before");
});

test("turning the switch on opens the link by itself without a tab grant", async () => {
  const state = await popup({type: "mission", allowed: true});
  assert.equal(store.missionAllowed, true);
  assert.equal(state.missionAllowed, true);
  assert.equal(state.tab, false);
  assert.equal(calls.connect, 2, "exactly one new native connection");
  await on.native({event: "ready"});
  const status = await popup({type: "status"});
  assert.equal(status.connected, true);
  assert.equal(status.tab, false);
  assert.equal(badge, "", "badge ON stays reserved for a hand-connected tab");
  assert.deepEqual(await readCurrentTab(), {error: "not_connected"});
  assert.deepEqual(await call("agentStatus"), {ready: true, window: false, version: "0.3.0", stopped: false});
});

test("agentOpen refuses restricted addresses without opening a window", async () => {
  const refused = ["http://example.com/", "https://user:pw@example.com/", "https://:pw@example.com/", "https://example.com/" + "a".repeat(2030),
    "javascript:alert(1)", "file:///etc/hosts", "https://", 42, undefined];
  for (const url of refused) assert.deepEqual(await call("agentOpen", {url}), {error: "restricted"}, String(url).slice(0, 40));
  assert.equal(calls.create.length, 0);
  assert.equal(agentScripts().length, 0);
});

test("first open creates one unfocused window; the second open reuses its tab", async () => {
  assert.deepEqual(await call("agentOpen", {url: "https://example.com/a", note: "첫 페이지를 여는 중"}),
    {url: "https://example.com/a", title: "Title of https://example.com/a", loading: false, stopped: false});
  assert.deepEqual(calls.create, [{url: "https://example.com/a", focused: false, type: "normal", width: 1180, height: 860}]);
  const missionId = missionTabs()[0];
  const painted = lastOverlay();
  assert.deepEqual(painted.target, {tabId: missionId});
  assert.equal(painted.world, "ISOLATED");
  assert.equal(painted.args[0].note, "첫 페이지를 여는 중");
  assert.deepEqual(await call("agentOpen", {url: "https://example.com/b"}),
    {url: "https://example.com/b", title: "Title of https://example.com/b", loading: false, stopped: false});
  assert.equal(calls.create.length, 1, "no second window");
  assert.deepEqual(calls.update, [{id: missionId, url: "https://example.com/b"}]);
  assert.deepEqual(await call("agentStatus"), {ready: true, window: true, version: "0.3.0", stopped: false});
});

test("agentRead and agentScroll reply shapes carry stopped as a boolean", async () => {
  const missionId = currentMission().id;
  const keys = ["atEnd", "capturedAt", "links", "stopped", "text", "title", "truncated", "url"];
  const read = await call("agentRead", {note: "읽는 중"});
  assert.deepEqual(Object.keys(read).sort(), keys);
  assert.equal(read.url, "https://example.com/b");
  assert.equal(read.stopped, false);
  assert.equal(typeof read.capturedAt, "number");
  assert.deepEqual(read.links, [{text: "Next", href: "https://example.com/next"}]);
  const reader = agentScripts().at(-1);
  assert.equal(reader.func.name, "readMissionPage");
  assert.deepEqual(reader.target, {tabId: missionId});
  assert.deepEqual(reader.args, [{scroll: null}]);
  assert.equal(lastOverlay().args[0].note, "읽는 중");
  for (const direction of ["down", "up"]) {
    const scrolled = await call("agentScroll", {direction});
    assert.deepEqual(Object.keys(scrolled).sort(), keys);
    assert.equal(scrolled.stopped, false);
    assert.deepEqual(agentScripts().at(-1).args, [{scroll: direction}]);
  }
  assert.deepEqual(await call("agentScroll", {direction: "left"}), {error: "restricted"});
  pageResult = () => ({error: "sensitive"});
  assert.deepEqual(await call("agentRead"), {error: "sensitive"});
  pageResult = defaultPage;
});

test("the stop flag is reported once, then cleared, and only the mission tab can set it", async () => {
  const mission = currentMission();
  assert.deepEqual(await stopFrom(handTab), {stopped: false});
  assert.deepEqual(await stopFrom(mission, 3), {stopped: false});
  assert.equal((await call("agentNote", {note: "그대로"})).stopped, false);
  assert.deepEqual(await stopFrom(mission), {stopped: true});
  assert.deepEqual(await call("agentNote", {note: "3명 찾음", count: 3, countLabel: "찾음"}), {noted: true, stopped: true});
  const painted = lastOverlay().args[0];
  assert.equal(painted.action, "sync");
  assert.equal(painted.note, "3명 찾음");
  assert.equal(painted.count, 3);
  assert.equal(painted.countLabel, "찾음");
  assert.equal(painted.stopping, true);
  assert.equal((await call("agentRead")).stopped, false);
  assert.equal(lastOverlay().args[0].stopping, false);
});

test("agentMark sends a clamped quote and label to the mission tab only", async () => {
  const missionId = currentMission().id;
  assert.deepEqual(await call("agentMark", {quote: "  Acme \n  CEO ", label: "라".repeat(70)}), {marked: true, stopped: false});
  const painted = lastOverlay();
  assert.deepEqual(painted.target, {tabId: missionId});
  assert.equal(painted.args[0].action, "mark");
  assert.equal(painted.args[0].quote, "Acme CEO");
  assert.equal(painted.args[0].label.length, 60);
  overlayResult = command => command.action === "mark" ? {marked: false} : {shown: true};
  assert.deepEqual(await call("agentMark", {quote: "not on the page", label: "x"}), {marked: false, stopped: false});
  overlayResult = defaultOverlay;
  const before = calls.scripts.length;
  assert.deepEqual(await call("agentMark", {quote: "   ", label: "x"}), {marked: false, stopped: false});
  assert.equal(calls.scripts.length, before);
});

test("open answers loading after 5 s and read answers loading while navigation is pending", async () => {
  autoComplete = false;
  mock.timers.enable({apis: ["setTimeout"]});
  try {
    const pending = call("agentOpen", {url: "https://slow.example/"});
    await flush();
    mock.timers.tick(5000);
    assert.deepEqual(await pending, {url: "https://slow.example/", title: "", loading: true, stopped: false});
    assert.deepEqual(await call("agentRead"), {error: "loading"});
  } finally {
    mock.timers.reset();
    autoComplete = true;
  }
  finishLoad(currentMission().id, "https://slow.example/");
  assert.equal((await call("agentRead")).url, "https://slow.example/");
});

test("an operation that never answers is cut off with timeout at 6 s", async () => {
  pageResult = () => new Promise(() => {});
  mock.timers.enable({apis: ["setTimeout"]});
  try {
    const pending = call("agentRead");
    await flush();
    mock.timers.tick(5999);
    await flush();
    mock.timers.tick(1);
    assert.deepEqual(await pending, {error: "timeout"});
  } finally {
    mock.timers.reset();
    pageResult = defaultPage;
  }
});

test("a read reply stays under 200,000 bytes of JSON", async () => {
  pageResult = request => ({
    ...defaultPage(request), text: "\u0001".repeat(8000),
    links: Array.from({length: 60}, (_, index) => ({text: "\u0001".repeat(80), href: `https://example.com/${index}/${"a".repeat(2020)}`})),
  });
  const reply = await call("agentRead");
  pageResult = defaultPage;
  const bytes = new TextEncoder().encode(JSON.stringify(calls.posted.at(-1))).length;
  assert.ok(bytes < 200000, `${bytes} bytes`);
  assert.ok(reply.links.length > 0 && reply.links.length < 60);
  assert.equal(reply.stopped, false);
});

test("agent operations never script or navigate a tab other than the mission tab", async () => {
  const state = await popup({type: "connect"});
  assert.equal(state.tab, true);
  assert.equal(state.connected, true);
  assert.equal(badge, "ON");
  await call("agentOpen", {url: "https://example.com/c"});
  await call("agentRead");
  await call("agentScroll", {direction: "down"});
  await call("agentMark", {quote: "Visible", label: "x"});
  await call("agentNote", {note: "n"});
  assert.equal((await readCurrentTab()).text, "Hand text");
  const missions = new Set(missionTabs());
  for (const request of agentScripts()) assert.ok(missions.has(request.target.tabId), `scripted tab ${request.target.tabId}`);
  for (const request of calls.update) assert.ok(missions.has(request.id), `navigated tab ${request.id}`);
  assert.ok(agentScripts().every(request => request.target.tabId !== handTab.id));
  const released = await popup({type: "disconnect"});
  assert.equal(released.connected, true, "with the switch on, releasing the tab keeps the Mac link");
  assert.equal(released.tab, false);
  assert.equal(badge, "");
  assert.equal(port.open, true);
});

test("release shows the final note; closing a released window is not a stop", async () => {
  const mission = currentMission();
  assert.deepEqual(await call("agentRelease", {note: "임무 끝"}), {released: true, stopped: false});
  const painted = lastOverlay();
  assert.deepEqual(painted.target, {tabId: mission.id});
  assert.equal(painted.args[0].action, "release");
  assert.equal(painted.args[0].note, "임무 끝");
  tabs.delete(mission.id);
  on.removed(mission.id, {windowId: mission.windowId, isWindowClosing: true});
  const windows = calls.create.length;
  assert.equal((await call("agentOpen", {url: "https://example.com/d"})).url, "https://example.com/d");
  assert.equal(calls.create.length, windows + 1);
});

test("after an accepted stop, open, read and scroll touch nothing and only report the stop", async () => {
  const previous = currentMission();
  tabs.delete(previous.id);
  on.removed(previous.id, {windowId: previous.windowId, isWindowClosing: true});
  assert.deepEqual(await call("agentOpen", {url: "https://example.com/stop-own"}), {error: "closed"});
  const windows = calls.create.length;
  await call("agentOpen", {url: "https://example.com/stop-own"});
  assert.equal(calls.create.length, windows + 1, "this case opens its own mission window");
  const mission = currentMission();
  const before = () => ({create: calls.create.length, update: calls.update.length, scripts: calls.scripts.length});
  for (const [operation, fields] of [["agentOpen", {url: "https://example.com/after-stop", note: "다음"}], ["agentRead", {note: "읽기"}],
    ["agentScroll", {direction: "down"}]]) {
    assert.deepEqual(await stopFrom(mission), {stopped: true});
    const start = before();
    assert.deepEqual(await call(operation, fields), {stopped: true}, `${operation} only reports the stop`);
    assert.deepEqual(before(), start, `${operation} creates no window, updates no tab and runs no page script`);
  }
  assert.deepEqual(await stopFrom(mission), {stopped: true});
  tabs.delete(mission.id);
  on.removed(mission.id, {windowId: mission.windowId, isWindowClosing: true});
  const start = before();
  assert.deepEqual(await call("agentOpen", {url: "https://example.com/after-stop"}), {stopped: true}, "a pending stop wins over a closed window");
  assert.deepEqual(before(), start, "no new window after a stop");
  assert.deepEqual(await call("agentOpen", {url: "https://example.com/after-stop"}), {error: "closed"});
  assert.equal((await call("agentOpen", {url: "https://example.com/after-stop"})).stopped, false, "the stop was reported once");
});

test("a closed mission window answers closed once, then the next open makes a new window", async () => {
  let mission = currentMission();
  tabs.delete(mission.id);
  on.removed(mission.id, {windowId: mission.windowId, isWindowClosing: true});
  let windows = calls.create.length;
  assert.deepEqual(await call("agentOpen", {url: "https://example.com/e"}), {error: "closed"});
  assert.equal(calls.create.length, windows);
  assert.equal((await call("agentOpen", {url: "https://example.com/e"})).url, "https://example.com/e");
  assert.equal(calls.create.length, windows + 1);

  mission = currentMission();
  tabs.delete(mission.id);
  assert.deepEqual(await call("agentRead"), {error: "closed"}, "found gone without a removal event");
  windows = calls.create.length;
  assert.equal((await call("agentOpen", {url: "https://example.com/f"})).url, "https://example.com/f");
  assert.equal(calls.create.length, windows + 1);

  mission = currentMission();
  tabs.get(mission.id).windowId = 1;
  assert.deepEqual(await call("agentNote", {note: "moved"}), {error: "closed"}, "a tab dragged out of the mission window is no longer the mission tab");
  assert.equal((await call("agentStatus")).window, false);
});

test("switching off removes the overlay, forgets the window and answers mission_off", async () => {
  await popup({type: "connect"});
  await call("agentOpen", {url: "https://example.com/g"});
  const mission = currentMission();
  const windows = calls.create.length;
  await popup({type: "mission", allowed: false});
  assert.equal(store.missionAllowed, false);
  assert.equal(lastOverlay().args[0].action, "remove");
  assert.deepEqual(lastOverlay().target, {tabId: mission.id});
  assert.equal(port.open, true, "the hand-connected tab keeps the link");
  assert.deepEqual(await call("agentRead"), {error: "mission_off"});
  await popup({type: "disconnect"});
  assert.equal(port.open, false, "no tab and no mission: the link closes");
  const connections = calls.connect;
  await chrome.storage.local.set({missionAllowed: true});
  await flush();
  assert.equal(calls.connect, connections + 1, "a storage change turns the switch on, as a test harness would");
  await on.native({event: "ready"});
  await call("agentOpen", {url: "https://example.com/h"});
  assert.equal(calls.create.length, windows + 1, "the forgotten window is never reused");
});

test("with the switch on, the link retries twice in a row and then waits for a wake event", async () => {
  const connections = calls.connect;
  await on.disconnect();
  await on.disconnect();
  assert.equal(calls.connect, connections + 2);
  await on.disconnect();
  assert.equal(calls.connect, connections + 2, "no third retry");
  assert.equal((await popup({type: "status"})).connected, false);
  on.startup();
  await flush();
  assert.equal(calls.connect, connections + 3);
  on.installed();
  await popup({type: "wake"});
  assert.equal(calls.connect, connections + 3, "an open link is not reopened");
});

test("runtime-p1 R8: the switch turned off while a page is read answers mission_off and sends no page text", async () => {
  await popup({type: "mission", allowed: true});
  await on.native({event: "ready"});
  await popup({type: "connect"});
  await call("agentOpen", {url: "https://example.com/r8"});
  const posted = calls.posted.length;
  pageResult = async request => {
    await popup({type: "mission", allowed: false});
    return {...defaultPage(request), text: "R8 secret page text"};
  };
  try {
    assert.deepEqual(await call("agentRead"), {error: "mission_off"}, "runtime-p1: R8 a read that outlived the switch answers mission_off");
  } finally { pageResult = defaultPage; }
  assert.ok(!JSON.stringify(calls.posted.slice(posted)).includes("R8 secret page text"), "runtime-p1: R8 no page text reaches the Mac");

  await popup({type: "mission", allowed: true});
  await call("agentOpen", {url: "https://example.com/r8b"});
  assert.equal((await call("agentRead")).text, "Visible text", "runtime-p1: R8 with the switch left on the read returns the page");
});

test("the switch turned off while a page is being opened answers mission_off and opens or navigates nothing", async () => {
  await popup({type: "mission", allowed: true});
  await on.native({event: "ready"});
  await popup({type: "connect"});
  const realGet = chrome.tabs.get;
  async function openWhile(url, during) {
    let opened = await call("agentOpen", {url: "https://example.com/switch-setup"});
    if (opened.error === "closed") opened = await call("agentOpen", {url: "https://example.com/switch-setup"});
    assert.equal(opened.url, "https://example.com/switch-setup", "an open mission window to start from");
    let release, reached;
    const held = new Promise(resolve => { release = resolve; });
    const entered = new Promise(resolve => { reached = resolve; });
    chrome.tabs.get = async id => { reached(); await held; return realGet(id); };
    try {
      const before = {create: calls.create.length, update: calls.update.length, scripts: calls.scripts.length};
      const pending = call("agentOpen", {url});
      await entered;
      chrome.tabs.get = realGet;
      await during();
      release();
      const reply = await pending;
      const syncs = calls.scripts.slice(before.scripts).filter(request =>
        request.func.name === "missionOverlay" && request.args[0].action === "sync");
      return {reply, created: calls.create.length - before.create, updated: calls.update.length - before.update, syncs: syncs.length};
    } finally {
      chrome.tabs.get = realGet;
      release();
    }
  }
  try {
    const off = await openWhile("https://example.com/switch-a", () => popup({type: "mission", allowed: false}));
    assert.deepEqual(off, {reply: {error: "mission_off"}, created: 0, updated: 0, syncs: 0}, "switch off mid-open: no window, no navigation, no overlay");
    await popup({type: "mission", allowed: true});
    assert.equal((await call("agentStatus")).window, false, "the refused open is not recorded as the mission");
    const flipped = await openWhile("https://example.com/switch-b", async () => {
      await popup({type: "mission", allowed: false});
      await popup({type: "mission", allowed: true});
    });
    assert.deepEqual(flipped, {reply: {error: "mission_off"}, created: 0, updated: 0, syncs: 0}, "switch off and on mid-open: the open it started under is gone");
    assert.equal((await call("agentStatus")).window, false);

    const windows = calls.create.length;
    const fresh = await call("agentOpen", {url: "https://example.com/switch-c"});
    assert.equal(fresh.url, "https://example.com/switch-c", "with the switch left on the open returns its page");
    assert.equal(calls.create.length, windows + 1, "a new window when none is open");
    const updates = calls.update.length;
    assert.equal((await call("agentOpen", {url: "https://example.com/switch-d"})).url, "https://example.com/switch-d");
    assert.equal(calls.create.length, windows + 1, "the second open reuses the window");
    assert.equal(calls.update.length, updates + 1);
  } finally {
    await popup({type: "mission", allowed: true});
  }
});

function dragToAlexWindow(id, url) {
  const tab = tabs.get(id);
  on.detached?.(id, {oldWindowId: tab.windowId, oldPosition: 0});
  Object.assign(tab, {windowId: 1, url, title: "Inbox"});
  on.attached?.(id, {newWindowId: 1, newPosition: 1});
}
async function openFresh(url) {
  let opened = await call("agentOpen", {url});
  if (opened.error === "closed") opened = await call("agentOpen", {url});
  assert.equal(opened.url, url);
}

test("mission tab moved to another window while the overlay paint before a read is pending answers closed and reads nothing", async () => {
  await openFresh("https://example.com/moved-a");
  const mission = currentMission();
  const posted = calls.posted.length;
  let movedAt = null;
  overlayResult = command => {
    if (command.action === "sync" && movedAt === null) {
      dragToAlexWindow(mission.id, "https://mail.example.com/inbox");
      movedAt = calls.scripts.length;
    }
    return defaultOverlay(command);
  };
  pageResult = request => ({...defaultPage(request), text: "Alex inbox secret A"});
  try {
    assert.deepEqual(await call("agentRead"), {error: "closed"}, "a read whose tab left the mission window answers closed");
  } finally { overlayResult = defaultOverlay; pageResult = defaultPage; }
  assert.notEqual(movedAt, null, "the tab was moved during the paint");
  assert.ok(!calls.scripts.slice(movedAt).some(request => request.func.name === "readMissionPage"), "no reader runs after the move");
  assert.ok(!JSON.stringify(calls.posted.slice(posted)).includes("Alex inbox secret A"), "no page text reaches the Mac");
  assert.ok(!JSON.stringify(calls.posted.slice(posted)).includes("mail.example.com"), "no page url reaches the Mac");
  assert.equal((await call("agentStatus")).window, false, "the moved tab is no longer the mission tab");
  const windows = calls.create.length;
  assert.equal((await call("agentOpen", {url: "https://example.com/moved-b"})).url, "https://example.com/moved-b");
  assert.equal(calls.create.length, windows + 1, "the next open makes a new mission window");
});

test("mission tab moved to another window while the reader runs answers closed and drops the page text", async () => {
  await openFresh("https://example.com/moved-c");
  const mission = currentMission();
  const posted = calls.posted.length;
  pageResult = request => {
    dragToAlexWindow(mission.id, "https://bank.example.com/balance");
    return {...defaultPage(request), text: "Alex bank secret B"};
  };
  try {
    assert.deepEqual(await call("agentRead"), {error: "closed"}, "a read that outlived the mission tab answers closed");
  } finally { pageResult = defaultPage; }
  assert.ok(!JSON.stringify(calls.posted.slice(posted)).includes("Alex bank secret B"), "the page text it read is not sent");
  assert.equal((await call("agentStatus")).window, false);
});

test("mission tab moved to another window: with no move the same read returns the page text", async () => {
  await openFresh("https://example.com/moved-d");
  pageResult = request => ({...defaultPage(request), text: "Mission page text D"});
  try {
    assert.equal((await call("agentRead")).text, "Mission page text D");
    assert.equal((await call("agentScroll", {direction: "down"})).text, "Mission page text D");
  } finally { pageResult = defaultPage; }
  assert.equal((await call("agentStatus")).window, true);
});

test("mission tab moved to another window while a reader hangs answers closed, not timeout", async () => {
  await openFresh("https://example.com/moved-e");
  const posted = calls.posted.length;
  pageResult = () => new Promise(() => {});
  mock.timers.enable({apis: ["setTimeout"]});
  try {
    const pending = call("agentRead");
    await flush();
    dragToAlexWindow(currentMission().id, "https://mail.example.com/inbox");
    await flush();
    mock.timers.tick(6000);
    assert.deepEqual(await pending, {error: "closed"});
  } finally {
    mock.timers.reset();
    pageResult = defaultPage;
  }
  assert.ok(!JSON.stringify(calls.posted.slice(posted)).includes("mail.example.com"), "no page url reaches the Mac");
  assert.equal((await call("agentStatus")).window, false);
});

test("agentWindow checks the mission tab read-only; agentFront raises it; neither uses up a stop", async () => {
  await call("agentOpen", {url: "https://example.com/window"});
  const mission = currentMission();
  mission.active = true;
  const reply = await call("agentWindow");
  assert.deepEqual(reply, {url: "https://example.com/window", windowState: "normal", active: true, split: false, sensitive: false});
  assert.equal(sensitiveTargets.at(-1).allFrames, true, "every frame of the tab is checked");
  sensitiveResult = () => ({...plainFrame(), sensitive: true});
  assert.equal((await call("agentWindow")).sensitive, true);
  sensitiveResult = () => { throw new Error("no access"); };
  assert.equal((await call("agentWindow")).sensitive, true);
  sensitiveResult = () => [{frameId: 0, result: {...plainFrame(), frames: 1}}, {frameId: 7, result: {...plainFrame(), depth: 1, sensitive: true}}];
  assert.equal((await call("agentWindow")).sensitive, true);
  sensitiveResult = () => [{frameId: 0, result: {...plainFrame(), frames: 1}}];
  assert.equal((await call("agentWindow")).sensitive, true);
  sensitiveResult = request => [{frameId: 0, documentId: "top", result: {...plainFrame(request.args[0]), frames: 1}},
    {frameId: 7, documentId: "child", result: {...plainFrame(request.args[0]), depth: 1}}];
  assert.equal((await call("agentWindow")).sensitive, false);
  let scans = 0;
  sensitiveResult = request => [{frameId: 0, documentId: ++scans === 1 ? "login" : "code", result: plainFrame(request.args[0])}];
  assert.equal((await call("agentWindow")).sensitive, true, "a document replaced at the same URL");
  sensitiveResult = request => ({...plainFrame(request.args[0]), ...(request.args[0]?.check ? {changed: true} : {})});
  assert.equal((await call("agentWindow")).sensitive, true, "a field added during the check");
  const checks = calls.scripts.filter(request => request.func.name === "missionTabSensitive").slice(-2);
  assert.ok(checks[0].args[0].watch && checks[1].args[0].check === checks[0].args[0].watch, "the second scan checks the watcher the first armed");
  sensitiveResult = defaultSensitive;
  mission.active = false;
  assert.equal((await call("agentWindow")).active, false);
  mission.active = true;
  assert.deepEqual(await stopFrom(mission), {stopped: true});
  assert.equal("stopped" in (await call("agentWindow")), false);
  assert.ok((await call("agentShot")).jpeg, "a picture is taken while a stop waits");
  assert.deepEqual(await call("agentFront"), {fronted: true});
  assert.deepEqual(calls.update.at(-1), {id: mission.id, active: true});
  assert.deepEqual(windowUpdates.at(-1), {id: mission.windowId, focused: true});
  assert.deepEqual(await call("agentRead"), {stopped: true}, "the stop was kept for the mission");
  tabs.delete(mission.id);
  assert.deepEqual(await call("agentWindow"), {error: "closed"});
  assert.deepEqual(await call("agentShot"), {error: "closed"});
  assert.deepEqual(await call("agentFront"), {error: "closed"});
});

async function shotMission(url) {
  await openFresh(url);
  const mission = currentMission();
  mission.active = true;
  return mission;
}
const capturesNow = () => calls.captures.length;

test("agentShot pictures the mission tab's own window and names the page it pictured", async () => {
  const mission = await shotMission("https://example.com/shot-plain");
  const before = capturesNow();
  const reply = await call("agentShot");
  assert.deepEqual(reply, {jpeg: smallJPEG.split(",")[1], url: "https://example.com/shot-plain"});
  assert.deepEqual(calls.captures.slice(before), [{windowId: mission.windowId, format: "jpeg", quality: 70}]);
  const scans = calls.scripts.filter(request => request.func.name === "missionTabSensitive").slice(-2);
  assert.ok(scans.every(request => request.target.tabId === mission.id && request.target.allFrames && request.world === "ISOLATED"));
  assert.ok(scans[0].args[0].watch && scans[1].args[0].check === scans[0].args[0].watch, "the re-read checks the watcher it armed");
  assert.ok(Buffer.from(reply.jpeg, "base64").subarray(0, 2).equals(Buffer.from([0xFF, 0xD8])));
});

test("agentShot refuses a split, inactive or minimized mission tab without capturing", async () => {
  const mission = await shotMission("https://example.com/shot-refused");
  const before = capturesNow();
  chrome.tabs.SPLIT_VIEW_ID_NONE = -1;
  try {
    mission.splitViewId = 4;
    assert.deepEqual(await call("agentShot"), {error: "shot_split"});
    assert.equal((await call("agentWindow")).split, true, "다시 맡기기 sees the split too");
    delete mission.splitViewId;
    assert.deepEqual(await call("agentShot"), {error: "shot_split"}, "a Chrome with split tabs that reports none counts as split");
    mission.splitViewId = -1;
    assert.ok((await call("agentShot")).jpeg, "not in a split");
    assert.equal((await call("agentWindow")).split, false);
  } finally { delete chrome.tabs.SPLIT_VIEW_ID_NONE; delete mission.splitViewId; }
  assert.equal((await call("agentWindow")).split, false, "an older Chrome without split tabs is not split");
  mission.active = false;
  assert.deepEqual(await call("agentShot"), {error: "shot_other_tab"});
  mission.active = true;
  windowFacts = {...windowFacts, state: "minimized"};
  try { assert.deepEqual(await call("agentShot"), {error: "shot_minimized"}); }
  finally { windowFacts = {...windowFacts, state: "normal"}; }
  assert.equal(capturesNow(), before + 1, "only the unsplit shot captured");
});

test("agentShot refuses a tab whose check finds a field, misses a frame or throws", async () => {
  await shotMission("https://example.com/shot-page");
  const before = capturesNow();
  try {
    sensitiveResult = request => ({...plainFrame(request.args[0]), sensitive: true});
    assert.deepEqual(await call("agentShot"), {error: "shot_sensitive"});
    sensitiveResult = () => { throw new Error("Cannot access contents of the page"); };
    assert.deepEqual(await call("agentShot"), {error: "shot_sensitive"});
    sensitiveResult = request => [{frameId: 0, documentId: "top", result: {...plainFrame(request.args[0]), frames: 1}}];
    assert.deepEqual(await call("agentShot"), {error: "shot_sensitive"}, "a rendered frame with no reply");
  } finally { sensitiveResult = defaultSensitive; }
  assert.equal(capturesNow(), before);
});

test("agentShot and agentWindow refuse a security, 2FA, token or key page by its address, before any frame scan", async () => {
  for (const url of ["https://gitea.example.com/user/settings/security", "https://github.com/settings/two_factor_authentication/setup/intro",
                     "https://github.com/settings/tokens/new", "https://github.com/settings/personal-access-tokens/new",
                     "https://github.com/settings/keys", "https://gitlab.com/-/user_settings/personal_access_tokens",
                     "https://gitlab.com/-/profile/two_factor_auth", "https://myaccount.google.com/signinoptions/two-step-verification",
                     "https://example.com/#/account/mfa", "https://example.com/app?tab=recovery-codes"]) {
    await shotMission(url);
    const scans = calls.scripts.filter(request => request.func.name === "missionTabSensitive").length;
    const before = capturesNow();
    assert.deepEqual(await call("agentShot"), {error: "shot_sensitive"}, url);
    assert.equal((await call("agentWindow")).sensitive, true, url);
    assert.equal(calls.scripts.filter(request => request.func.name === "missionTabSensitive").length, scans, `no frame scanned: ${url}`);
    assert.equal(capturesNow(), before, `nothing captured: ${url}`);
  }
});

test("agentShot drops the picture when anything changes between its check and its re-read", async () => {
  const mission = await shotMission("https://example.com/shot-changes");
  const other = 9999;
  const cases = [
    ["a tab switch away and back", () => { on.activated({tabId: other, windowId: mission.windowId}); on.activated({tabId: mission.id, windowId: mission.windowId}); }],
    ["a tab update", () => on.updated(mission.id, {title: "새 제목"}, {...mission})],
    ["a window focus change", () => on.focus(mission.windowId)],
    ["a window bounds change", () => on.bounds({id: mission.windowId})],
    ["a URL change", () => { mission.url = "https://example.com/shot-elsewhere"; }],
    ["the tab no longer active", () => { mission.active = false; }],
    ["the window moved", () => { windowFacts = {...windowFacts, left: 400}; }],
    ["a frame's document replaced", () => { sensitiveResult = request => [{frameId: 0, documentId: "other", result: plainFrame(request.args[0])}]; }],
  ];
  for (const [label, change] of cases) {
    onCapture = change;
    try { assert.deepEqual(await call("agentShot"), {error: "shot_changed"}, label); }
    finally {
      onCapture = () => {};
      mission.url = "https://example.com/shot-changes"; mission.active = true;
      windowFacts = {...windowFacts, left: 40};
      sensitiveResult = defaultSensitive;
    }
  }
  for (const [label, reply] of [["watched change", {changed: true}], ["field at re-read", {sensitive: true}], ["no watcher answer", {changed: undefined}]]) {
    sensitiveResult = request => ({...plainFrame(request.args[0]), ...(request.args[0].check ? reply : {})});
    try { assert.deepEqual(await call("agentShot"), {error: "shot_sensitive"}, label); }
    finally { sensitiveResult = defaultSensitive; }
  }
  onCapture = () => on.activated({tabId: other, windowId: mission.windowId + 1000});
  try { assert.ok((await call("agentShot")).jpeg); } finally { onCapture = () => {}; }
});

test("agentShot keeps the picture under the size caps or refuses it", async () => {
  await shotMission("https://example.com/shot-large");
  const huge = "data:image/jpeg;base64," + Buffer.alloc(400000, 7).toString("base64");
  captureResult = () => huge;
  try {
    assert.deepEqual(await call("agentShot"), {error: "shot_too_large"}, "no way to shrink it");
    const posted = calls.posted.at(-1);
    assert.ok(new TextEncoder().encode(JSON.stringify(posted)).length < 200000);
    for (const [size, fits] of [[145000, true], [145001, false]]) {
      globalThis.createImageBitmap = async () => ({width: 2360, height: 1720, close() {}});
      globalThis.OffscreenCanvas = class {
        constructor(width, height) { this.width = width; this.height = height; }
        getContext() { return {drawImage() {}}; }
        async convertToBlob() { const bytes = Buffer.alloc(size, 1); bytes[0] = 0xFF; bytes[1] = 0xD8; return new Blob([bytes]); }
      };
      try {
        const reply = await call("agentShot");
        if (fits) {
          assert.equal(Buffer.from(reply.jpeg, "base64").length, 145000);
          assert.ok(new TextEncoder().encode(JSON.stringify(calls.posted.at(-1))).length < 200000, "the reply stays under REPLY_LIMIT_BYTES");
        } else assert.deepEqual(reply, {error: "shot_too_large"});
      } finally { delete globalThis.createImageBitmap; delete globalThis.OffscreenCanvas; }
    }
  } finally { captureResult = () => smallJPEG; }
  assert.equal(await shotJPEG("data:image/png;base64,iVBORw0K"), null, "only a JPEG is passed on");
});

test("missionFramesSensitive fails closed on a missing, odd or sensitive frame reply", () => {
  const frame = (frameId, fields = {}) => ({frameId, result: {...plainFrame(), ...fields}});
  assert.equal(missionFramesSensitive(undefined), true);
  assert.equal(missionFramesSensitive([]), true);
  assert.equal(missionFramesSensitive([{frameId: 0, result: false}]), true, "an old-style bare reply is not trusted");
  assert.equal(missionFramesSensitive([{frameId: 0, result: null}]), true, "a frame whose script failed");
  assert.equal(missionFramesSensitive([{frameId: 0, result: {sensitive: false, frames: 0}}]), true, "a reply without depth");
  assert.equal(missionFramesSensitive([frame(3)]), true, "no top frame");
  assert.equal(missionFramesSensitive([frame(0)]), false);
  assert.equal(missionFramesSensitive([frame(0, {frames: 1}), frame(5, {depth: 1, shown: false})]), true);
  assert.equal(missionFramesSensitive([frame(0, {frames: 1}), frame(5, {depth: 1})]), false);
  assert.equal(missionFramesSensitive([frame(0, {frames: 1}), frame(9, {depth: 2})]), true);
  assert.equal(missionFramesSensitive([frame(0, {frames: 1}), frame(5, {depth: 1, frames: 1}), frame(9, {depth: 2})]), false);
  assert.equal(missionFramesSensitive([frame(0)], true), true);
  assert.equal(missionFramesSensitive([frame(0, {changed: false})], true), false);
  assert.equal(missionFramesSensitive([frame(0, {changed: true})], true), true);
});

function matchesOne(element, part) {
  const found = part.trim().match(/^(input)?\[([\w-]+)(\*=|~=|=)"([^"]*)"( i)?\]$/);
  if (!found) throw new Error(`selector ${part}`);
  if ((found[1] && element.tagName !== "INPUT") || element.attrs[found[2]] === undefined) return false;
  let value = element.attrs[found[2]], wanted = found[4];
  if (found[5]) { value = value.toLowerCase(); wanted = wanted.toLowerCase(); }
  return found[3] === "=" ? value === wanted : found[3] === "*=" ? value.includes(wanted) : value.split(/\s+/).includes(wanted);
}
function node(tag, attrs = {}, children = [], {rects = 1, shadow = null, closed = false, text = "", value, readOnly = false,
                                             box = {width: 120, height: 24}} = {}) {
  const element = {nodeType: 1, tagName: tag.toUpperCase(), attrs, children, closed, shadow: shadow && root(shadow), parentNode: null,
    value, readOnly, disabled: false};
  for (const child of children) child.parentNode = element;
  element.getClientRects = () => ({length: rects});
  element.getBoundingClientRect = () => (rects ? box : {width: 0, height: 0});
  element.getAttribute = name => attrs[name] ?? null;
  element.getAttributeNames = () => Object.keys(attrs);
  Object.defineProperty(element, "childNodes", {get: () => [...(text ? [{nodeType: 3, textContent: text, parentNode: element}] : []), ...element.children]});
  element.matches = selector => selector.split(/,\s*/).some(part => matchesOne(element, part));
  element.shadowRoot = closed ? null : element.shadow;
  element.getRootNode = () => element.tree ?? globalThis.document;
  Object.defineProperty(element, "textContent", {get: () => [text, ...element.children.map(child => child.textContent)].filter(Boolean).join("\n")});
  Object.defineProperty(element, "innerText", {get: () => rects === 0 ? "" : [text, ...element.children.map(child => child.innerText)].filter(Boolean).join("\n")});
  Object.defineProperty(element, "labels", {get: () => {
    if (element.tagName !== "INPUT" && element.tagName !== "TEXTAREA") return undefined;
    const tree = element.getRootNode();
    const found = attrs.id ? descendants(tree).filter(other => other.tagName === "LABEL" && other.attrs.for === attrs.id) : [];
    for (let up = element.parentNode; up; up = up.parentNode) if (up.tagName === "LABEL" && !found.includes(up)) found.push(up);
    return found;
  }});
  Object.assign(element, queries(() => descendants(element)));
  return element;
}
function root(children) {
  const shadowRoot = {children};
  for (const element of descendants(shadowRoot)) element.tree = shadowRoot;
  shadowRoot.getElementById = id => descendants(shadowRoot).find(element => element.attrs.id === id) ?? null;
  Object.assign(shadowRoot, queries(() => descendants(shadowRoot)));
  return shadowRoot;
}
function descendants(parent) { return parent.children.flatMap(child => [child, ...descendants(child)]); }
function queries(all) {
  return {
    querySelectorAll: selector => selector === "*" ? all()
      : all().filter(element => selector.split(/,\s*/).map(name => name.toUpperCase()).includes(element.tagName)),
    querySelector(selector) { return this.querySelectorAll(selector)[0] ?? null; },
  };
}
function scanPage(children, {depth = 0, options = {}, shadowAccess = true, url} = {}) {
  if (url) globalThis.location = {href: url};
  globalThis.document = root(children);
  globalThis.document.body = node("body", {}, []);
  globalThis.document.body.children = children;
  const top = {}; top.parent = top;
  if (depth) { globalThis.parent = top; globalThis.innerWidth = 800; globalThis.innerHeight = 600; }
  if (shadowAccess) chrome.dom = {openOrClosedShadowRoot: element => element.shadow ?? null};
  try { return missionTabSensitive(options); }
  finally {
    delete globalThis.document; delete globalThis.parent; delete globalThis.innerWidth; delete globalThis.innerHeight; delete chrome.dom;
    delete globalThis.location;
  }
}

test("missionTabSensitive matches password- and code-named fields with client rects, and counts child frames", () => {
  assert.deepEqual(scanPage([node("input", {type: "password"}), node("iframe"), node("iframe", {}, [], {rects: 0})]),
    {sensitive: true, frames: 1, depth: 0, shown: true});
  assert.equal(scanPage([node("input", {type: "password"}, [], {rects: 0})]).sensitive, false, "a field with no client rects (display: none) is not shown");
  for (const attrs of [{"aria-label": "OTP 입력"}, {"aria-label": "인증 코드"}, {"aria-label": "인증번호 6자리"}, {"aria-label": "비밀번호"},
                       {name: "userPass", type: "text"}, {autocomplete: "one-time-code"}, {id: "pwd"}]) {
    assert.equal(scanPage([node("input", attrs)]).sensitive, true, JSON.stringify(attrs));
  }
  assert.equal(scanPage([node("input", {type: "text", name: "q"})]).sensitive, false, "a plain search field is not marked");
});

test("missionTabSensitive walks open and closed shadow roots, in the top frame and in child frames", () => {
  const login = (field, closed) => [node("form", {}, [node("sl-input", {}, [], {shadow: [node("div", {}, [field])], closed})])];
  for (const closed of [false, true]) {
    const kind = closed ? "closed" : "open";
    assert.equal(scanPage(login(node("input", {type: "password", name: "password"}), closed)).sensitive, true, `password in an ${kind} shadow root`);
    assert.equal(scanPage(login(node("input", {type: "text", name: "password"}), closed)).sensitive, true, `revealed password in an ${kind} shadow root`);
    const child = scanPage(login(node("input", {type: "text", name: "password"}), closed), {depth: 1});
    assert.deepEqual([child.sensitive, child.depth, child.shown], [true, 1, true], `the same inside a child frame (${kind})`);
    assert.equal(missionFramesSensitive([{frameId: 0, result: {...plainFrame(), frames: 1}}, {frameId: 4, result: child}]), true);
    assert.equal(scanPage(login(node("input", {type: "text", name: "q"}), closed)).sensitive, false, `a plain field in an ${kind} shadow root`);
  }
  const shoelace = (hostAttrs, closed) => [node("sl-input", hostAttrs, [], {shadow: [node("div", {}, [node("input", {type: "text", id: "input", name: ""})])], closed})];
  for (const closed of [false, true]) {
    assert.equal(scanPage(shoelace({type: "password", "password-toggle": ""}, closed)).sensitive, true, `Shoelace revealed password (${closed ? "closed" : "open"})`);
    assert.equal(scanPage(shoelace({type: "password"}, closed), {depth: 1}).sensitive, true, "the same inside a child frame");
    assert.equal(scanPage(shoelace({autocomplete: "one-time-code"}, closed)).sensitive, true, "a code host");
    assert.equal(scanPage(shoelace({type: "text", name: "q"}, closed)).sensitive, false, "a plain Shoelace search field");
  }
  assert.equal(scanPage([node("x-login", {type: "password"}, [], {shadow: [node("x-inner", {}, [], {shadow: [node("input", {type: "text"})]})]})]).sensitive, true,
    "a marked host's mark reaches nested shadow roots");
  assert.equal(scanPage([node("x-embed", {}, [], {shadow: [node("iframe")], closed: true})]).frames, 1);
  assert.equal(scanPage([node("x-a", {}, [], {shadow: [node("x-b", {}, [], {shadow: [node("input", {type: "password"})], closed: true})]})]).sensitive, true);
  assert.throws(() => scanPage(login(node("input", {type: "password"}), true), {shadowAccess: false}), /shadow/,
    "no shadow root access is an error (the caller counts it as sensitive)");
});

test("missionTabSensitive blocks Gitea's scratch-code box named only by <label for=token>", () => {
  const gitea = (inputAttrs, labelText = "Scratch code") => [node("form", {}, [
    node("div", {}, [node("label", {for: "token"}, [], {text: labelText}), node("input", inputAttrs)]),
    node("button", {}, [], {text: "Verify"})])];
  assert.equal(scanPage(gitea({id: "token", name: "token", type: "text", autocomplete: "off"})).sensitive, true, "Gitea as shipped");
  assert.equal(scanPage(gitea({id: "token", name: "t", type: "text"})).sensitive, true, "the label alone (for=) names it");
  assert.equal(scanPage(gitea({id: "x1", name: "token", type: "text"}, "Name")).sensitive, true, "the name alone (token) names it");
  assert.equal(scanPage(gitea({id: "token", name: "t", type: "text"}, "복구 코드")).sensitive, true, "a Korean label");
  assert.equal(scanPage(gitea({id: "token", name: "t", type: "text"}, "Scratch code"), {depth: 1}).sensitive, true, "inside a child frame");
});

test("missionTabSensitive reads a field's accessible name: wrapping label, aria-labelledby, placeholder, title", () => {
  const plain = {type: "text", name: "f", id: "f"};
  assert.equal(scanPage([node("label", {}, [node("input", plain)], {text: "Recovery code"})]).sensitive, true, "wrapping label");
  assert.equal(scanPage([node("span", {id: "h"}, [], {text: "Two-factor authentication code"}),
    node("input", {...plain, "aria-labelledby": "h"})]).sensitive, true, "aria-labelledby");
  assert.equal(scanPage([node("p", {id: "d"}, [], {text: "Enter one of your backup codes"}),
    node("input", {...plain, "aria-describedby": "d"})]).sensitive, true, "aria-describedby");
  for (const extra of [{placeholder: "XXXXX-XXXXX recovery code"}, {placeholder: "6자리 인증 코드"}, {title: "Authentication code"},
                       {placeholder: "Enter code"}, {"aria-label": "Security key PIN"}, {placeholder: "보안 코드"}]) {
    assert.equal(scanPage([node("input", {...plain, ...extra})]).sensitive, true, JSON.stringify(extra));
  }
  assert.equal(scanPage([node("textarea", {name: "notes", "aria-label": "Recovery codes"})]).sensitive, true, "a text area");
  assert.equal(scanPage([node("label", {}, [node("input", {type: "search", name: "q"})], {text: "Search"})]).sensitive, false);
  assert.equal(scanPage([node("label", {for: "e"}, [], {text: "Email address"}), node("input", {type: "email", id: "e", name: "email"})]).sensitive, false);
  assert.equal(scanPage([node("label", {}, [node("input", {type: "checkbox", name: "remember"})], {text: "Remember this code"})]).sensitive, false);
  const shadowed = [node("x-field", {}, [], {closed: true, shadow: [node("label", {for: "c"}, [], {text: "Verification code"}),
    node("input", {type: "text", id: "c", name: "v"})]})];
  assert.equal(scanPage(shadowed).sensitive, true, "a label inside a closed shadow root");
  const labelledby = [node("x-field", {}, [], {shadow: [node("span", {id: "lab"}, [], {text: "백업 코드"}),
    node("input", {type: "text", "aria-labelledby": "lab"})]})];
  assert.equal(scanPage(labelledby).sensitive, true, "aria-labelledby inside an open shadow root");
});

test("missionTabSensitive blocks GitHub, GitLab, Google and Microsoft code boxes by name or id", () => {
  for (const attrs of [{name: "app_otp", id: "app_totp", type: "text"}, {name: "recovery_code", id: "recovery_code", type: "text"},
                       {name: "user[otp_attempt]", id: "user_otp_attempt", type: "text"}, {name: "totpPin", id: "totpPin", type: "tel"},
                       {name: "backupCodePin", type: "tel"}, {name: "otc", id: "idTxtBx_SAOTCC_OTC", type: "tel"},
                       {name: "scratch", type: "number"}, {id: "verification-code", type: "text"}, {name: "pinCode", type: "tel"},
                       {autocomplete: "one-time-code", type: "text"}, {autocomplete: "cc-csc", type: "text"}]) {
    assert.equal(scanPage([node("input", attrs)]).sensitive, true, JSON.stringify(attrs));
  }
  for (const attrs of [{name: "shipping", type: "text"}, {name: "q", type: "search"}, {name: "spinner", type: "text"}]) {
    assert.equal(scanPage([node("input", attrs)]).sensitive, false, JSON.stringify(attrs));
  }
});

test("missionTabSensitive blocks a one-time code split into one-digit boxes", () => {
  const boxes = Array.from({length: 6}, () => node("input", {type: "text", inputmode: "numeric", maxlength: "1"}));
  assert.equal(scanPage([node("div", {}, boxes)]).sensitive, true, "six maxlength=1 boxes");
  assert.equal(scanPage([node("input", {type: "text", maxlength: "1"})]).sensitive, true, "one box, no inputmode");
  assert.equal(scanPage([node("input", {type: "tel", maxlength: "6"})]).sensitive, true, "a six-digit tel box");
  assert.equal(scanPage([node("input", {type: "text", pattern: "\\d*", maxlength: "8"})]).sensitive, true, "a digit pattern");
  assert.equal(scanPage([node("input", {type: "text", maxlength: "80", name: "title"})]).sensitive, false, "a long text box");
});

test("missionTabSensitive blocks recovery codes shown as page text, a code block or a read-only box", () => {
  const list = codes => node("ul", {}, codes.map(code => node("li", {}, [], {text: code})));
  assert.equal(scanPage([node("h2", {}, [], {text: "Recovery codes"}), list(["a1b2c-3d4e5", "f6g7h-8i9j0"])]).sensitive, true);
  for (const heading of ["Save your backup codes", "Scratch token", "Your recovery key", "Secret Recovery Phrase", "Setup key",
                         "복구 코드를 저장하세요", "백업 코드", "일회용 코드"]) {
    assert.equal(scanPage([node("h2", {}, [], {text: heading})]).sensitive, true, heading);
  }
  assert.equal(scanPage([node("h2", {}, [], {text: "Recovery codes"}, )], {depth: 1}).sensitive, true, "inside a child frame");
  assert.equal(scanPage([node("x-codes", {}, [], {closed: true, shadow: [node("p", {}, [], {text: "Backup codes"})]})]).sensitive, true);
  assert.equal(scanPage([node("pre", {}, [], {text: "3c8a9f2b1d4e5f60\n9a8b7c6d5e4f3a21\n1234 5678"})]).sensitive, true, "a pre block");
  assert.equal(scanPage([node("code", {}, [], {text: "a1b2c-3d4e5\nf6g7h-8i9j0"})]).sensitive, true, "a code block");
  assert.equal(scanPage([node("textarea", {name: "x"}, [], {readOnly: true, value: "a1b2c-3d4e5\nf6g7h-8i9j0"})]).sensitive, true, "a read-only text area");
  assert.equal(scanPage([node("input", {type: "text", name: "x"}, [], {readOnly: true, value: "JBSWY3DPEHPK3PXP2"})]).sensitive, true, "a read-only TOTP secret");
  assert.equal(scanPage([node("pre", {}, [], {text: "npm install\nnpm test"})]).sensitive, false, "a shell snippet");
  assert.equal(scanPage([node("p", {}, [], {text: "Read the docs about passwords."})]).sensitive, false, "prose");
  assert.equal(scanPage([node("h2", {}, [], {text: "Recovery codes", rects: 0})]).sensitive, false, "hidden text is not shown");
  assert.equal(scanPage([node("input", {type: "text", name: "x"}, [], {value: "hello"})]).sensitive, false, "a plain typed value");
});

test("missionTabSensitive's watcher marks recovery codes added between watch and check", () => {
  const observers = [];
  globalThis.MutationObserver = class {
    constructor(callback) { this.callback = callback; this.pending = []; observers.push(this); }
    observe() {}
    disconnect() {}
    takeRecords() { const records = this.pending; this.pending = []; return records; }
  };
  try {
    const page = [node("main", {}, [node("p", {}, [], {text: "Settings"})])];
    const check = (records, token) => {
      observers.at(-1).pending.push(...records);
      return scanPage(page, {options: {check: token}}).changed;
    };
    scanPage(page, {options: {watch: "a"}});
    assert.equal(check([{type: "childList", addedNodes: [node("div", {}, [], {text: "Recovery codes"})]}], "a"), true, "a codes heading added");
    scanPage(page, {options: {watch: "b"}});
    assert.equal(check([{type: "childList", addedNodes: [{nodeType: 3, textContent: "a1b2c-3d4e5\nf6g7h-8i9j0"}]}], "b"), true, "code lines added");
    scanPage(page, {options: {watch: "c"}});
    assert.equal(check([{type: "characterData", target: {nodeType: 3, textContent: "백업 코드"}}], "c"), true, "text changed to name codes");
    scanPage(page, {options: {watch: "d"}});
    assert.equal(check([{type: "characterData", target: {nodeType: 3, textContent: "12:31"}}], "d"), false, "a clock tick does not count");
    scanPage(page, {options: {watch: "e"}});
    assert.equal(check([{type: "childList", addedNodes: [node("textarea", {})]}], "e"), true, "a text area added");
    scanPage([...page, node("h2", {}, [], {text: "Recovery codes", rects: 0})], {options: {watch: "f"}});
    assert.equal(check([{type: "attributes", target: node("div")}], "f"), true, "hidden codes text arms every attribute change");
  } finally { delete globalThis.MutationObserver; delete globalThis.__darvisMissionShot; }
});

test("missionTabSensitive's watcher marks a field or frame added between watch and check", () => {
  const observers = [];
  globalThis.MutationObserver = class {
    constructor(callback) { this.callback = callback; this.pending = []; this.roots = []; observers.push(this); }
    observe(target) { this.roots.push(target); }
    disconnect() { this.roots = []; }
    takeRecords() { const records = this.pending; this.pending = []; return records; }
  };
  try {
    const page = [node("main", {}, [node("p")]), node("x-a", {}, [], {shadow: [node("span")], closed: true})];
    const armed = scanPage(page, {options: {watch: "t1"}});
    assert.equal("changed" in armed, false);
    assert.equal(observers.at(-1).roots.length, 2, "the document and the closed shadow root are both watched");
    globalThis.document = root(page);
    const check = (records, token = "t1") => {
      observers.at(-1)?.pending.push(...records);
      return scanPage(page, {options: {check: token}}).changed;
    };
    assert.equal(check([]), false, "nothing changed");
    scanPage(page, {options: {watch: "t2"}});
    assert.equal(check([{type: "childList", addedNodes: [node("div", {}, [node("input", {type: "text"})])]}], "t2"), true, "a field was added");
    scanPage(page, {options: {watch: "t3"}});
    assert.equal(check([{type: "childList", addedNodes: [node("x-login", {}, [], {shadow: [node("span")], closed: true})]}], "t3"), true, "a shadow host was added");
    scanPage(page, {options: {watch: "t4"}});
    assert.equal(check([{type: "attributes", target: node("input", {type: "text"})}], "t4"), true, "a field's type changed");
    scanPage(page, {options: {watch: "t5"}});
    assert.equal(check([{type: "attributes", target: node("div")}, {type: "childList", addedNodes: [node("p")]}], "t5"), false, "other page changes do not count");
    assert.equal(check([], "t6"), true, "no watcher armed for this token (a new document)");
    scanPage([...page, node("input", {type: "password"}, [], {rects: 0})], {options: {watch: "t7"}});
    assert.equal(check([{type: "attributes", target: node("div")}], "t7"), true, "with a hidden marked field, any attribute change counts");
  } finally { delete globalThis.MutationObserver; delete globalThis.__darvisMissionShot; }
});

test("missionTabSensitive blocks a regenerated key in a success flash in Japanese, Chinese and German", () => {
  const flash = (text, attrs = {class: "ui positive message flash-success"}) => [node("div", attrs, [node("p", {}, [], {text})])];
  for (const text of ["スクラッチトークンを再生成しました。新しいトークンは 4a7b9c2d1e です。大切に保管してください。",
                      "您的临时令牌已重新生成：k3m9q2x7wz。请妥善保存。",
                      "Ihr neues Rubbel-Token lautet: Q7ZK2M9XPA. Bitte sicher aufbewahren.",
                      "新しいキー：ABCDEFGHJK", "Votre nouveau jeton : 482913", "Su nuevo código es 483 921"]) {
    assert.equal(scanPage(flash(text)).sensitive, true, text);
  }
  for (const attrs of [{role: "alert"}, {role: "status"}, {"aria-live": "polite"}, {class: "toast"}, {id: "flash"}]) {
    assert.equal(scanPage(flash("新しいコード: 9x8y7z6w", attrs)).sensitive, true, JSON.stringify(attrs));
  }
  assert.equal(scanPage(flash("4a7b9c2d1e", {class: "flash-success"}), {depth: 1}).sensitive, true, "inside a child frame");
  assert.equal(scanPage([node("x-toast", {}, [], {closed: true, shadow: flash("トークン: 4a7b9c2d1e")})]).sensitive, true, "in a closed shadow root");
  for (const text of ["設定を保存しました。", "Settings saved.", "Einstellungen gespeichert.", "已保存"]) {
    assert.equal(scanPage(flash(text)).sensitive, false, text);
  }
});

test("missionTabSensitive blocks code shapes anywhere on screen, in any language", () => {
  const page = text => [node("main", {}, [node("p", {}, [], {text})])];
  for (const text of ["回復キー: ABCD-1234-EFGH-5678-JKLM-9012-NPQR", "复原码 a1b2c-3d4e5 f6g7h-8i9j0", "Schlüssel: JBSWY3DPEHPK3PXP",
                      "JBSW Y3DP EHPK 3PXP", "gh" + "p_A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8", "github" + "_pat_11ABCDEFG0123456789_abcdefghij",
                      "gl" + "pat-xxxxXXXX1234yyyyZZZZ", "AK" + "IAIOSFODNN7EXAMPLE", "Tok" + "en: x9Fq2LmP8vR4" + "tY7wK1zB",
                      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGg4 alex@studio", "-----BEGIN OPENSSH PRIVATE KEY-----"]) {
    assert.equal(scanPage(page(text)).sensitive, true, text);
  }
  const list = codes => node("ul", {}, codes.map(code => node("li", {}, [], {text: code})));
  assert.equal(scanPage([list(["3c8a9f2b1d4e5f60", "9a8b7c6d5e4f3a21", "0f1e2d3c4b5a6978"])]).sensitive, true, "hex list");
  assert.equal(scanPage([list(["1234 5678", "8765 4321"])]).sensitive, true, "digit pairs list");
  assert.equal(scanPage([node("code", {}, [], {text: "4a7b9c2d1e"})]).sensitive, true, "a code element");
  assert.equal(scanPage([node("span", {class: "recovery-key"}, [], {text: "k3m9q2x7wz"})]).sensitive, true, "a recovery-key class");
  const hidden = scanPage([node("div", {}, [], {text: "ABCD-1234-EFGH-5678", rects: 0})], {options: {}});
  assert.equal(hidden.sensitive, false);
  for (const text of ["Merged 3 commits into main on 2026-12-03.", "Call 010-1234-5678 or +1 415 555 0100.",
                      "Request 123e4567-e89b-12d3-a456-426614174000 failed.", "commit 94a81a2a3f0c9e1d7b6a5f4e3d2c1b0a9f8e7d6c",
                      "Version 1.2.3 released", "사용 가이드를 읽어 보세요.", "設定ページへようこそ", "Since 2020 this year"]) {
    assert.equal(scanPage(page(text)).sensitive, false, text);
  }
  assert.equal(scanPage([list(["Home", "Docs", "Blog"])]).sensitive, false, "a nav list");
});

test("missionTabSensitive blocks an otpauth link and a 2FA setup QR image", () => {
  assert.equal(scanPage([node("a", {href: "otpauth://totp/Gitea:alex?secret=JBSWY3DPEHPK3PXP&issuer=Gitea"}, [], {text: "アプリで開く"})]).sensitive, true, "otpauth href");
  assert.equal(scanPage([node("div", {"data-uri": "otpauth://totp/x?secret=abc"})]).sensitive, true, "otpauth in a data attribute");
  assert.equal(scanPage([node("p", {}, [], {text: "otpauth://totp/GitHub:alex?secret=abc"})]).sensitive, true, "otpauth as text");
  const qr = {width: 200, height: 200};
  assert.equal(scanPage([node("img", {src: "data:image/png;base64,iVBORw0KGgo"}, [], {box: qr})]).sensitive, true, "square inline image");
  assert.equal(scanPage([node("img", {src: "blob:https://example.com/1"}, [], {box: qr})]).sensitive, true, "square blob image");
  assert.equal(scanPage([node("div", {class: "qrcode"}, [node("img", {src: "/x.png"})])]).sensitive, true, "a qrcode class");
  assert.equal(scanPage([node("img", {src: "/two_factor/qr.png", alt: ""})]).sensitive, true, "a qr address");
  assert.equal(scanPage([node("img", {alt: "QRコード", src: "/x.png"})]).sensitive, true, "a Japanese alt");
  assert.equal(scanPage([node("canvas", {}, [], {box: {width: 180, height: 180}})]).sensitive, true, "a square canvas");
  const svgParts = Array.from({length: 60}, () => node("rect"));
  assert.equal(scanPage([node("svg", {}, svgParts, {box: {width: 160, height: 160}})]).sensitive, true, "a dense square svg");
  assert.equal(scanPage([node("img", {src: "data:image/png;base64,iVBOR"}, [], {box: qr, rects: 0})]).sensitive, false, "a hidden QR is not shown");
  assert.equal(scanPage([node("img", {src: "data:image/svg+xml;base64,PHN2Zz4="}, [], {box: {width: 16, height: 16}})]).sensitive, false);
  assert.equal(scanPage([node("canvas", {}, [], {box: {width: 600, height: 300}})]).sensitive, false);
  assert.equal(scanPage([node("svg", {}, [node("path", {d: "M0 0L1 1"})], {box: {width: 24, height: 24}})]).sensitive, false);
  assert.equal(scanPage([node("img", {src: "https://example.com/photo.jpg", alt: "A cat"}, [], {box: qr})]).sensitive, false);
});

test("missionTabSensitive blocks an API-token creation page (GitHub PAT style) and an SSH key page", () => {
  const pat = [node("div", {class: "Box"}, [node("p", {}, [], {text: "Make sure to copy your token now."}),
    node("code", {id: "new-oauth-token"}, [], {text: "gh" + "p_R4nd0mT0k3nV4lu3S7r1ngX9y8Z7w6V5u"})])];
  assert.equal(scanPage(pat, {url: "https://git.example.com/home"}).sensitive, true, "a PAT shown after creation");
  assert.equal(scanPage([node("input", {type: "text", readonly: ""}, [], {readOnly: true, value: "a8F3kL9mQ2xZ7vB1nC4d"})]).sensitive, true, "a token in a read-only box");
  assert.equal(scanPage([node("input", {type: "text", name: "x"}, [], {value: "gh" + "p_A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"})]).sensitive, true, "a token in any box");
  for (const url of ["https://github.com/settings/tokens", "https://git.example.com/user/settings/applications",
                     "https://github.com/settings/ssh/new", "https://github.com/settings/keys", "https://gitea.example.com/user/settings/keys",
                     "https://console.example.com/iam/api-keys", "https://platform.example.com/account/api_keys",
                     "https://gitea.example.com/user/settings/security", "https://example.com/settings/two_factor",
                     "https://accounts.google.com/signin/v2/challenge/totp", "https://account.live.com/proofs/manage"]) {
    assert.equal(scanPage([node("p", {}, [], {text: "Welcome"})], {url}).sensitive, true, url);
    assert.equal(missionUrlSensitive(url), true, url);
  }
  assert.equal(scanPage([node("pre", {}, [], {text: "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC7 alex@mac"})], {url: "https://example.com/x"}).sensitive, true);
  for (const url of ["https://github.com/example-org/darvis/pull/753", "https://example.com/docs/getting-started",
                     "https://news.example.com/2026/12/03/story", "https://www.google.com/search?q=weather"]) {
    assert.equal(missionUrlSensitive(url), false, url);
    assert.equal(scanPage([node("p", {}, [], {text: "Welcome"})], {url}).sensitive, false, url);
  }
});

test("missionTabSensitive's watcher marks a flash code, a QR image or an otpauth link added between watch and check", () => {
  const observers = [];
  globalThis.MutationObserver = class {
    constructor(callback) { this.callback = callback; this.pending = []; observers.push(this); }
    observe() {}
    disconnect() {}
    takeRecords() { const records = this.pending; this.pending = []; return records; }
  };
  try {
    const flashBox = node("div", {class: "flash-success"});
    const page = [node("main", {}, [flashBox])];
    const check = (records, token) => {
      observers.at(-1).pending.push(...records);
      return scanPage(page, {options: {check: token}}).changed;
    };
    scanPage(page, {options: {watch: "a"}});
    assert.equal(check([{type: "childList", target: flashBox, addedNodes: [{nodeType: 3, textContent: "新しいトークン 4a7b9c2d1e", parentNode: flashBox}]}], "a"), true, "a flash code");
    scanPage(page, {options: {watch: "b"}});
    assert.equal(check([{type: "childList", target: page[0], addedNodes: [node("img", {src: "data:image/png;base64,x"}, [], {box: {width: 200, height: 200}})]}], "b"), true, "a QR image");
    scanPage(page, {options: {watch: "c"}});
    assert.equal(check([{type: "childList", target: page[0], addedNodes: [node("a", {href: "otpauth://totp/x?secret=y"})]}], "c"), true, "an otpauth link");
    scanPage(page, {options: {watch: "d"}});
    assert.equal(check([{type: "characterData", target: {nodeType: 3, textContent: "AB12-CD34-EF56", parentNode: page[0]}}], "d"), true, "code text");
    scanPage(page, {options: {watch: "e"}});
    assert.equal(check([{type: "childList", target: flashBox, addedNodes: [{nodeType: 3, textContent: "保存しました", parentNode: flashBox}]}], "e"), false, "a plain flash");
  } finally { delete globalThis.MutationObserver; delete globalThis.__darvisMissionShot; }
});
