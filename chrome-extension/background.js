import {capturePage} from "./capture.js";
import {interactWithPage, secureFormOnPage} from "./interact.js";
import {readMissionPage} from "./agent.js";
import {missionOverlay} from "./overlay.js";
import {ambientOnPage, buildAmbient, cleanPatterns, DEFAULT_MY_APPS} from "./ambient.js";
import {cleanPRLine, isPRFilesPage, prLineOnPage, PR_LINE_OPERATION} from "./prline.js";

const TAB_OPERATIONS = ["readCurrentTab", "snapshot", "click", "type"];
const FORM_OPERATIONS = ["formList", "formFill", "formFocus", "formStatus"];
const FORM_ROLES = ["username", "email", "password", "otp", "payment", "other"];
const FORM_ERRORS = ["changed", "restricted", "origin", "payment", "partial"];
const FORM_LIFETIME_MS = 10 * 60 * 1000;
const AGENT_OPERATIONS = ["agentStatus", "agentOpen", "agentRead", "agentScroll", "agentMark", "agentNote", "agentRelease", "agentWindow", "agentShot", "agentFront"];
const AGENT_DEADLINE_MS = 6000;
const AMBIENT_OPERATION = "ambientCurrent";
const LOAD_WAIT_MS = 5000;
const REPLY_LIMIT_BYTES = 200000;
const NATIVE_LIMIT_BYTES = 256000;
const HREF_CAPS = [1024, 256, 0];
const SHORT_LIMIT = 40;
const CONTROL_CHARACTERS = /[\u0000-\u001F\u007F-\u009F]/g;
const READY_RESTART_LIMIT = 10;
const TAB_READY_DETAIL = "Darvis에 ‘크롬 현재 탭 읽어 줘’라고 요청하세요.";
const IDLE_DETAIL = "읽을 탭에서 연결해 주세요.";

let port = null;
let approvedTab = null;
let interaction = null;
let secureForm = null;
let reconnectAttempts = 0;
let readyRestarts = 0;
let state = {connected: false, title: "", detail: IDLE_DETAIL};
let missionAllowed = false;
let missionGeneration = 0;
let mission = null;
let missionClosed = false;
let stopRequested = false;
let banner = {note: "", count: null, countLabel: ""};
let loadWaiter = null;

const settingsLoaded = chrome.storage.local.get({missionAllowed: false})
  .then(value => { missionAllowed = value.missionAllowed === true; }, () => {});

function view(extra = {}) {
  return {...state, tab: Boolean(approvedTab), active: Boolean(approvedTab || port), missionAllowed, ...extra};
}

function disconnect(detail = "연결을 끊었어요.") {
  const old = port;
  port = null; approvedTab = null; interaction = null; secureForm = null; reconnectAttempts = 0; readyRestarts = 0;
  state = {connected: false, title: "", detail};
  old?.disconnect();
  chrome.action.setBadgeText({text: ""});
}

function releaseTab(detail) {
  if (!missionAllowed) { disconnect(detail); return; }
  approvedTab = null; interaction = null; secureForm = null;
  state = {...state, title: "", detail};
  chrome.action.setBadgeText({text: ""});
}

function showTabReady() {
  state = {...state, connected: true, detail: TAB_READY_DETAIL};
  chrome.action.setBadgeText({text: "ON"});
  chrome.action.setBadgeBackgroundColor({color: "#22242E"});
}

async function currentTab() {
  const tabs = await chrome.tabs.query({active: true, lastFocusedWindow: true});
  return tabs[0];
}

function isReadable(tab) {
  if (!tab || tab.incognito || !Number.isInteger(tab.id)) return false;
  try { const url = new URL(tab.url); return url.protocol === "https:" && !url.username && !url.password; }
  catch { return false; }
}

export async function readCurrentTab() {
  const grant = approvedTab;
  if (!grant) return {error: "not_connected"};
  const tab = await currentTab();
  if (!tab || tab.id !== grant.id) return {error: "wrong_tab"};
  if (!isReadable(tab)) return {error: "restricted"};
  if (new URL(tab.url).origin !== grant.origin) return {error: "permission"};
  try {
    const results = await chrome.scripting.executeScript({target: {tabId: tab.id}, func: capturePage});
    const capture = results.find(result => result.frameId === 0);
    if (!capture?.result) return {error: "empty"};
    if (capture.result.error) return {error: capture.result.error};
    const after = await currentTab();
    if (grant !== approvedTab || after?.id !== tab.id || after.url !== capture.result.url) return {error: "changed"};
    const check = await chrome.scripting.executeScript({target: {tabId: tab.id}, func: () => location.href});
    const document = check.find(result => result.frameId === 0);
    if (!capture.documentId || document?.documentId !== capture.documentId || document.result !== capture.result.url) return {error: "changed"};
    const finalTab = await currentTab();
    if (grant !== approvedTab || finalTab?.id !== tab.id || finalTab.url !== capture.result.url) return {error: "changed"};
    return capture.result;
  } catch { return {error: "permission"}; }
}

async function grantStillValid(grant) {
  try {
    const tab = await chrome.tabs.get(grant.id);
    return isReadable(tab) && new URL(tab.url).origin === grant.origin;
  } catch { return false; }
}

function nativeReply(result, id) {
  const size = value => new TextEncoder().encode(JSON.stringify(value)).length;
  const reply = {...result, id};
  if (size(reply) <= NATIVE_LIMIT_BYTES) return reply;
  if (!result.error && Array.isArray(result.elements)) {
    for (const cap of HREF_CAPS) {
      const elements = result.elements.map(element =>
        typeof element?.href === "string" ? {...element, href: element.href.slice(0, cap)} : element);
      const shorter = {...reply, elements};
      if (size(shorter) <= NATIVE_LIMIT_BYTES) return shorter;
    }
    const shorter = {...reply, elements: shortenLabels(result.elements)};
    if (size(shorter) <= NATIVE_LIMIT_BYTES) return shorter;
  }
  return {error: "restricted", id};
}

function cut(text) {
  return text.slice(0, SHORT_LIMIT).replace(/[\uD800-\uDBFF]$/, "");
}

function shortenLabels(elements) {
  const key = label => label.normalize("NFC");
  const needsChange = label => label.length > SHORT_LIMIT || label.search(CONTROL_CHARACTERS) !== -1;
  const changed = new Set(elements.filter(element => typeof element?.label === "string" && needsChange(element.label))
    .map(element => key(element.label)));
  return elements.map(element => {
    if (!element || typeof element !== "object") return element;
    const shorter = {...element, href: typeof element.href === "string" ? "" : element.href};
    for (const field of ["tag", "type"]) {
      if (typeof element[field] === "string" && element[field].length > SHORT_LIMIT) shorter[field] = cut(element[field]);
    }
    if (typeof element.label === "string" && changed.has(key(element.label))) {
      shorter.label = cut(element.label.replace(CONTROL_CHARACTERS, "")) + "\n…";
    }
    return shorter;
  });
}

