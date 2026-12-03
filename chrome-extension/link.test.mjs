import test from "node:test";
import assert from "node:assert/strict";

const POPUP = "chrome-extension://fixture/popup.html";
const RECONNECTING = "Mac에 다시 연결하고 있어요…";
const LINK_FAILED = "Mac 연결 프로그램을 확인해 주세요. 다른 Chrome 프로필에서 연결했다면 먼저 끊어 주세요.";
const TAB_READY = "Darvis에 ‘크롬 현재 탭 읽어 줘’라고 요청하세요.";
const CAPTURED_AT = 1_700_000_000_000;
let loads = 0;
let sequence = 0;
const requestID = () => `00000000-0000-4000-8000-${String(++sequence).padStart(12, "0")}`;
const flush = () => new Promise(resolve => setImmediate(resolve));

async function loadBackground({url = "https://example.com/article", missionAllowed = false} = {}) {
  const fake = {
    tab: {id: 7, windowId: 1, url, title: "Article", incognito: false, status: "complete"},
    links: [], scripts: [], badge: "",
    holdCapture: null,
  };
  const on = {};
  const listen = name => ({addListener: fn => { on[name] = fn; }});
  globalThis.chrome = {
    tabs: {
      query: async () => [{...fake.tab}],
      get: async id => { if (id !== fake.tab.id) throw new Error(`No tab with id: ${id}.`); return {...fake.tab}; },
      onRemoved: listen("removed"), onUpdated: listen("updated"), onDetached: listen("detached"),
    },
    scripting: {executeScript: async request => {
      fake.scripts.push(request);
      if (request.target?.tabId !== fake.tab.id) throw new Error(`No tab with id: ${request.target?.tabId}.`);
      if (request.func.name === "capturePage") {
        const hold = fake.holdCapture;
        if (hold) { fake.holdCapture = null; await hold; }
        return [{frameId: 0, documentId: "doc", result: {title: "Article", url: fake.tab.url, text: `Text of ${fake.tab.url}`, capturedAt: CAPTURED_AT, truncated: false}}];
      }
      return [{frameId: 0, documentId: "doc", result: fake.tab.url}];
    }},
    action: {setBadgeText: ({text}) => { fake.badge = text; }, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({missionAllowed}), set: async () => {}}, onChanged: listen("storage")},
    runtime: {
      id: "fixture", getURL: path => `chrome-extension://fixture/${path}`,
      onStartup: listen("startup"), onInstalled: listen("installed"), onMessage: listen("message"),
      connectNative: name => {
        assert.equal(name, "app.darvis.chrome");
        const link = {posted: [], closed: false, onMessage: {addListener: fn => { link.receive = fn; }},
          onDisconnect: {addListener: fn => { link.drop = fn; }},
          disconnect() { link.closed = true; }, postMessage: message => link.posted.push(message)};
        fake.links.push(link);
        return link;
      },
    },
  };
  const background = await import(`./background.js?link-case=${++loads}`);
  const popup = message => new Promise(resolve => on.message(message, {id: "fixture", url: POPUP}, resolve));
  const lastLink = () => fake.links.at(-1);
  return {fake, on, popup, lastLink, background};
}

async function connectedTab(options) {
  const loaded = await loadBackground(options);
  await loaded.popup({type: "connect"});
  await loaded.lastLink().receive({event: "ready"});
  return loaded;
}

test("a Mac request with a malformed id or an unknown operation gets no reply and runs nothing on the page", async () => {
  const {fake, lastLink} = await connectedTab();
  const link = lastLink();
  for (const message of [
    {operation: "readCurrentTab", id: "1"},
    {operation: "readCurrentTab"},
    {operation: "readCurrentTab", id: 42},
    {operation: "eval", id: requestID()},
    {operation: "readCurrentTab", id: `${requestID()}-extra`},
  ]) await link.receive(message);
  assert.deepEqual(link.posted, [], "a refused request gets no reply");
  assert.equal(fake.scripts.length, 0, "a refused request runs no script on the tab");
  const id = requestID();
  await link.receive({operation: "readCurrentTab", id});
  assert.equal(link.posted.length, 1);
  assert.equal(link.posted[0].id, id);
  assert.equal(link.posted[0].text, "Text of https://example.com/article");
  assert.equal(link.posted[0].capturedAt, CAPTURED_AT);
  assert.deepEqual(fake.scripts.map(script => script.target.tabId), [7, 7], "capture and document check both run on the granted tab");
});

