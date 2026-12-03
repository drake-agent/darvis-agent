import test from "node:test";
import assert from "node:assert/strict";

const POPUP = "chrome-extension://fixture/popup.html";
const PAGE = "https://example.com/article";
let loads = 0;

async function loadBackground({missionAllowed = false} = {}) {
  const calls = {connect: 0, storageSet: []};
  let listener;
  globalThis.chrome = {
    tabs: {
      query: async () => [{id: 7, windowId: 1, url: PAGE, title: "Article", incognito: false}],
      get: async id => ({id, windowId: 1, url: PAGE, title: "Article", incognito: false}),
      onRemoved: {addListener: () => {}}, onUpdated: {addListener: () => {}}, onDetached: {addListener: () => {}},
    },
    scripting: {executeScript: async () => []},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {
      local: {get: async () => ({missionAllowed}), set: async value => { calls.storageSet.push(value); }},
      onChanged: {addListener: () => {}},
    },
    runtime: {
      id: "fixture", getURL: path => `chrome-extension://fixture/${path}`,
      onStartup: {addListener: () => {}}, onInstalled: {addListener: () => {}},
      onMessage: {addListener: value => { listener = value; }},
      connectNative: name => {
        assert.equal(name, "app.darvis.chrome");
        calls.connect++;
        return {onMessage: {addListener: () => {}}, onDisconnect: {addListener: () => {}}, disconnect: () => {}, postMessage: () => {}};
      },
    },
  };
  await import(`./background.js?sender-case=${++loads}`);
  const fromPage = async message => {
    const replies = [];
    const keepsChannel = listener(message, {id: "fixture", url: PAGE, frameId: 0, tab: {id: 7, windowId: 1}}, value => replies.push(value));
    await new Promise(resolve => setTimeout(resolve, 20));
    return {keepsChannel, replies};
  };
  const fromPopup = message => new Promise(resolve => listener(message, {id: "fixture", url: POPUP}, resolve));
  return {calls, fromPage, fromPopup};
}

function assertRefused(name, result) {
  assert.equal(result.keepsChannel, false, `${name} from a page must not keep the reply channel open`);
  assert.deepEqual(result.replies, [], `${name} from a page must get no reply`);
}

test("connect from a web page sender grants no tab and opens no native link", async () => {
  const {calls, fromPage, fromPopup} = await loadBackground();
  assertRefused("connect", await fromPage({type: "connect"}));
  assert.equal(calls.connect, 0, "connect from a page must not open the native link");
  assert.deepEqual(calls.storageSet, [], "connect from a page must not write storage");
  const status = await fromPopup({type: "status"});
  assert.equal(status.tab, false, "connect from a page must not grant the tab");
  assert.equal(status.active, false);
  assert.equal(status.connected, false);
  const granted = await fromPopup({type: "connect"});
  assert.equal(granted.tab, true);
  assert.equal(calls.connect, 1);
});

test("wake from a web page sender opens no native link, even with missions on", async () => {
  const {calls, fromPage, fromPopup} = await loadBackground({missionAllowed: true});
  assertRefused("wake", await fromPage({type: "wake"}));
  assert.equal(calls.connect, 0, "wake from a page must not open the native link");
  assert.deepEqual(calls.storageSet, [], "wake from a page must not write storage");
  const woken = await fromPopup({type: "wake"});
  assert.equal(woken.missionAllowed, true);
  assert.equal(woken.active, true);
  assert.equal(calls.connect, 1);
});

test("mission {allowed: true} from a web page sender changes no stored switch and opens no native link", async () => {
  const {calls, fromPage, fromPopup} = await loadBackground();
  assertRefused("mission", await fromPage({type: "mission", allowed: true}));
  assert.deepEqual(calls.storageSet, [], "mission from a page must not change the stored switch");
  assert.equal(calls.connect, 0, "mission from a page must not open the native link");
  const status = await fromPopup({type: "status"});
  assert.equal(status.missionAllowed, false, "mission from a page must not turn missions on");
  assert.equal(status.tab, false);
  const switched = await fromPopup({type: "mission", allowed: true});
  assert.equal(switched.missionAllowed, true);
  assert.deepEqual(calls.storageSet, [{missionAllowed: true}]);
  assert.equal(calls.connect, 1);
});