function openNativeConnection() {
  const connection = chrome.runtime.connectNative("app.darvis.chrome");
  let ready = false;
  port = connection;
  connection.onMessage.addListener(async message => {
    if (port !== connection) return;
    if (message.event === "ready") {
      ready = true;
      if (approvedTab) showTabReady();
      else state = {...state, connected: true, detail: IDLE_DETAIL};
      return;
    }
    if (message.operation === AMBIENT_OPERATION && typeof message.id === "string" && /^[0-9a-f-]{36}$/i.test(message.id)) {
      const result = await ambientCurrent();
      if (port === connection) connection.postMessage(nativeReply(result, message.id));
      return;
    }
    if (message.operation === PR_LINE_OPERATION && typeof message.id === "string" && /^[0-9a-f-]{36}$/i.test(message.id)) {
      const result = await prLineCurrent();
      if (port === connection) connection.postMessage(nativeReply(result, message.id));
      return;
    }
    if (![...TAB_OPERATIONS, ...FORM_OPERATIONS, ...AGENT_OPERATIONS].includes(message.operation) || typeof message.id !== "string" || !/^[0-9a-f-]{36}$/i.test(message.id)) return;
    const result = message.operation === "readCurrentTab" ? await readCurrentTab()
      : AGENT_OPERATIONS.includes(message.operation) ? await runAgentOperation(message)
      : FORM_OPERATIONS.includes(message.operation) ? await secureFormCurrentTab(message)
      : await interactCurrentTab(message);
    if (port === connection) connection.postMessage(nativeReply(result, message.id));
  });
  connection.onDisconnect.addListener(async () => {
    void chrome.runtime.lastError;
    if (port !== connection) return;
    port = null;
    interaction = null;
    secureForm = null;
    state = {...state, connected: false, detail: "Mac에 다시 연결하고 있어요…"};
    chrome.action.setBadgeText({text: ""});
    const grant = approvedTab;
    const failure = "Mac 연결 프로그램을 확인해 주세요. 다른 Chrome 프로필에서 연결했다면 먼저 끊어 주세요.";
    const afterReady = Boolean(grant) && ready;
    if ((!grant && !missionAllowed) || (afterReady ? readyRestarts >= READY_RESTART_LIMIT : reconnectAttempts >= 2)) {
      disconnect(failure); return;
    }
    if (afterReady) readyRestarts++;
    else reconnectAttempts++;
    if (grant) {
      const valid = await grantStillValid(grant);
      if (approvedTab !== grant || port) return;
      if (!valid) {
        if (!missionAllowed) { disconnect(failure); return; }
        approvedTab = null;
        state = {...state, title: ""};
      }
    }
    openNativeConnection();
  });
}

async function connect() {
  const tab = await currentTab();
  if (!isReadable(tab)) return view({connected: false, title: "", detail: "일반 HTTPS 웹페이지에서 연결해 주세요."});
  reconnectAttempts = 0; readyRestarts = 0;
  if (port) {
    interaction = null;
    secureForm = null;
    approvedTab = {id: tab.id, origin: new URL(tab.url).origin};
    state = {...state, title: tab.title || new URL(tab.url).hostname};
    if (state.connected) showTabReady();
    return view();
  }
  disconnect();
  approvedTab = {id: tab.id, origin: new URL(tab.url).origin};
  state = {connected: false, title: tab.title || new URL(tab.url).hostname, detail: "Mac에 연결하고 있어요…"};
  openNativeConnection();
  return view();
}

async function wake() {
  await settingsLoaded;
  if (!missionAllowed || port) return;
  reconnectAttempts = 0; readyRestarts = 0;
  if (!approvedTab) state = {...state, connected: false, detail: "Mac에 연결하고 있어요…"};
  openNativeConnection();
}

async function applyMissionAllowed(value) {
  await settingsLoaded;
  if (missionAllowed !== value) missionGeneration++;
  missionAllowed = value;
  if (value) { await wake(); return; }
  const old = mission;
  mission = null; missionClosed = false; stopRequested = false;
  banner = {note: "", count: null, countLabel: ""};
  loadWaiter?.resolve(false);
  if (old) void paintOverlay(old.tabId, "remove");
  if (port && !approvedTab) disconnect(IDLE_DETAIL);
}

async function setMissionAllowed(value) {
  await settingsLoaded;
  await chrome.storage.local.set({missionAllowed: value});
  await applyMissionAllowed(value);
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== chrome.runtime.id) return false;
  if (message?.type === "missionStop") {
    const accepted = Boolean(mission && !mission.released && sender.frameId === 0
      && sender.tab?.id === mission.tabId && sender.tab.windowId === mission.windowId);
    if (accepted) stopRequested = true;
    reply({stopped: accepted});
    return false;
  }
  if (sender.url !== chrome.runtime.getURL("popup.html")) return false;
  if (message.type === "connect") { connect().then(reply).catch(() => { releaseTab("연결하지 못했어요. 다시 시도해 주세요."); reply(view()); }); return true; }
  if (message.type === "wake") { wake().then(() => reply(view()), () => reply(view())); return true; }
  if (message.type === "mission" && typeof message.allowed === "boolean") {
    setMissionAllowed(message.allowed).then(() => reply(view()), () => reply(view()));
    return true;
  }
  if (message.type === "disconnect") { if (approvedTab) releaseTab("연결을 끊었어요."); else disconnect("연결을 끊었어요."); }
  if (["status", "disconnect"].includes(message.type)) reply(view());
  return false;
});

chrome.runtime.onStartup.addListener(() => { void wake(); });
chrome.runtime.onInstalled.addListener(() => { void wake(); });
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.missionAllowed) void applyMissionAllowed(changes.missionAllowed.newValue === true);
  if (area === "local" && changes.ambientApps) {
    const value = changes.ambientApps.newValue;
    myApps = Array.isArray(value) ? cleanPatterns(value) : DEFAULT_MY_APPS;
  }
});

let myApps = DEFAULT_MY_APPS;
const myAppsLoaded = chrome.storage.local.get({ambientApps: DEFAULT_MY_APPS})
  .then(value => { myApps = Array.isArray(value?.ambientApps) ? cleanPatterns(value.ambientApps) : DEFAULT_MY_APPS; }, () => {});

const selections = new Map();

function selectionNumber(tabId, text) {
  const last = selections.get(tabId);
  if (last && last.text === text) return last.number;
  const number = (last?.number ?? 0) + 1;
  selections.set(tabId, {text, number});
  if (selections.size > 100) selections.delete(selections.keys().next().value);
  return number;
}

export async function ambientCurrent() {
  const empty = {ambient: {sensitive: false, nodes: []}};
  try {
    const win = await chrome.windows.getLastFocused({windowTypes: ["normal"]});
    if (!win || win.incognito || win.type !== "normal") return empty;
    const [tab] = await chrome.tabs.query({active: true, windowId: win.id});
    if (!tab || tab.incognito || !Number.isInteger(tab.id)) return empty;
    let page = null;
    try {
      const results = await chrome.scripting.executeScript({target: {tabId: tab.id, frameIds: [0]}, func: ambientOnPage});
      page = results?.find(result => result.frameId === 0)?.result ?? null;
    } catch {}
    await myAppsLoaded;
    const text = typeof page?.selection === "string" ? page.selection.trim() : "";
    return {ambient: buildAmbient({tab, window: win, page, myApps, selectionNumber: text ? selectionNumber(tab.id, text) : 1})};
  } catch { return empty; }
}