test("the link drops while the granted tab stays on its site: Darvis reconnects by itself and the tab stays granted", async () => {
  const {popup, fake, lastLink} = await connectedTab();
  assert.equal(fake.badge, "ON");
  await lastLink().drop();
  assert.equal(fake.links.length, 2, "one new link is opened");
  const waiting = await popup({type: "status"});
  assert.equal(waiting.connected, false);
  assert.equal(waiting.detail, RECONNECTING);
  assert.equal(waiting.tab, true, "the tab grant survives the drop");
  assert.equal(fake.badge, "", "no ON badge while the link is down");
  await lastLink().receive({event: "ready"});
  const ready = await popup({type: "status"});
  assert.equal(ready.connected, true);
  assert.equal(ready.detail, TAB_READY);
  assert.equal(fake.badge, "ON");
  const id = requestID();
  await lastLink().receive({operation: "readCurrentTab", id});
  assert.equal(lastLink().posted[0].text, "Text of https://example.com/article", "the granted tab reads over the new link");
});

test("the link drops after Chrome moved the granted tab to another site: no reconnect, the popup names the fix", async () => {
  const {popup, fake, lastLink} = await connectedTab();
  fake.tab = {...fake.tab, url: "https://other.example.org/"};
  await lastLink().drop();
  assert.equal(fake.links.length, 1, "no new link for a grant that no longer holds");
  const status = await popup({type: "status"});
  assert.deepEqual([status.connected, status.tab, status.active, status.detail], [false, false, false, LINK_FAILED]);
});

test("the link drops after the granted tab was closed in the background: no reconnect, the popup names the fix", async () => {
  const {popup, fake, lastLink} = await connectedTab();
  fake.tab = {...fake.tab, id: 99};
  await lastLink().drop();
  assert.equal(fake.links.length, 1);
  assert.equal((await popup({type: "status"})).detail, LINK_FAILED);
});

test("a granted tab whose Mac bridge never says ready: two reconnects, then Darvis stops and the popup names the fix", async () => {
  const {popup, fake, lastLink} = await loadBackground();
  await popup({type: "connect"});
  assert.equal(fake.links.length, 1);
  assert.equal((await popup({type: "status"})).tab, true, "the tab is granted before the first exit");
  await lastLink().drop();
  assert.equal(fake.links.length, 2, "first reconnect");
  await lastLink().drop();
  assert.equal(fake.links.length, 3, "second reconnect");
  await lastLink().drop();
  assert.equal(fake.links.length, 3, "no third reconnect");
  const status = await popup({type: "status"});
  assert.deepEqual([status.connected, status.tab, status.active, status.detail], [false, false, false, LINK_FAILED]);
  const again = await popup({type: "connect"});
  assert.equal(fake.links.length, 4);
  assert.equal(again.tab, true);
});

test("a read that finishes after its link dropped is never sent on the new link", async () => {
  const {fake, lastLink} = await connectedTab();
  const first = lastLink();
  let release;
  fake.holdCapture = new Promise(resolve => { release = resolve; });
  const reading = first.receive({operation: "readCurrentTab", id: requestID()});
  await flush();
  await first.drop();
  const second = lastLink();
  assert.notEqual(second, first);
  release();
  await reading;
  assert.deepEqual(first.posted, [], "the dropped link gets nothing");
  assert.deepEqual(second.posted, [], "the new link gets no stray answer");
});

