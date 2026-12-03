import test from "node:test";
import assert from "node:assert/strict";

test("selected-tab grant, document changes, permission failure and disconnect", async () => {
  let messageListener, nativeListener, disconnectListener, removedListener, updatedListener;
  let tab = {id: 7, url: "https://example.com/article", title: "Article", incognito: false};
  let captureCount = 0, scriptFailure = false, changedDocument = false, switchDuringRead = false, switchDuringCheck = false;
  let apiCalls = 0;
  globalThis.chrome = {
    tabs: {
      query: async () => [tab],
      onRemoved: {addListener: value => { removedListener = value; }},
      onUpdated: {addListener: value => { updatedListener = value; }},
    },
    scripting: {executeScript: async () => {
      if (scriptFailure) throw new Error("activeTab revoked");
      apiCalls++;
      if (++captureCount % 2 === 1) {
        if (switchDuringRead) tab = {...tab, id: 8};
        return [{frameId: 0, documentId: "document-a", result: {title: "Article", url: "https://example.com/article", text: "Visible text", capturedAt: Date.now(), truncated: false}}];
      }
      if (switchDuringCheck) tab = {...tab, id: 8};
      return [{frameId: 0, documentId: changedDocument ? "document-b" : "document-a", result: "https://example.com/article"}];
    }},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({})}, onChanged: {addListener: () => {}}},
    runtime: {
      id: "fixture", getURL: path => `chrome-extension://fixture/${path}`,
      onStartup: {addListener: () => {}}, onInstalled: {addListener: () => {}},
      onMessage: {addListener: value => { messageListener = value; }},
      connectNative: name => {
        assert.equal(name, "app.darvis.chrome");
        return {onMessage: {addListener: value => { nativeListener = value; }}, onDisconnect: {addListener: value => { disconnectListener = value; }}, disconnect: () => {}, postMessage: () => {}};
      },
    },
  };
  const {readCurrentTab} = await import("./background.js");
  const send = type => new Promise(resolve => messageListener({type}, {id: "fixture", url: "chrome-extension://fixture/popup.html"}, resolve));
  assert.deepEqual(await readCurrentTab(), {error: "not_connected"});
  await send("connect");
  await nativeListener({event: "ready"});
  assert.equal((await send("status")).connected, true);
  assert.equal((await readCurrentTab()).text, "Visible text");
  tab = {...tab, id: 8};
  const before = apiCalls;
  assert.deepEqual(await readCurrentTab(), {error: "wrong_tab"});
  assert.equal(apiCalls, before);
  tab = {...tab, id: 7};
  changedDocument = true;
  assert.deepEqual(await readCurrentTab(), {error: "changed"});
  changedDocument = false; scriptFailure = true;
  assert.deepEqual(await readCurrentTab(), {error: "permission"});
  scriptFailure = false; switchDuringRead = true;
  assert.deepEqual(await readCurrentTab(), {error: "changed"});
  switchDuringRead = false; tab = {...tab, id: 7}; captureCount = 0; switchDuringCheck = true;
  assert.deepEqual(await readCurrentTab(), {error: "changed"});
  switchDuringCheck = false; tab = {...tab, id: 7};
  updatedListener(7, {url: "https://example.org"});
  assert.deepEqual(await readCurrentTab(), {error: "not_connected"});
  await send("connect");
  removedListener(7);
  assert.deepEqual(await readCurrentTab(), {error: "not_connected"});
  await send("connect");
  disconnectListener();
  assert.equal((await send("status")).connected, false);
  tab = {...tab, id: 7, url: "https://example.com/article"};
  const opening = await send("connect");
  assert.equal(opening.connected, false);
  assert.equal(opening.active, true);
  const stopped = await send("disconnect");
  assert.equal(stopped.active, false);
  assert.equal(stopped.tab, false);
  await send("connect");
  await nativeListener({event: "ready"});
  const ready = await send("status");
  assert.equal(ready.connected && ready.tab && ready.active, true);
  assert.equal((await send("disconnect")).tab, false);
  tab = {...tab, incognito: true};
  assert.equal((await send("connect")).connected, false);
  console.log("DARVIS_CHROME_EXTENSION_OK");
});