export async function prLineCurrent() {
  const empty = {url: "", row: [], pointer: null, pointed: false, paths: [], head: null};
  try {
    const win = await chrome.windows.getLastFocused({windowTypes: ["normal"]});
    if (!win || win.incognito || win.type !== "normal") return empty;
    const [tab] = await chrome.tabs.query({active: true, windowId: win.id});
    if (!tab || tab.incognito || !Number.isInteger(tab.id) || !isPRFilesPage(tab.url)) return empty;
    let read = null;
    try {
      const results = await chrome.scripting.executeScript({target: {tabId: tab.id, frameIds: [0]}, func: prLineOnPage});
      read = results?.find(result => result.frameId === 0)?.result ?? null;
    } catch {}
    return cleanPRLine(tab, read);
  } catch { return empty; }
}

export async function interactCurrentTab(message) {
  const grant = approvedTab;
  if (!grant) return {error: 'not_connected'};
  const tab = await currentTab();
  if (grant !== approvedTab || tab?.id !== grant.id) return {error: 'wrong_tab'};
  if (!isReadable(tab) || new URL(tab.url).origin !== grant.origin) return {error: 'restricted'};
  const pending = interaction;
  if (message.operation !== 'snapshot') {
    interaction = null;
    if (!pending || pending.token !== message.token || pending.url !== tab.url ||
        pending.grant !== grant || Date.now() - pending.created > 60000 ||
        !Number.isFinite(message.expiresAt) || message.expiresAt < Date.now() || message.expiresAt > Date.now() + 60000) return {error: 'changed'};
  }
  try {
    const target = message.operation === 'snapshot' ? {tabId: tab.id} : {tabId: tab.id, documentIds: [pending.documentId]};
    const results = await chrome.scripting.executeScript({target, func: interactWithPage, args: [message]});
    const result = results.find(x => x.frameId === 0);
    if (!result?.documentId || !result.result) return {error: 'changed'};
    if (message.operation === 'snapshot' && !result.result.error) {
      const after = await currentTab();
      if (approvedTab !== grant || after?.id !== tab.id || after.url !== result.result.url) return {error: 'changed'};
      interaction = {token: result.result.token, url: result.result.url, documentId: result.documentId, grant, created: Date.now()};
    }
    return result.result;
  } catch { return {error: message.operation === 'snapshot' ? 'permission' : 'unconfirmed'}; }
}

export async function secureFormCurrentTab(message) {
  const grant = approvedTab;
  if (!grant) return {error: 'not_connected'};
  const tab = await currentTab();
  if (grant !== approvedTab || tab?.id !== grant.id) {
    const form = secureForm;
    if (message.operation !== 'formList' && (!form || form.token !== message.token || form.grant !== grant ||
        Date.now() - form.created > FORM_LIFETIME_MS)) return {error: 'changed'};
    return {error: 'wrong_tab'};
  }
  if (!isReadable(tab) || new URL(tab.url).origin !== grant.origin) return {error: 'restricted'};
  const origin = new URL(tab.url).origin;
  const pending = secureForm;
  let request;
  if (message.operation === 'formList') {
    secureForm = null;
    request = {operation: 'formList'};
  } else {
    if (!pending || pending.token !== message.token || pending.url !== tab.url || pending.grant !== grant ||
        pending.tabId !== tab.id || Date.now() - pending.created > FORM_LIFETIME_MS) return {error: 'changed'};
    if (message.operation === 'formFill') {
      secureForm = null;
      if (message.origin !== origin || !Array.isArray(message.fields)) return {error: 'origin'};
      request = {operation: 'formFill', token: message.token, origin: message.origin,
        fields: message.fields.map(field => ({id: field?.id, value: field?.value}))};
    } else if (message.operation === 'formFocus') request = {operation: 'formFocus', token: message.token, id: message.field};
    else request = {operation: 'formStatus', token: message.token};
  }
  try {
    const target = message.operation === 'formList' ? {tabId: tab.id} : {tabId: tab.id, documentIds: [pending.documentId]};
    const results = await chrome.scripting.executeScript({target, func: secureFormOnPage, args: [request]});
    const result = results.find(x => x.frameId === 0);
    const reply = result?.result;
    if (!result?.documentId || !reply || typeof reply !== 'object') return {error: 'changed'};
    if (reply.error) {
      const error = FORM_ERRORS.includes(reply.error) ? reply.error : 'changed';
      return error === 'partial' && Number.isInteger(reply.filled) && Number.isInteger(reply.total)
        ? {error, filled: reply.filled, total: reply.total} : {error};
    }
    if (message.operation === 'formList') {
      const after = await currentTab();
      const fields = Array.isArray(reply.fields) ? reply.fields.slice(0, 40) : null;
      if (approvedTab !== grant || after?.id !== tab.id || after.url !== tab.url || reply.url !== tab.url || reply.origin !== origin ||
          typeof reply.token !== 'string' || !/^[0-9a-f-]{36}$/i.test(reply.token) || !fields ||
          !fields.every(field => Number.isInteger(field?.id) && FORM_ROLES.includes(field.role) && typeof field.label === 'string')) return {error: 'changed'};
      secureForm = {token: reply.token, url: tab.url, documentId: result.documentId, grant, tabId: tab.id, created: Date.now()};
      return {token: reply.token, origin, url: tab.url, title: String(reply.title ?? '').slice(0, 300),
        capturedAt: Number.isFinite(reply.capturedAt) ? reply.capturedAt : Date.now(),
        fields: fields.map(field => ({id: field.id, role: field.role, label: field.label.slice(0, 120)}))};
    }
    if (message.operation === 'formFill') return {filled: Array.isArray(reply.filled) ? reply.filled.filter(Number.isInteger) : []};
    if (message.operation === 'formFocus') return reply.focused === true ? {focused: true} : {error: 'changed'};
    if (!Array.isArray(reply.fields)) return {error: 'changed'};
    return {origin, fields: reply.fields.slice(0, 40).map(field => ({id: field?.id, filled: field?.filled === true, changed: field?.changed === true}))};
  } catch { return {error: message.operation === 'formFill' ? 'unconfirmed' : 'changed'}; }
}

function clean(value, limit) {
  if (typeof value !== "string") return null;
  return value.replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim()
    .slice(0, limit).replace(/[\uD800-\uDBFF]$/, "").trim();
}

function missionURL(value) {
  if (typeof value !== "string" || value.length > 2048) return null;
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" || url.username || url.password || !url.hostname || url.href.length > 2048) return null;
    return url.href;
  } catch { return null; }
}

function setBanner(message) {
  const note = clean(message.note, 120);
  if (note !== null) banner = {...banner, note};
  if (Number.isInteger(message.count) && message.count >= 0) {
    banner = {...banner, count: Math.min(message.count, 999999), countLabel: clean(message.countLabel, 12) ?? ""};
  }
}

async function paintOverlay(tabId, action, extra = {}) {
  try {
    const results = await chrome.scripting.executeScript({
      target: {tabId}, world: "ISOLATED", func: missionOverlay,
      args: [{action, ...banner, stopping: stopRequested, ...extra}],
    });
    return results?.find(result => result.frameId === 0)?.result;
  } catch { return undefined; }
}