test("a same-site page change keeps the grant; a move to another site releases it and says why", async () => {
  const {popup, fake, on, lastLink} = await connectedTab();
  fake.tab = {...fake.tab, url: "https://example.com/next"};
  on.updated(7, {url: fake.tab.url}, {...fake.tab});
  const same = await popup({type: "status"});
  assert.equal(same.tab, true);
  assert.equal(same.detail, TAB_READY);
  await lastLink().receive({operation: "readCurrentTab", id: requestID()});
  assert.equal(lastLink().posted.at(-1).text, "Text of https://example.com/next");
  fake.tab = {...fake.tab, url: "https://other.example.org/"};
  on.updated(7, {url: fake.tab.url}, {...fake.tab});
  const moved = await popup({type: "status"});
  assert.equal(moved.tab, false);
  assert.equal(moved.detail, "페이지가 다른 사이트로 바뀌었어요. 이 탭을 다시 연결해 주세요.");
  assert.equal(moved.active, false, "missions off: the link closes with the grant");
  assert.equal(lastLink().closed, true);
  assert.equal(fake.badge, "");
});

test("with missions on, losing the granted tab keeps the Mac link open", async () => {
  const {popup, on, lastLink} = await connectedTab({missionAllowed: true});
  on.removed(7);
  const status = await popup({type: "status"});
  assert.equal(status.tab, false);
  assert.equal(status.detail, "연결한 탭을 닫았어요.");
  assert.equal(status.active, true, "the link stays for missions");
  assert.equal(lastLink().closed, false);
  const id = requestID();
  await lastLink().receive({operation: "readCurrentTab", id});
  assert.deepEqual(lastLink().posted.at(-1), {error: "not_connected", id}, "reading needs a new grant");
});

test("closing the granted tab with missions off says so and closes the link", async () => {
  const {popup, on, lastLink} = await connectedTab();
  on.removed(7);
  const status = await popup({type: "status"});
  assert.deepEqual([status.tab, status.active, status.detail], [false, false, "연결한 탭을 닫았어요."]);
  assert.equal(lastLink().closed, true);
  const {popup: popup2, on: on2} = await connectedTab();
  on2.removed(8);
  assert.equal((await popup2({type: "status"})).tab, true);
});

test("connect from a page that is not a plain HTTPS page asks for one and opens no link", async () => {
  for (const url of ["http://example.com/", "chrome://settings/", "file:///Users/me/a.html", "https://me@example.com/", "https://me:secret@example.com/", "https://:secret@example.com/", "not a url"]) {
    const {popup, fake} = await loadBackground({url});
    const reply = await popup({type: "connect"});
    assert.equal(reply.detail, "일반 HTTPS 웹페이지에서 연결해 주세요.", url);
    assert.equal(reply.tab, false, url);
    assert.equal(fake.links.length, 0, `${url}: no native link`);
  }
});

test("connecting another tab while linked moves the grant to it over the same link", async () => {
  const {popup, fake, lastLink} = await connectedTab();
  fake.tab = {...fake.tab, id: 8, url: "https://news.example.org/today", title: ""};
  const moved = await popup({type: "connect"});
  assert.equal(fake.links.length, 1, "the open link is reused");
  assert.deepEqual([moved.connected, moved.tab, moved.title, moved.detail], [true, true, "news.example.org", TAB_READY]);
  await lastLink().receive({operation: "readCurrentTab", id: requestID()});
  assert.equal(lastLink().posted.at(-1).text, "Text of https://news.example.org/today");
  assert.deepEqual(fake.scripts.map(script => script.target.tabId), [8, 8], "capture and document check run on the newly granted tab");
  fake.tab = {...fake.tab, id: 7, url: "https://example.com/article"};
  const id = requestID();
  await lastLink().receive({operation: "readCurrentTab", id});
  assert.deepEqual(lastLink().posted.at(-1), {error: "wrong_tab", id}, "the first tab is no longer granted");
});