test("form check while another tab is active: plain wrong_tab while the form's page stays, changed once it navigated", async () => {
  let receive, native, update;
  const formTab = {id: 7, url: "https://login.example.com/signin", incognito: false};
  let active = formTab;
  const calls = [];
  globalThis.chrome = {
    tabs: {query: async () => [active], onRemoved: {addListener: () => {}}, onUpdated: {addListener: fn => { update = fn; }}},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({})}, onChanged: {addListener: () => {}}},
    runtime: {id: "test", getURL: p => "chrome-extension://test/" + p, onMessage: {addListener: fn => { receive = fn; }},
      onStartup: {addListener: () => {}}, onInstalled: {addListener: () => {}},
      connectNative: () => ({onMessage: {addListener: fn => { native = fn; }}, onDisconnect: {addListener: () => {}}, disconnect: () => {}, postMessage: () => {}})},
    scripting: {executeScript: async request => {
      calls.push(request);
      const token = "eeeeeeee-0000-4000-8000-000000000000";
      return [{frameId: 0, documentId: "doc-a", result: request.args[0].operation === "formList"
        ? {token, origin: "https://login.example.com", url: formTab.url, title: "Login", capturedAt: Date.now(), fields: [{id: 0, role: "password", label: "비밀번호"}]}
        : {fields: [{id: 0, filled: false, changed: false}]}}];
    }},
  };
  const {secureFormCurrentTab: run} = await import("./background.js?form-other-tab");
  await new Promise(resolve => receive({type: "connect"}, {id: "test", url: "chrome-extension://test/popup.html"}, resolve));
  await native({event: "ready"});
  const listed = await run({operation: "formList"});
  assert.equal(listed.origin, "https://login.example.com");
  active = {id: 8, url: "https://news.example.org/", incognito: false};
  let count = calls.length;
  assert.deepEqual(await run({operation: "formStatus", token: listed.token}), {error: "wrong_tab"}, "same page, other tab active: keep waiting");
  update(7, {status: "loading"}, formTab);
  assert.deepEqual(await run({operation: "formStatus", token: listed.token}), {error: "changed"}, "the form's tab reloaded: page changed");
  active = formTab;
  const relisted = await run({operation: "formList"});
  active = {id: 8, url: "https://news.example.org/", incognito: false};
  count = calls.length;
  update(8, {status: "loading"}, active);
  assert.deepEqual(await run({operation: "formStatus", token: relisted.token}), {error: "wrong_tab"}, "another tab loading leaves the form alone");
  update(7, {url: "https://login.example.com/next"});
  assert.deepEqual(await run({operation: "formStatus", token: relisted.token}), {error: "changed"}, "the form's tab navigated: page changed");
  assert.deepEqual(await run({operation: "formFill", token: relisted.token, origin: relisted.origin, fields: [{id: 0, value: "x"}]}), {error: "changed"});
  assert.deepEqual(await run({operation: "formStatus", token: "other"}), {error: "changed"});
  assert.equal(calls.length, count, "nothing runs on any tab while another tab is active");
});

const FAILURE = "Mac 연결 프로그램을 확인해 주세요. 다른 Chrome 프로필에서 연결했다면 먼저 끊어 주세요.";

function bridgeChrome({url = "https://example.com/article", capture} = {}) {
  const connections = [];
  const fake = {connections, posted: [], receive: null};
  const tab = {id: 7, url, title: "Article", incognito: false};
  globalThis.chrome = {
    tabs: {query: async () => [tab], get: async () => tab, onRemoved: {addListener: () => {}}, onUpdated: {addListener: () => {}}},
    scripting: {executeScript: async request => request.func.name === "capturePage"
      ? [{frameId: 0, documentId: "document-a", result: capture ?? {title: "Article", url, text: "Visible text", capturedAt: Date.now(), truncated: false}}]
      : [{frameId: 0, documentId: "document-a", result: url}]},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({})}, onChanged: {addListener: () => {}}},
    runtime: {
      id: "fixture", getURL: path => `chrome-extension://fixture/${path}`,
      onStartup: {addListener: () => {}}, onInstalled: {addListener: () => {}},
      onMessage: {addListener: value => { fake.receive = value; }},
      connectNative: () => {
        const connection = {disconnect: () => {}, postMessage: message => fake.posted.push(message)};
        connection.onMessage = {addListener: value => { connection.native = value; }};
        connection.onDisconnect = {addListener: value => { connection.exit = value; }};
        connections.push(connection);
        return connection;
      },
    },
  };
  fake.send = type => new Promise(resolve => fake.receive({type}, {id: "fixture", url: "chrome-extension://fixture/popup.html"}, resolve));
  fake.last = () => connections.at(-1);
  return fake;
}

test("a tab read too big for one bridge frame is posted within the limit, with its request id", async () => {
  const url = "https://example.com/article?q=" + "a".repeat(260000);
  const fake = bridgeChrome({url});
  await import("./background.js?oversize-read");
  await fake.send("connect");
  await fake.last().native({event: "ready"});
  const id = "00000000-0000-4000-8000-000000000001";
  await fake.last().native({id, operation: "readCurrentTab"});
  const reply = fake.posted.at(-1);
  assert.equal(reply.id, id);
  assert.ok(new TextEncoder().encode(JSON.stringify(reply)).length <= 256000);
  assert.equal(reply.error, "restricted");
});

test("a granted tab survives bridge exits after `ready`; exits with no `ready` still disconnect; ready loops stay bounded", async () => {
  const fake = bridgeChrome();
  await import("./background.js?ready-exits");
  await fake.send("connect");
  await fake.last().native({event: "ready"});
  for (let exit = 1; exit <= 3; exit++) {
    await fake.last().exit();
    await fake.last().native({event: "ready"});
    const status = await fake.send("status");
    assert.equal(status.tab, true, `exit ${exit} after ready keeps the tab`);
    assert.equal(status.connected, true);
  }
  assert.equal(fake.connections.length, 4);

  await fake.send("disconnect");
  await fake.send("connect");
  await fake.last().exit();
  await fake.last().exit();
  await fake.last().exit();
  let status = await fake.send("status");
  assert.equal(status.tab, false);
  assert.equal(status.detail, FAILURE);

  await fake.send("connect");
  const before = fake.connections.length;
  for (let round = 0; round < 100 && (await fake.send("status")).tab; round++) {
    await fake.last().native({event: "ready"});
    await fake.last().exit();
  }
  const restarts = fake.connections.length - before;
  assert.ok(restarts >= 3 && restarts < 100, `restarted ${restarts} times`);
  status = await fake.send("status");
  assert.equal(status.tab, false);
  assert.equal(status.detail, FAILURE);
});