function forgetMission() {
  if (!mission) return;
  if (!mission.released) missionClosed = true;
  if (loadWaiter?.tabId === mission.tabId) loadWaiter.resolve(false);
  mission.leave();
  mission = null;
}

function takeClosed() {
  const closed = missionClosed;
  missionClosed = false;
  return closed;
}

async function missionTab() {
  const current = mission;
  if (!current) return null;
  let tab = null;
  try { tab = await chrome.tabs.get(current.tabId); } catch {}
  if (mission !== current) return null;
  if (tab && tab.windowId === current.windowId && !tab.incognito) return tab;
  forgetMission();
  return null;
}

async function missionStays(current) {
  return mission === current && Boolean(await missionTab()) && mission === current;
}

async function activeMissionTab() {
  if (takeClosed()) return {error: "closed"};
  const tab = await missionTab();
  if (!tab || !mission) { takeClosed(); return {error: "closed"}; }
  mission.released = false;
  return {tab};
}

function watchLoad() {
  let finish;
  const promise = new Promise(resolve => { finish = resolve; });
  const waiter = {tabId: null, completed: new Set(), resolve: value => finish(value)};
  const timer = setTimeout(() => finish(false), LOAD_WAIT_MS);
  loadWaiter = waiter;
  return {
    done: promise.then(value => {
      clearTimeout(timer);
      if (loadWaiter === waiter) loadWaiter = null;
      return value;
    }),
    track(tabId, tab) {
      waiter.tabId = tabId;
      if (waiter.completed.has(tabId) || (tab.status === "complete" && !tab.pendingUrl)) finish(true);
    },
    cancel() { finish(false); },
  };
}

function missionTabLoaded(id, tab) {
  if (loadWaiter && !tab?.pendingUrl) {
    if (loadWaiter.tabId === null) loadWaiter.completed.add(id);
    else if (loadWaiter.tabId === id) loadWaiter.resolve(true);
  }
  if (mission?.tabId === id && !mission.released) void paintOverlay(id, "sync");
}

async function agentStatus() {
  return {ready: true, window: Boolean(await missionTab()), version: chrome.runtime.getManifest().version};
}

async function agentOpen(message) {
  const url = missionURL(message.url);
  if (!url) return {error: "restricted"};
  if (takeClosed()) return {error: "closed"};
  const generation = missionGeneration;
  setBanner(message);
  let tab = await missionTab();
  if (!missionAllowed || generation !== missionGeneration) return {error: "mission_off"};
  if (takeClosed()) return {error: "closed"};
  const load = watchLoad();
  try {
    if (tab) {
      mission.released = false;
      tab = await chrome.tabs.update(tab.id, {url});
    } else {
      const created = await chrome.windows.create({url, focused: false, type: "normal", width: 1180, height: 860});
      tab = created.tabs?.[0];
      if (!tab) throw new Error("window without tab");
      let leave;
      const left = new Promise(resolve => { leave = resolve; });
      mission = {windowId: created.id, tabId: tab.id, released: false, left, leave};
    }
  } catch {
    load.cancel();
    if (mission && !(await missionTab())) { takeClosed(); return {error: "closed"}; }
    return {error: "restricted"};
  }
  load.track(tab.id, tab);
  const loaded = await load.done;
  const current = await missionTab();
  if (!current) { takeClosed(); return {error: "closed"}; }
  void paintOverlay(current.id, "sync");
  return {
    url: current.pendingUrl || current.url || url,
    title: current.pendingUrl ? "" : clean(current.title ?? "", 240),
    loading: !loaded || Boolean(current.pendingUrl),
  };
}

async function agentRead(message, direction) {
  const found = await activeMissionTab();
  if (found.error) return found;
  setBanner(message);
  const {tab} = found;
  if (tab.pendingUrl) return {error: "loading"};
  if (!isReadable(tab)) return {error: "restricted"};
  const current = mission;
  await paintOverlay(tab.id, "sync");
  if (!(await missionStays(current))) { takeClosed(); return {error: "closed"}; }
  const generation = missionGeneration;
  try {
    const results = await Promise.race([chrome.scripting.executeScript({
      target: {tabId: tab.id}, world: "ISOLATED", func: readMissionPage, args: [{scroll: direction}],
    }), current.left.then(() => null)]);
    if (!missionAllowed || generation !== missionGeneration) return {error: "mission_off"};
    if (!(await missionStays(current))) { takeClosed(); return {error: "closed"}; }
    return results?.find(result => result.frameId === 0)?.result ?? {error: "empty"};
  } catch {
    const still = await missionTab();
    if (!still) { takeClosed(); return {error: "closed"}; }
    return {error: still.pendingUrl || still.status === "loading" ? "loading" : "restricted"};
  }
}

async function agentMark(message) {
  const found = await activeMissionTab();
  if (found.error) return found;
  const quote = clean(message.quote, 80);
  if (!quote) return {marked: false};
  const current = mission;
  const result = await paintOverlay(found.tab.id, "mark", {quote, label: clean(message.label, 60) ?? ""});
  if (!(await missionStays(current))) { takeClosed(); return {error: "closed"}; }
  return {marked: result?.marked === true};
}

async function agentNote(message) {
  if (takeClosed()) return {error: "closed"};
  setBanner(message);
  const tab = await missionTab();
  if (takeClosed()) return {error: "closed"};
  if (tab && mission) {
    mission.released = false;
    const current = mission;
    await paintOverlay(tab.id, "sync");
    if (!(await missionStays(current))) { takeClosed(); return {error: "closed"}; }
  }
  return {noted: true};
}

