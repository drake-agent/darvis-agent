import test from "node:test";
import assert from "node:assert/strict";

const UPDATED = "Darvis가 업데이트됐어요. chrome://extensions에서 Darvis 확장의 새로고침(↻)을 눌러 주세요.";
const UNREACHABLE = "연결 상태를 확인하지 못했어요. 확장을 다시 열어 주세요.";
let loads = 0;
const flush = () => new Promise(resolve => setImmediate(resolve));

function element(id) {
  const listeners = {};
  const classes = new Set();
  return {
    id, textContent: "", disabled: false, checked: false,
    classList: {toggle: (name, on) => { if (on) classes.add(name); else classes.delete(name); }, contains: name => classes.has(name)},
    addEventListener: (type, fn) => { listeners[type] = fn; },
    fire: type => listeners[type](),
  };
}

async function openPopup(answer) {
  const page = Object.fromEntries(["title", "status", "indicator", "link", "connect", "disconnect", "mission"].map(id => [id, element(id)]));
  page.disconnect.disabled = true;
  const sent = [];
  let poll = null;
  globalThis.document = {querySelector: selector => page[selector.slice(1)]};
  globalThis.chrome = {runtime: {sendMessage: async message => { sent.push(message); return answer(message); }}};
  const realSetInterval = globalThis.setInterval;
  globalThis.setInterval = (fn, ms) => { assert.equal(ms, 750); poll = fn; return 0; };
  try { await import(`./popup.js?popup-case=${++loads}`); } finally { globalThis.setInterval = realSetInterval; }
  await flush();
  return {page, sent, poll: async () => { poll(); await flush(); }};
}

const state = extra => ({connected: false, title: "", detail: "읽을 탭에서 연결해 주세요.", tab: false, active: false, missionAllowed: false, ...extra});

test("opening the popup wakes the Mac link once and shows the idle state", async () => {
  const {page, sent} = await openPopup(() => state());
  assert.deepEqual(sent, [{type: "wake"}]);
  assert.equal(page.link.textContent, "Mac 꺼짐");
  assert.equal(page.indicator.classList.contains("on"), false);
  assert.equal(page.status.textContent, "읽을 탭에서 연결해 주세요.");
  assert.equal(page.connect.textContent, "이 탭 연결하기");
  assert.equal(page.disconnect.disabled, true, "nothing to stop");
  assert.equal(page.mission.checked, false);
});

test("a connected, granted tab: Mac 연결됨, the button offers to reconnect this tab and 연결 끊기 is enabled", async () => {
  const {page} = await openPopup(() => state({connected: true, tab: true, active: true, title: "Article", detail: "준비됐어요"}));
  assert.equal(page.link.textContent, "Mac 연결됨");
  assert.equal(page.indicator.classList.contains("on"), true);
  assert.equal(page.title.textContent, "Article");
  assert.equal(page.connect.textContent, "이 탭으로 다시 연결");
  assert.equal(page.disconnect.disabled, false);
});

test("a link that is still opening can be stopped: 연결 끊기 is enabled before the Mac answers", async () => {
  const {page} = await openPopup(() => state({connected: false, tab: false, active: true, detail: "Mac에 연결하고 있어요…"}));
  assert.equal(page.link.textContent, "Mac 꺼짐");
  assert.equal(page.connect.textContent, "이 탭 연결하기");
  assert.equal(page.disconnect.disabled, false);
});

test("a background from before an app update (no `active`) asks for an extension reload and still allows stopping", async () => {
  for (const [connected, tab] of [[true, false], [false, true]]) {
    const old = {connected, title: "Article", detail: "준비됐어요", tab, missionAllowed: false};
    const {page} = await openPopup(() => old);
    assert.equal(page.status.textContent, UPDATED);
    assert.equal(page.disconnect.disabled, false, `connected: ${connected}, tab: ${tab}`);
  }
  const idle = await openPopup(() => ({connected: false, title: "", detail: "x", tab: false}));
  assert.equal(idle.page.status.textContent, UPDATED);
  assert.equal(idle.page.disconnect.disabled, true, "an old background with nothing to stop keeps 연결 끊기 off");
});

test("a background that does not answer: the popup says to reopen the extension", async () => {
  const {page} = await openPopup(() => { throw new Error("Could not establish connection. Receiving end does not exist."); });
  assert.equal(page.status.textContent, UNREACHABLE);
});

test("the two buttons send connect and disconnect; 연결하기 is disabled while connecting", async () => {
  let finishConnect;
  const {page, sent} = await openPopup(message => message.type === "connect"
    ? new Promise(resolve => { finishConnect = () => resolve(state({connected: true, tab: true, active: true})); })
    : state());
  const clicking = page.connect.fire("click");
  await flush();
  assert.equal(page.connect.disabled, true, "no second connect while one is pending");
  finishConnect();
  await clicking;
  assert.equal(page.connect.disabled, false);
  assert.equal(page.connect.textContent, "이 탭으로 다시 연결");
  await page.disconnect.fire("click");
  assert.deepEqual(sent.map(message => message.type), ["wake", "connect", "disconnect"]);
});

test("the mission switch sends its new value and a status poll during the change does not flip it back", async () => {
  let allowed = false, finishMission;
  const {page, sent, poll} = await openPopup(message => {
    if (message.type === "mission") return new Promise(resolve => { finishMission = () => { allowed = message.allowed; resolve(state({missionAllowed: allowed, active: true})); }; });
    return state({missionAllowed: allowed});
  });
  page.mission.checked = true;
  const changing = page.mission.fire("change");
  await flush();
  assert.deepEqual(sent.at(-1), {type: "mission", allowed: true});
  assert.equal(page.mission.disabled, true, "the switch is locked while the change is saved");
  await poll();
  assert.equal(page.mission.checked, true, "an older status (still off) must not uncheck the switch mid-change");
  finishMission();
  await changing;
  assert.equal(page.mission.disabled, false);
  assert.equal(page.mission.checked, true);
  allowed = false;
  await poll();
  assert.equal(page.mission.checked, false, "after the change, the poll shows the stored value again");
});