export function missionTabSensitive(options = {}) {
  const norm = text => { try { return String(text ?? "").normalize("NFKC"); } catch { return String(text ?? ""); } };
  const urlWords = /-(security|secure|2fa|twofa|mfa|tfa|otp|totp|hotp|two-factor|twofactor|two-step|2-step|2step|multi-factor|factor|recovery|recover|recovery-codes|backup-codes|scratch|authenticator|authentication|webauthn|u2f|passkeys?|tokens?|api-?keys?|apikeys?|keys?|ssh|gpg|secrets?|credentials?|applications|app-passwords?|passwords?|passwd|sudo|challenge|verify|verification|proofs|signin|sign-in|login|log-in|auth|oauth|sso|accounts|myaccount|appleid|mysignins)-/;
  const urlSensitive = href => {
    let text = String(href ?? "");
    try {
      const url = new URL(text);
      if (!/^(https?|file):$/.test(url.protocol)) return false;
      text = `${url.hostname.split(".").slice(0, -2).join(".")} ${url.pathname} ${url.search} ${url.hash}`;
    } catch {  }
    try { text = decodeURIComponent(text); } catch {  }
    return urlWords.test(`-${norm(text).toLowerCase().replace(/[^a-z0-9]+/g, "-")}-`);
  };
  if (options && "urlOnly" in options) return urlSensitive(options.urlOnly);
  const marks = ['[type="password" i]', '[autocomplete~="one-time-code" i]', '[autocomplete~="current-password" i]',
    '[autocomplete~="new-password" i]', '[name*="pass" i]', '[id*="pass" i]', '[name*="pwd" i]', '[id*="pwd" i]',
    '[name*="otp" i]', '[id*="otp" i]', '[aria-label*="password" i]', '[aria-label*="비밀번호"]', '[aria-label*="otp" i]',
    '[aria-label*="인증 코드"]', '[aria-label*="인증번호"]'];
  const selector = marks.map(mark => `input${mark}`).join(", ");
  const hostSelector = marks.join(", ");
  const words = /pass(word|wd|code|phrase)?\b|\bpwd|\bpin\b|\botp|\botc\b|totp|one[\s-]?time|2fa|\bmfa\b|\btfa\b|two[\s-]?(factor|step)|multi[\s-]?factor|token|recovery|scratch|backup|\bcodes?\b|verif(y|ication)|authenticat|secret|security\s+(code|key)|setup\s+key|\bcvc|\bcvv|\bcsc\b|card\s+number|seed\s+phrase|mnemonic|비밀번호|암호|인증|복구|코드|보안|일회용|토큰|백업|핀\s*번호|2단계|니모닉|パスワード|暗証|認証|確認コード|コード|トークン|復旧|リカバリ|スクラッチ|ワンタイム|二段階|2段階|密码|密碼|口令|验证码|驗證碼|验证|驗證|代码|代碼|令牌|恢复|恢復|备用|備用|passwort|kennwort|bestätigungs|wiederherstellung|sicherungs|einmal|mot\s+de\s+passe|récupération|secours|vérification|contraseña|código|recuperación|verificación|respaldo/iu;
  const nameWords = /pass|pwd|otp|otc|token|code|recovery|scratch|backup|secret|2fa|mfa|tfa|cvc|cvv|csc|pin(?![a-z])|(^|[^a-z])pin|mnemonic|seed/i;
  const pageWords = /recovery\s+(codes?|keys?|phrases?)|backup\s+(codes?|keys?)|scratch\s+(codes?|tokens?)|single[\s-]use\s+codes?|setup\s+key|secret\s+key|seed\s+phrase|secret\s+recovery\s+phrase|two[\s-]factor\s+recovery|복구\s*(코드|키|구문)|백업\s*(코드|키)|스크래치\s*(코드|토큰)|일회용\s*코드|설정\s*키|비밀\s*키|(リカバリー?|復旧|回復|バックアップ|スクラッチ|ワンタイム)\s*(コード|キー|トークン)|セットアップ\s*キー|秘密\s*鍵|シークレット\s*キー|(恢复|恢復|备用|備用|备份|備份|救援|一次性)\s*(码|碼|代码|代碼|密钥|密鑰)|密钥|密鑰|wiederherstellungs\s*(codes?|schlüssel)|backup-?codes|sicherungs\s*codes?|geheim\s*schlüssel|codes?\s+de\s+(récupération|secours)|clé\s+(de\s+récupération|secrète)|c[óo]digos?\s+de\s+(recuperaci[óo]n|respaldo|seguridad)|clave\s+(de\s+recuperaci[óo]n|secreta)/iu;
  const groupsLookLikeCode = groups => groups.length >= 2 && groups.every(group => group.length === groups[0].length)
    && (groups.every(group => /\d/.test(group)) || (groups.every(group => /^[A-Z0-9]+$/.test(group)) && groups.some(group => /\d/.test(group))));
  const strongCode = raw => {
    const text = norm(raw);
    if (/otpauth(-migration)?:/i.test(text)) return true;
    if (/-----BEGIN [A-Z ]*KEY-----|\b(ssh-(rsa|ed25519|dss)|ecdsa-sha2-nistp\d+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)\s+AAAA/.test(text)) return true;
    if (/(?<![A-Za-z0-9])(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|xox[abposr]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{30,})/.test(text)) return true;
    for (const [match] of text.matchAll(/(?<![A-Za-z0-9-])[A-Za-z0-9]{4,10}(?:-[A-Za-z0-9]{4,10}){1,9}(?![A-Za-z0-9-])/g)) {
      if (groupsLookLikeCode(match.split("-"))) return true;
    }
    for (const [match] of text.matchAll(/(?<![A-Za-z0-9])[A-Za-z0-9]{4,8}(?: [A-Za-z0-9]{4,8}){2,9}(?![A-Za-z0-9])/g)) {
      if (groupsLookLikeCode(match.split(" "))) return true;
    }
    for (const [match] of text.matchAll(/(?<![A-Za-z0-9])[A-Z2-7]{16,}=*(?![A-Za-z0-9])/g)) {
      if (/[2-7]/.test(match) && /[A-Z]/.test(match)) return true;
    }
    for (const [match] of text.matchAll(/(?<![A-Za-z0-9_])[A-Za-z0-9_]{20,}(?![A-Za-z0-9_])/g)) {
      if (/[A-Z]/.test(match) && /[a-z]/.test(match) && (match.match(/\d/g) ?? []).length >= 2) return true;
    }
    return false;
  };
  const looseCode = (raw, codeBlock = false) => {
    const text = norm(raw);
    if (strongCode(text)) return true;
    for (const [token] of text.matchAll(/(?<![A-Za-z0-9])[A-Za-z0-9]{6,128}(?![A-Za-z0-9])/g)) {
      const digits = (token.match(/\d/g) ?? []).length, letters = token.length - digits;
      if (codeBlock) { if (token.length >= 8 && digits >= 2 && letters >= 2) return true; continue; }
      if (digits >= 1) return true;
      if (token.length >= 8 && (/^[A-Z]+$/.test(token) || /[a-z][A-Z]/.test(token))) return true;
    }
    if (!codeBlock) {
      for (const [match] of text.matchAll(/(?<![A-Za-z0-9])\d{2,}(?:[\s-]\d{2,}){1,5}(?![A-Za-z0-9])/g)) {
        if (match.replace(/\D/g, "").length >= 6) return true;
      }
    }
    return false;
  };
  const codeLine = line => /^\s*[A-Za-z0-9]{4,32}([\s-][A-Za-z0-9]{4,32}){0,3}\s*$/.test(line) && /\d/.test(line);
  const lines = text => norm(text).split(/\n+/).map(line => line.trim()).filter(Boolean);
  const codeLines = text => lines(text).filter(codeLine).length;
  const textLike = element => {
    if (element.tagName === "TEXTAREA") return true;
    if (element.tagName !== "INPUT") return false;
    const type = String(element.getAttribute?.("type") ?? "text").toLowerCase();
    return !["checkbox", "radio", "submit", "button", "image", "reset", "file", "range", "color", "hidden"].includes(type);
  };
  const attr = (element, name) => String(element.getAttribute?.(name) ?? "");
  const tagOf = element => String(element?.tagName ?? "").toUpperCase();
  const textOf = element => String(element?.innerText ?? element?.textContent ?? "");
  const fieldName = element => {
    const parts = [attr(element, "aria-label"), attr(element, "placeholder"), attr(element, "title")];
    for (const label of element.labels ?? []) parts.push(textOf(label));
    const tree = element.getRootNode?.() ?? document;
    for (const ids of [attr(element, "aria-labelledby"), attr(element, "aria-describedby")]) {
      for (const id of ids.split(/\s+/).filter(Boolean)) {
        const named = tree.getElementById?.(id) ?? document.getElementById?.(id);
        if (named) parts.push(textOf(named));
      }
    }
    return parts.join(" \n ");
  };
  const fieldMarked = element => {
    if (element.tagName === "INPUT" && element.matches(selector)) return true;
    if (!textLike(element)) return false;
    if (nameWords.test(attr(element, "name")) || nameWords.test(attr(element, "id"))
        || words.test(attr(element, "autocomplete")) || /^cc-/i.test(attr(element, "autocomplete"))) return true;
    if (words.test(fieldName(element))) return true;
    const max = Number.parseInt(attr(element, "maxlength"), 10);
    const numeric = /numeric|decimal/i.test(attr(element, "inputmode")) || ["tel", "number"].includes(attr(element, "type").toLowerCase())
      || /\\d|0-9/.test(attr(element, "pattern"));
    if (Number.isInteger(max) && max >= 1 && (max <= 2 || (numeric && max <= 8))) return true;
    const value = String(element.value ?? "");
    if (strongCode(value)) return true;
    if ((element.tagName === "TEXTAREA" || element.readOnly || element.disabled) && (codeLines(value) >= 1 || looseCode(value))) return true;
    return false;
  };
  const alertish = element => {
    const role = attr(element, "role").toLowerCase(), live = attr(element, "aria-live").toLowerCase();
    return ["alert", "status", "alertdialog", "log"].includes(role) || (live !== "" && live !== "off")
      || /flash|alert|toast|notice|notification|message|snackbar|banner|callout|growl|noty|status/i.test(`${attr(element, "class")} ${attr(element, "id")}`);
  };
  const codeish = element => ["PRE", "CODE", "KBD", "SAMP", "TT"].includes(tagOf(element))
    || /(^|[-_\s])(codes?|tokens?|secrets?|keys?|recovery|backup|otp|totp|mfa|2fa|scratch)([-_\s]|$)/i.test(`${attr(element, "class")} ${attr(element, "id")}`);
  const qrWords = /qr|otpauth|totp|two[-_\s]?factor|2fa|\bmfa\b/i;
  const box = element => {
    try { const rect = element.getBoundingClientRect(); return {width: Number(rect.width), height: Number(rect.height)}; }
    catch { return null; }
  };
  const square = (element, minimum) => {
    const size = box(element);
    if (!size || !Number.isFinite(size.width) || !Number.isFinite(size.height)) return true;
    return size.width >= minimum && size.height >= minimum
      && Math.abs(size.width - size.height) <= 0.15 * Math.max(size.width, size.height);
  };
  const qrLike = element => {
    for (const name of element.getAttributeNames?.() ?? []) {
      const value = attr(element, name);
      if (/otpauth/i.test(value)) return true;
      const inline = /^\s*(data|blob):/i.test(value);
      if (!inline && value.length <= 300 && ["alt", "title", "aria-label", "class", "id", "name", "src", "href", "role"].concat(name.startsWith("data-") ? [name] : []).includes(name)
          && qrWords.test(value)) return true;
    }
    const tag = tagOf(element);
    if (tag === "IMG" || tag === "IMAGE") {
      const source = `${attr(element, "src")} ${attr(element, "srcset")} ${attr(element, "href")} ${attr(element, "xlink:href")} ${String(element.currentSrc ?? "")}`;
      if (/(^|\s)(data|blob):/i.test(source) && square(element, 64)) return true;
    }
    if (tag === "CANVAS" && square(element, 64)) return true;
    if (tag === "SVG" && square(element, 96)) {
      const parts = [...(element.querySelectorAll?.("*") ?? [])];
      if (parts.length >= 50 || parts.reduce((sum, part) => sum + attr(part, "d").length, 0) >= 1500) return true;
    }
    return false;
  };
  const listSensitive = element => {
    if (!["UL", "OL", "DL", "TABLE", "TBODY", "DIV", "P", "SECTION"].includes(tagOf(element))) return false;
    const raw = String(element.textContent ?? "");
    if (raw.length > 4000 || !/\d/.test(raw)) return false;
    const found = lines(textOf(element));
    return found.length >= 2 && found.every(line => codeLine(line) && line.replace(/[\s-]/g, "").length >= 6);
  };
  const blockSensitive = element => ["PRE", "CODE", "KBD", "SAMP"].includes(tagOf(element)) && codeLines(textOf(element)) >= 2;
  const skipped = element => ["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE"].includes(tagOf(element));
  const ownText = element => [...(element.childNodes ?? [])].filter(child => child.nodeType === 3).map(child => child.textContent).join(" ");
  const elementSensitive = (element, marked = false) => {
    if (skipped(element)) return false;
    if (fieldMarked(element) || (marked && (element.tagName === "INPUT" || element.tagName === "TEXTAREA"))) return true;
    if (blockSensitive(element) || listSensitive(element) || qrLike(element)) return true;
    if (alertish(element) && looseCode(textOf(element))) return true;
    if (codeish(element) && looseCode(textOf(element), true)) return true;
    return false;
  };
  const textSensitive = root => {
    const top = root === document ? [document.body ?? document.documentElement].filter(Boolean) : [...(root.children ?? [])];
    let found = null;
    for (const element of top) {
      const shown = typeof element.getClientRects === "function" && element.getClientRects().length > 0;
      if (shown && (pageWords.test(textOf(element)) || strongCode(textOf(element)))) return "shown";
      if (pageWords.test(String(element.textContent ?? ""))) found = "hidden";
    }
    return found;
  };
  const shadow = element => {
    if (typeof globalThis.chrome?.dom?.openOrClosedShadowRoot !== "function") throw new Error("no shadow root access");
    return globalThis.chrome.dom.openOrClosedShadowRoot(element) ?? null;
  };
  const rendered = element => element.getClientRects().length > 0;
  const isFrame = element => element.tagName === "IFRAME" || element.tagName === "FRAME";
  const roots = [];
  let sensitive = urlSensitive(globalThis.location?.href), hidden = false, frames = 0;
  const visit = (root, marked) => {
    roots.push(root);
    const text = textSensitive(root);
    if (text === "shown") sensitive = true; else if (text === "hidden") hidden = true;
    for (const element of root.querySelectorAll("*")) {
      if (elementSensitive(element, marked)) {
        if (rendered(element)) sensitive = true; else hidden = true;
      } else if (isFrame(element) && rendered(element)) frames++;
      else if (!skipped(element) && !rendered(element) && strongCode(ownText(element))) hidden = true;
      const inner = shadow(element);
      if (inner) visit(inner, marked || element.matches(hostSelector));
    }
  };
  visit(document, false);
  let depth = 0;
  for (let view = globalThis; view.parent && view.parent !== view && depth < 64; view = view.parent) depth++;
  const shown = depth === 0 || (globalThis.innerWidth > 0 && globalThis.innerHeight > 0);
  const key = "__darvisMissionShot";
  let changed;
  if (options.check) {
    const watch = globalThis[key];
    changed = !watch || watch.token !== options.check || watch.dirty || watch.observer.takeRecords().some(watch.relevant);
    watch?.observer.disconnect();
    clearTimeout(watch?.timer);
    delete globalThis[key];
  }
  if (options.watch) {
    const old = globalThis[key];
    old?.observer.disconnect();
    clearTimeout(old?.timer);
    const context = start => {
      for (let up = start, steps = 0; up && steps < 12; up = up.parentNode, steps++) {
        if (up.nodeType !== 1) continue;
        if (alertish(up)) return "alert";
        if (codeish(up)) return "code";
      }
      return "";
    };
    const textAdded = (node, where = node.parentNode) => {
      if (node.nodeType !== 1 && node.nodeType !== 3) return false;
      const text = String(node.textContent ?? "");
      if (pageWords.test(text) || codeLines(text) >= 2 || strongCode(text)) return true;
      const place = context(where) || (node.nodeType === 1 ? context(node) : "");
      return place === "alert" ? looseCode(text) : place === "code" ? looseCode(text, true) : false;
    };
    const imageTags = ["IMG", "CANVAS", "SVG", "PICTURE", "SOURCE", "OBJECT", "EMBED", "IMAGE"];
    const watched = (node, where) => textAdded(node, where) || (node.nodeType === 1 && (node.tagName === "INPUT" || node.tagName === "TEXTAREA"
      || isFrame(node) || imageTags.includes(tagOf(node)) || Boolean(shadow(node)) || elementSensitive(node)
      || Boolean(node.querySelector("input, textarea, iframe, frame, img, canvas, svg, picture, object, embed"))
      || [...node.querySelectorAll("*")].some(inner => shadow(inner) || elementSensitive(inner))));
    const relevant = record => {
      try {
        if (record.type === "childList") return [...record.addedNodes].some(added => watched(added, record.target));
        if (record.type === "characterData") return textAdded(record.target);
        const target = record.target;
        return hidden || target.tagName === "INPUT" || target.tagName === "TEXTAREA" || isFrame(target)
          || target.tagName === "LABEL" || imageTags.includes(tagOf(target)) || elementSensitive(target);
      } catch { return true; }
    };
    const watch = {token: options.watch, dirty: false, relevant};
    watch.observer = new MutationObserver(records => { if (records.some(relevant)) watch.dirty = true; });
    for (const root of roots) watch.observer.observe(root, {subtree: true, childList: true, attributes: true, characterData: true});
    watch.timer = setTimeout(() => { watch.observer.disconnect(); watch.dirty = true; }, 4000);
    globalThis[key] = watch;
  }
  return {sensitive, frames, depth, shown, ...(options.check ? {changed} : {})};
}

export function missionUrlSensitive(url) {
  return missionTabSensitive({urlOnly: url}) === true;
}

export function missionFramesSensitive(results, check = false) {
  if (!Array.isArray(results) || results.length === 0) return true;
  const expected = [1], shown = [];
  let top = false;
  for (const entry of results) {
    const reply = entry?.result;
    if (!reply || typeof reply !== "object" || reply.sensitive !== false || !Number.isInteger(reply.frames) || reply.frames < 0
        || !Number.isInteger(reply.depth) || reply.depth < 0 || reply.depth > 63 || typeof reply.shown !== "boolean") return true;
    if (check && reply.changed !== false) return true;
    if (entry.frameId === 0) {
      if (reply.depth !== 0) return true;
      top = true;
    }
    expected[reply.depth + 1] = (expected[reply.depth + 1] ?? 0) + reply.frames;
    if (reply.shown) shown[reply.depth] = (shown[reply.depth] ?? 0) + 1;
  }
  if (!top) return true;
  for (let depth = 0; depth < Math.max(expected.length, shown.length); depth++) {
    if ((expected[depth] ?? 0) !== (shown[depth] ?? 0)) return true;
  }
  return false;
}

async function scanMission(tabId, options = {}) {
  try {
    const results = await chrome.scripting.executeScript({target: {tabId, allFrames: true}, world: "ISOLATED",
      func: missionTabSensitive, args: [options]});
    const documents = results.map(entry => `${entry?.frameId}:${entry?.documentId}`).sort().join(" ");
    return {sensitive: missionFramesSensitive(results, Boolean(options.check)), documents};
  } catch { return {sensitive: true, documents: ""}; }
}

function inSplit(tab) {
  const none = chrome.tabs.SPLIT_VIEW_ID_NONE;
  if (none === undefined && !(tab && "splitViewId" in tab)) return false;
  return tab?.splitViewId !== (none ?? -1);
}

let missionWindowEvents = 0;
function missionWindowEvent(windowId) {
  if (mission && windowId === mission.windowId) missionWindowEvents++;
}

async function agentWindow() {
  const current = mission;
  const tab = await missionTab();
  if (!tab || !current || mission !== current) return {error: "closed"};
  let win;
  try { win = await chrome.windows.get(current.windowId); } catch { return {error: "closed"}; }
  let sensitive = true;
  if (!tab.pendingUrl && isReadable(tab) && !missionUrlSensitive(tab.url)) {
    const token = crypto.randomUUID();
    const first = await scanMission(tab.id, {watch: token});
    const second = first.sensitive ? first : await scanMission(tab.id, {check: token});
    sensitive = first.sensitive || second.sensitive || !first.documents || second.documents !== first.documents;
  }
  const after = await missionTab();
  if (!after || mission !== current) return {error: "closed"};
  if (after.url !== tab.url || after.pendingUrl || after.status !== "complete" || missionUrlSensitive(after.url)) sensitive = true;
  return {
    url: tab.url,
    windowState: String(win.state ?? "normal"),
    active: tab.active === true && after.active === true,
    split: inSplit(tab) || inSplit(after),
    sensitive,
  };
}

const SHOT_JPEG_LIMIT = 145000;
const SHOT_LONG_SIDE = 1400;

async function shotFacts(current) {
  let tab, win;
  try { [tab, win] = await Promise.all([chrome.tabs.get(current.tabId), chrome.windows.get(current.windowId)]); }
  catch { return {error: "closed"}; }
  if (mission !== current || tab.windowId !== current.windowId || tab.incognito || win.id !== current.windowId) return {error: "closed"};
  if (tab.active !== true) return {error: "shot_other_tab"};
  if (win.state === "minimized") return {error: "shot_minimized"};
  if (inSplit(tab)) return {error: "shot_split"};
  if (tab.pendingUrl || tab.status !== "complete") return {error: "shot_loading"};
  if (!isReadable(tab)) return {error: "shot_restricted"};
  return {url: tab.url, facts: JSON.stringify([tab.id, tab.windowId, tab.url, tab.active, tab.splitViewId ?? null,
    win.id, win.state, win.left, win.top, win.width, win.height, win.focused])};
}

async function agentShot() {
  const current = mission;
  if (!current || !(await missionTab()) || mission !== current) return {error: "closed"};
  const generation = missionGeneration, events = missionWindowEvents, token = crypto.randomUUID();
  const unchanged = () => mission === current && generation === missionGeneration && events === missionWindowEvents;
  const before = await shotFacts(current);
  if (before.error) return before;
  if (missionUrlSensitive(before.url)) return {error: "shot_sensitive"};
  const first = await scanMission(current.tabId, {watch: token});
  if (first.sensitive) return {error: "shot_sensitive"};
  if (!unchanged()) return {error: "shot_changed"};
  let data;
  try { data = await chrome.tabs.captureVisibleTab(current.windowId, {format: "jpeg", quality: 70}); }
  catch { return {error: "shot_failed"}; }
  const second = await scanMission(current.tabId, {check: token});
  if (second.sensitive) return {error: "shot_sensitive"};
  const after = await shotFacts(current);
  if (after.error === "closed") return after;
  if (after.error || second.documents !== first.documents || after.facts !== before.facts || !unchanged()) return {error: "shot_changed"};
  const jpeg = await shotJPEG(data);
  if (!jpeg) return {error: "shot_too_large"};
  if (!unchanged()) return {error: "shot_changed"};
  return {jpeg, url: before.url};
}

const base64Bytes = text => Math.floor(text.length * 3 / 4) - (text.endsWith("==") ? 2 : text.endsWith("=") ? 1 : 0);

function toBase64(bytes) {
  let text = "";
  for (let index = 0; index < bytes.length; index += 0x8000) text += String.fromCharCode(...bytes.subarray(index, index + 0x8000));
  return btoa(text);
}

export async function shotJPEG(dataURL) {
  const prefix = "data:image/jpeg;base64,";
  if (typeof dataURL !== "string" || !dataURL.startsWith(prefix)) return null;
  const base64 = dataURL.slice(prefix.length);
  if (base64Bytes(base64) <= SHOT_JPEG_LIMIT) return base64;
  if (typeof OffscreenCanvas !== "function" || typeof createImageBitmap !== "function") return null;
  try {
    const bitmap = await createImageBitmap(await (await fetch(dataURL)).blob());
    try {
      let scale = Math.min(1, SHOT_LONG_SIDE / Math.max(bitmap.width, bitmap.height, 1));
      for (let step = 0; step < 6; step++, scale *= 0.75) {
        const width = Math.round(bitmap.width * scale), height = Math.round(bitmap.height * scale);
        if (width < 64 || height < 64) break;
        const canvas = new OffscreenCanvas(width, height);
        canvas.getContext("2d").drawImage(bitmap, 0, 0, width, height);
        for (const quality of [0.7, 0.55, 0.4]) {
          const blob = await canvas.convertToBlob({type: "image/jpeg", quality});
          if (blob.size <= SHOT_JPEG_LIMIT) return toBase64(new Uint8Array(await blob.arrayBuffer()));
        }
      }
    } finally { bitmap.close?.(); }
  } catch {}
  return null;
}

async function agentFront() {
  const current = mission;
  const tab = await missionTab();
  if (!tab || !current || mission !== current) return {error: "closed"};
  try {
    await chrome.tabs.update(tab.id, {active: true});
    await chrome.windows.update(current.windowId, {focused: true, ...(await chrome.windows.get(current.windowId)).state === "minimized" ? {state: "normal"} : {}});
  } catch { return {error: "closed"}; }
  if (!(await missionStays(current))) return {error: "closed"};
  return {fronted: true};
}

async function agentRelease(message) {
  if (takeClosed()) return {error: "closed"};
  setBanner(message);
  const tab = await missionTab();
  if (takeClosed()) return {error: "closed"};
  if (mission) mission.released = true;
  if (tab) await paintOverlay(tab.id, "release", {stopping: false});
  banner = {note: "", count: null, countLabel: ""};
  return {released: true};
}

function agentOperation(message) {
  switch (message.operation) {
    case "agentStatus": return agentStatus();
    case "agentOpen": return agentOpen(message);
    case "agentRead": return agentRead(message, null);
    case "agentScroll": return ["down", "up"].includes(message.direction) ? agentRead({}, message.direction) : {error: "restricted"};
    case "agentMark": return agentMark(message);
    case "agentNote": return agentNote(message);
    case "agentWindow": return agentWindow();
    case "agentShot": return agentShot();
    case "agentFront": return agentFront();
    default: return agentRelease(message);
  }
}

function fitReply(reply) {
  const size = value => new TextEncoder().encode(JSON.stringify({...value, id: "00000000-0000-0000-0000-000000000000"})).length;
  if (size(reply) < REPLY_LIMIT_BYTES) return reply;
  const links = Array.isArray(reply.links) ? [...reply.links] : [];
  const fitted = {...reply, links};
  while (links.length && size(fitted) >= REPLY_LIMIT_BYTES) links.pop();
  return size(fitted) < REPLY_LIMIT_BYTES ? fitted : {error: "restricted"};
}

async function runAgentOperation(message) {
  await settingsLoaded;
  if (!missionAllowed) return {error: "mission_off"};
  if (stopRequested && ["agentOpen", "agentRead", "agentScroll"].includes(message.operation)) { stopRequested = false; return {stopped: true}; }
  const generation = missionGeneration;
  let timer;
  const deadline = new Promise(resolve => { timer = setTimeout(() => resolve({error: "timeout"}), AGENT_DEADLINE_MS); });
  const operation = Promise.resolve().then(() => agentOperation(message)).catch(() => ({error: "restricted"}));
  const result = await Promise.race([operation, deadline]);
  clearTimeout(timer);
  if (!missionAllowed || generation !== missionGeneration) return {error: "mission_off"};
  if (result.error) return {error: result.error};
  if (["agentWindow", "agentShot", "agentFront"].includes(message.operation)) return fitReply(result);
  const reply = fitReply({...result, stopped: stopRequested});
  if (!reply.error) stopRequested = false;
  return reply;
}

chrome.tabs.onRemoved.addListener((id, info) => {
  missionWindowEvent(info?.windowId);
  selections.delete(id);
  if (approvedTab?.id === id) releaseTab("연결한 탭을 닫았어요.");
  if (mission?.tabId === id) forgetMission();
});
chrome.tabs.onDetached?.addListener((id, info) => {
  missionWindowEvent(info?.oldWindowId);
  if (mission?.tabId === id) forgetMission();
});
chrome.tabs.onAttached?.addListener((id, info) => missionWindowEvent(info?.newWindowId));
chrome.tabs.onActivated?.addListener(info => missionWindowEvent(info?.windowId));
chrome.tabs.onHighlighted?.addListener(info => missionWindowEvent(info?.windowId));
chrome.tabs.onMoved?.addListener((id, info) => missionWindowEvent(info?.windowId));
chrome.tabs.onReplaced?.addListener((added, removed) => { if (mission?.tabId === removed) missionWindowEvents++; });
chrome.windows?.onFocusChanged?.addListener(() => { if (mission) missionWindowEvents++; });
chrome.windows?.onBoundsChanged?.addListener(win => missionWindowEvent(win?.id));
chrome.windows?.onRemoved?.addListener(id => missionWindowEvent(id));
chrome.tabs.onUpdated.addListener((id, change, tab) => {
  if (mission?.tabId === id) missionWindowEvents++;
  else missionWindowEvent(tab?.windowId);
  if (change.status === "complete") missionTabLoaded(id, tab);
  if (change.status === "loading" && secureForm?.tabId === id) secureForm = null;
  if (approvedTab?.id !== id || !change.url) return;
  secureForm = null;
  try { if (new URL(change.url).origin !== approvedTab.origin) releaseTab("페이지가 다른 사이트로 바뀌었어요. 이 탭을 다시 연결해 주세요."); }
  catch { releaseTab("연결을 끊었어요."); }
});
