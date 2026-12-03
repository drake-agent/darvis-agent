import test from 'node:test';
import assert from 'node:assert/strict';

test('interaction requires a fresh same-tab document grant and consumes each action', async () => {
  let receive, native, update;
  let tab={id:7,url:'https://example.com/page',incognito:false};
  let calls=[];
  globalThis.chrome={
    tabs:{query:async()=>[tab],onRemoved:{addListener:()=>{}},onUpdated:{addListener:fn=>{update=fn;}}},
    action:{setBadgeText:()=>{},setBadgeBackgroundColor:()=>{}},
    storage:{local:{get:async()=>({})},onChanged:{addListener:()=>{}}},
    runtime:{id:'test',getURL:p=>'chrome-extension://test/'+p,onMessage:{addListener:fn=>{receive=fn;}},
      onStartup:{addListener:()=>{}},onInstalled:{addListener:()=>{}},
      connectNative:()=>({onMessage:{addListener:fn=>{native=fn;}},onDisconnect:{addListener:()=>{}},disconnect:()=>{},postMessage:()=>{}})},
    scripting:{executeScript:async request=>{
      calls.push(request);
      return [{frameId:0,documentId:'doc-a',result:request.args[0].operation==='snapshot'
        ? {token:'fresh',url:tab.url,capturedAt:Date.now(),elements:[]} : {executed:true}}];
    }}
  };
  const {interactCurrentTab:run}=await import('./background.js');
  const connect=()=>new Promise(resolve=>receive({type:'connect'},{id:'test',url:'chrome-extension://test/popup.html'},resolve));
  assert.equal((await run({operation:'snapshot'})).error,'not_connected');
  await connect();await native({event:'ready'});
  await run({operation:'snapshot'});
  const command={operation:'click',token:'fresh',element:0,expiresAt:Date.now()+10000};
  assert.equal((await run(command)).executed,true);
  assert.deepEqual(calls.at(-1).target,{tabId:7,documentIds:['doc-a']});
  const count=calls.length;
  assert.equal((await run(command)).error,'changed');assert.equal(calls.length,count);
  await run({operation:'snapshot'});tab={...tab,id:8};
  assert.equal((await run(command)).error,'wrong_tab');
  tab={...tab,id:7};await run({operation:'snapshot'});
  assert.equal((await run({...command,expiresAt:0})).error,'changed');
  await run({operation:'snapshot'});update(7,{url:'https://example.org'});
  assert.equal((await run(command)).error,'not_connected');
});

const USERNAME = 'vault-demo-DVLT7f3a9', PASSWORD = ['DVLT', 'canary', '7f3a9', 'pw'].join('-');

function loginPage({origin = 'https://login.example.com', path = '/signin', inFrame = false, extra = []} = {}) {
  const writes = [], events = [];
  let focused = null;
  class Base {
    constructor(tag, props) {
      Object.assign(this, {tagName: tag, type: tag === 'TEXTAREA' ? 'textarea' : 'text', name: '', id: '', autocomplete: '',
        placeholder: '', title: '', innerText: '', labels: [], disabled: false, readOnly: false, isConnected: true,
        style: {visibility: 'visible', display: 'inline-block'}, aria: '', _value: '', onEvent: null}, props);
    }
    getAttribute(name) { return name === 'aria-label' ? this.aria || null : null; }
    getBoundingClientRect() { return {x: 0, y: 0, width: this.style.display === 'none' ? 0 : 120, height: this.style.display === 'none' ? 0 : 20}; }
    dispatchEvent(event) { events.push([this.name, event.type]); this.onEvent?.(event); return true; }
    focus() { focused = this; }
    scrollIntoView() {}
  }
  class HTMLInputElement extends Base {
    get value() { return this._value; }
    set value(next) { writes.push([this.name, next]); this._value = next; }
  }
  class HTMLTextAreaElement extends HTMLInputElement {}
  const input = props => new HTMLInputElement('INPUT', props);
  const elements = [
    input({name: 'email', type: 'email', autocomplete: 'username', labels: [{innerText: '이메일'}]}),
    input({name: 'pw', type: 'password', autocomplete: 'current-password', labels: [{innerText: '비밀번호'}]}),
    input({name: 'cardnumber', autocomplete: 'cc-number', labels: [{innerText: '카드 번호'}]}),
    input({name: 'remember', type: 'checkbox', labels: [{innerText: '기억하기'}]}),
    input({name: 'csrf', type: 'hidden', _value: 'csrf-token-value'}),
    input({name: 'upload', type: 'file', labels: [{innerText: '파일'}]}),
    input({name: 'locked', readOnly: true, labels: [{innerText: '고정'}]}),
    input({name: 'off', disabled: true, labels: [{innerText: '꺼짐'}]}),
    input({name: 'gone', style: {visibility: 'hidden', display: 'inline-block'}, labels: [{innerText: '숨김'}]}),
    input({name: 'go', type: 'submit', _value: '로그인'}),
    ...extra.map(props => props.tag === 'TEXTAREA' ? new HTMLTextAreaElement('TEXTAREA', props) : input(props)),
  ];
  const location = {href: origin + path, origin, protocol: new URL(origin).protocol};
  const self = {};
  const document = {title: 'Example 로그인', documentElement: {},
    querySelectorAll: () => elements.filter(x => x.isConnected && x.ownerDocument === document)};
  const frameDocument = {title: 'frame', documentElement: {}};
  for (const element of elements) element.ownerDocument = document;
  Object.assign(globalThis, {
    HTMLInputElement, HTMLTextAreaElement, location, document,
    window: {self, top: inFrame ? {} : self},
    getComputedStyle: element => element.style,
    MutationObserver: class { observe() {} disconnect() {} },
  });
  const byName = name => elements.find(x => x.name === name);
  const moveToFrame = name => { byName(name).ownerDocument = frameDocument; };
  return {writes, events, elements, location, byName, moveToFrame, get focused() { return focused; }};
}

const leaks = reply => [USERNAME, PASSWORD, 'csrf-token-value', 'prefilled-name', '1password-filled'].filter(value => JSON.stringify(reply).includes(value));

test('form listing: top-frame text-like fields with id, role and label, never a value', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage({extra: [{name: 'nick', _value: 'prefilled-name', labels: [{innerText: '닉네임'}]},
                                  {tag: 'TEXTAREA', name: 'note', labels: [{innerText: '메모'}]},
                                  {name: 'otp', autocomplete: 'one-time-code', labels: [{innerText: '인증 코드'}]}]});
  const reply = secureFormOnPage({operation: 'formList'});
  assert.deepEqual(leaks(reply), []);
  assert.match(reply.token, /^[0-9a-f-]{36}$/);
  assert.equal(reply.origin, 'https://login.example.com');
  assert.equal(reply.title, 'Example 로그인');
  const listed = reply.fields.map(field => [field.label, field.role]);
  assert.deepEqual(listed, [['이메일', 'username'], ['비밀번호', 'password'], ['카드 번호', 'payment'],
                            ['닉네임', 'other'], ['메모', 'other'], ['인증 코드', 'otp']]);
  for (const field of reply.fields) assert.deepEqual(Object.keys(field).sort(), ['id', 'label', 'role']);
  assert.equal(page.writes.length, 0);
});

test('form listing and fill refuse an iframe: nothing listed, nothing written', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage({inFrame: true});
  const listing = secureFormOnPage({operation: 'formList'});
  assert.equal(listing.error, 'restricted');
  assert.equal(listing.fields, undefined);
  const fill = secureFormOnPage({operation: 'formFill', token: listing.token, origin: 'https://login.example.com',
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.ok(fill.error);
  assert.deepEqual(leaks(fill), []);
  assert.equal(page.writes.length, 0);
});

test('fill sets the listed fields like `type` does and replies with ids only', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {filled: [0, 1]});
  assert.deepEqual(leaks(reply), []);
  assert.equal(page.byName('email').value, USERNAME);
  assert.equal(page.byName('pw').value, PASSWORD);
  assert.deepEqual(page.events, [['email', 'input'], ['email', 'change'], ['pw', 'input'], ['pw', 'change']]);
  const writes = page.writes.length;
  assert.ok(secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin, fields: [{id: 0, value: USERNAME}]}).error);
  assert.equal(page.writes.length, writes);
});

test('a refused fill writes nothing: payment field, origin mismatch, stale token, unknown id, changed page', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const cases = [
    ['payment field', (listing) => ({token: listing.token, origin: listing.origin, fields: [{id: 0, value: USERNAME}, {id: 2, value: '4111111111111111'}]})],
    ['origin mismatch', (listing) => ({token: listing.token, origin: 'https://login.example.co', fields: [{id: 1, value: PASSWORD}]})],
    ['stale token', () => ({token: crypto.randomUUID(), origin: 'https://login.example.com', fields: [{id: 1, value: PASSWORD}]})],
    ['id not from the listing', (listing) => ({token: listing.token, origin: listing.origin, fields: [{id: 0, value: USERNAME}, {id: 40, value: PASSWORD}]})],
    ['duplicate id', (listing) => ({token: listing.token, origin: listing.origin, fields: [{id: 1, value: USERNAME}, {id: 1, value: PASSWORD}]})],
  ];
  for (const [name, make] of cases) {
    const page = loginPage();
    const listing = secureFormOnPage({operation: 'formList'});
    const reply = secureFormOnPage({operation: 'formFill', ...make(listing)});
    assert.ok(reply.error, name);
    assert.deepEqual(leaks(reply), [], name);
    assert.equal(page.writes.length, 0, name);
  }
  let page = loginPage();
  let listing = secureFormOnPage({operation: 'formList'});
  page.location.href = 'https://login.example.com/other';
  assert.equal(secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin, fields: [{id: 1, value: PASSWORD}]}).error, 'changed');
  assert.equal(page.writes.length, 0);
  page = loginPage();
  listing = secureFormOnPage({operation: 'formList'});
  page.byName('pw').labels = [{innerText: '카드 비밀번호'}];
  assert.equal(secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin, fields: [{id: 0, value: USERNAME}]}).error, 'changed');
  page = loginPage();
  listing = secureFormOnPage({operation: 'formList'});
  page.byName('email').isConnected = false;
  assert.equal(secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin, fields: [{id: 1, value: PASSWORD}]}).error, 'changed');
  assert.equal(page.writes.length, 0);
  page = loginPage();
  listing = secureFormOnPage({operation: 'formList'});
  const now = Date.now;
  Date.now = () => now() + 24 * 60 * 60 * 1000;
  try { assert.equal(secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin, fields: [{id: 1, value: PASSWORD}]}).error, 'changed'); }
  finally { Date.now = now; }
  assert.equal(page.writes.length, 0);
});

test('a field that turns disabled during the fill stops it there with a partial count', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  page.byName('email').onEvent = () => { page.byName('pw').disabled = true; };
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'partial', filled: 1, total: 2});
  assert.equal(page.byName('pw').value, '');
});

test('focus and status: value-free, and only a change after focus counts', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  page.byName('email')._value = 'prefilled-name';
  const listing = secureFormOnPage({operation: 'formList'});
  let status = secureFormOnPage({operation: 'formStatus', token: listing.token});
  assert.deepEqual(status.fields.find(x => x.id === 1), {id: 1, filled: false, changed: false});
  const focus = secureFormOnPage({operation: 'formFocus', token: listing.token, id: 0});
  assert.deepEqual(focus, {focused: true});
  assert.equal(page.focused, page.byName('email'));
  page.byName('pw')._value = '1password-filled';
  status = secureFormOnPage({operation: 'formStatus', token: listing.token});
  assert.deepEqual(leaks(status), []);
  assert.deepEqual(status.fields.find(x => x.id === 0), {id: 0, filled: true, changed: false});
  assert.deepEqual(status.fields.find(x => x.id === 1), {id: 1, filled: true, changed: true});
  for (const field of status.fields) assert.deepEqual(Object.keys(field).sort(), ['changed', 'filled', 'id']);
  assert.equal(page.writes.length, 0);
  assert.ok(secureFormOnPage({operation: 'formFocus', token: listing.token, id: 2}).error);
  assert.ok(secureFormOnPage({operation: 'formFocus', token: listing.token, id: 40}).error);
  assert.ok(secureFormOnPage({operation: 'formStatus', token: crypto.randomUUID()}).error);
});

test('the existing snapshot still refuses a password page', async () => {
  const {interactWithPage} = await import('./interact.js');
  loginPage();
  assert.deepEqual(interactWithPage({operation: 'snapshot'}), {error: 'sensitive'});
});

test('background: form operations pin the listed document, take the origin from the tab and pass no value back', async () => {
  let receive, native, update;
  let tab = {id: 7, url: 'https://login.example.com/signin', incognito: false};
  const calls = [];
  let pageReply = () => ({});
  globalThis.chrome = {
    tabs: {query: async () => [tab], onRemoved: {addListener: () => {}}, onUpdated: {addListener: fn => { update = fn; }}},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({})}, onChanged: {addListener: () => {}}},
    runtime: {id: 'test', getURL: p => 'chrome-extension://test/' + p, onMessage: {addListener: fn => { receive = fn; }},
      onStartup: {addListener: () => {}}, onInstalled: {addListener: () => {}},
      connectNative: () => ({onMessage: {addListener: fn => { native = fn; }}, onDisconnect: {addListener: () => {}}, disconnect: () => {}, postMessage: () => {}})},
    scripting: {executeScript: async request => {
      calls.push(request);
      return [{frameId: 3, documentId: 'frame-doc', result: {fields: [{id: 9, value: PASSWORD}]}},
              {frameId: 0, documentId: 'doc-a', result: pageReply(request.args[0])}];
    }},
  };
  const {secureFormCurrentTab: run} = await import('./background.js?secure-form');
  await new Promise(resolve => receive({type: 'connect'}, {id: 'test', url: 'chrome-extension://test/popup.html'}, resolve));
  await native({event: 'ready'});
  const token = 'ffffffff-0000-4000-8000-000000000000';
  const listingReply = origin => ({token, origin, url: tab.url, title: 'Login', capturedAt: Date.now(),
    fields: [{id: 0, role: 'username', label: '이메일', value: USERNAME}, {id: 1, role: 'password', label: '비밀번호'}]});
  pageReply = () => listingReply('https://evil.example');
  assert.equal((await run({operation: 'formList'})).error, 'changed', 'a page that claims another origin than the tab is refused');
  pageReply = request => request.operation === 'formList' ? listingReply('https://login.example.com')
    : request.operation === 'formStatus' ? {fields: [{id: 1, filled: true, changed: true, value: PASSWORD}]}
    : request.operation === 'formFill' ? {filled: [0, 1], echoed: PASSWORD} : {focused: true};
  const good = await run({operation: 'formList'});
  assert.deepEqual(leaks(good), []);
  assert.equal(good.origin, 'https://login.example.com');
  assert.deepEqual(calls.at(-1).target, {tabId: 7});
  const status = await run({operation: 'formStatus', token: good.token});
  assert.deepEqual(leaks(status), []);
  assert.equal(status.origin, 'https://login.example.com');
  assert.deepEqual(calls.at(-1).target, {tabId: 7, documentIds: ['doc-a']});
  let count = calls.length;
  assert.ok((await run({operation: 'formFill', token: 'other', origin: good.origin, fields: [{id: 1, value: PASSWORD}]})).error);
  assert.equal(calls.length, count, 'a wrong token never reaches the page');
  const relisted = await run({operation: 'formList'});
  count = calls.length;
  assert.ok((await run({operation: 'formFill', token: relisted.token, origin: 'https://login.example.co', fields: [{id: 1, value: PASSWORD}]})).error);
  assert.equal(calls.length, count, 'an origin other than the tab never reaches the page');
  const listed = await run({operation: 'formList'});
  const fill = await run({operation: 'formFill', token: listed.token, origin: listed.origin, fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(fill, {filled: [0, 1]});
  count = calls.length;
  assert.ok((await run({operation: 'formStatus', token: listed.token})).error, 'a fill ends the token');
  assert.equal(calls.length, count);
  const again = await run({operation: 'formList'});
  update(7, {url: 'https://login.example.com/next'});
  tab = {...tab, url: 'https://login.example.com/next'};
  count = calls.length;
  assert.ok((await run({operation: 'formFocus', token: again.token, id: 0})).error, 'a URL change ends the token');
  assert.equal(calls.length, count);
});

test('review R1: a page handler that clears a filled value makes the fill partial, not filled', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  page.byName('pw').onEvent = () => { page.byName('pw')._value = ''; };
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'partial', filled: 1, total: 2});
  assert.deepEqual(leaks(reply), []);
});

test('review R2: 1Password refilling the same saved password after focus counts as changed', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  for (const element of page.elements) {
    element.listeners = [];
    element.addEventListener = (type, listener) => element.listeners.push([type, listener]);
    element.onEvent = event => element.listeners.filter(([type]) => type === event.type).forEach(([, listener]) => listener(event));
  }
  page.byName('pw')._value = 'fixture-only';
  const listing = secureFormOnPage({operation: 'formList'});
  assert.deepEqual(secureFormOnPage({operation: 'formFocus', token: listing.token, id: 0}), {focused: true});
  let status = secureFormOnPage({operation: 'formStatus', token: listing.token});
  assert.deepEqual(status.fields.find(x => x.id === 1), {id: 1, filled: true, changed: false}, 'already filled before focus does not count');
  page.byName('pw')._value = 'fixture-only';
  page.byName('pw').dispatchEvent(new Event('input', {bubbles: true}));
  status = secureFormOnPage({operation: 'formStatus', token: listing.token});
  assert.deepEqual(status.fields.find(x => x.id === 1), {id: 1, filled: true, changed: true});
  assert.equal(JSON.stringify(status).includes('fixture-only'), false);
});

test('rethink R1: a field that an earlier field\'s event turns into a payment field is never written', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  page.byName('email').onEvent = () => { page.byName('pw').autocomplete = 'cc-csc'; };
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'partial', filled: 1, total: 2});
  assert.deepEqual(leaks(reply), []);
  assert.equal(page.byName('pw').value, '');
  assert.equal(page.writes.some(([, value]) => value === PASSWORD), false, 'the password is never written into the payment field');
});

test('rethink R2: a listed field moved into a same-origin iframe is never written', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  let page = loginPage();
  let listing = secureFormOnPage({operation: 'formList'});
  page.moveToFrame('pw');
  let reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin, fields: [{id: 1, value: PASSWORD}]});
  assert.equal(reply.error, 'changed', 'a moved field ends the token');
  assert.deepEqual(leaks(reply), []);
  assert.equal(page.writes.length, 0);
  page = loginPage();
  listing = secureFormOnPage({operation: 'formList'});
  page.byName('email').onEvent = () => page.moveToFrame('pw');
  reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'partial', filled: 1, total: 2});
  assert.equal(page.byName('pw').value, '');
  assert.equal(page.writes.some(([, value]) => value === PASSWORD), false);
});

test('rethink R3: a later field\'s event that clears an earlier filled field is a partial fill, not full success', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  page.byName('pw').onEvent = () => { page.byName('email')._value = ''; };
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'partial', filled: 1, total: 2});
  assert.deepEqual(leaks(reply), []);
});

test('a last field whose handler moves the page answers changed, not filled', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  page.byName('pw').onEvent = () => { page.location.href = 'https://login.example.com/reset'; };
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'changed'});
});

test('a fill that stops early and whose page then moved answers changed, not partial', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  const page = loginPage();
  const listing = secureFormOnPage({operation: 'formList'});
  page.byName('email').onEvent = () => {
    page.location.href = 'https://login.example.com/reset';
    page.byName('email')._value = '';
  };
  const reply = secureFormOnPage({operation: 'formFill', token: listing.token, origin: listing.origin,
    fields: [{id: 0, value: USERNAME}, {id: 1, value: PASSWORD}]});
  assert.deepEqual(reply, {error: 'changed'});
});

const FRAME_LIMIT = 256000;
const frameBytes = message => new TextEncoder().encode(JSON.stringify(message)).length;

function resultsPage({count = 160, hrefLength = 1500, labelFor = index => `검색 결과 ${index} `.padEnd(120, '가')} = {}) {
  const origin = 'https://shop.example.com';
  const clicked = [];
  const links = Array.from({length: count}, (_, index) => {
    const path = `/item/${index}?q=`;
    return {
      tagName: 'A', type: '', name: '', id: '', autocomplete: '', placeholder: '', title: '', labels: [], disabled: false,
      readOnly: false, isConnected: true, download: '', target: '', style: {visibility: 'visible', display: 'inline'},
      href: origin + path + 'x'.repeat(Math.max(0, hrefLength - origin.length - path.length)), innerText: labelFor(index),
      getAttribute: () => null, getBoundingClientRect: () => ({x: 0, y: index * 30, width: 200, height: 20}),
      scrollIntoView() {}, contains(other) { return other === this; }, click() { clicked.push(index); },
    };
  });
  const document = {title: '검색 결과', documentElement: {},
    querySelectorAll: selector => selector.includes('password') ? [] : links,
    elementFromPoint: (x, y) => links.find(link => y >= link.getBoundingClientRect().y && y < link.getBoundingClientRect().y + 20) ?? null};
  Object.assign(globalThis, {location: {href: origin + '/search?q=shoes', origin, protocol: 'https:'}, document,
    getComputedStyle: element => element.style, MutationObserver: class { observe() {} disconnect() {} }});
  return {links, clicked, url: globalThis.location.href};
}

async function nativeHarness(tag, url) {
  let receive, native;
  const posted = [];
  globalThis.chrome = {
    tabs: {query: async () => [{id: 7, url, incognito: false}], onRemoved: {addListener: () => {}}, onUpdated: {addListener: () => {}}},
    action: {setBadgeText: () => {}, setBadgeBackgroundColor: () => {}},
    storage: {local: {get: async () => ({})}, onChanged: {addListener: () => {}}},
    runtime: {id: 'test', getURL: p => 'chrome-extension://test/' + p, onMessage: {addListener: fn => { receive = fn; }},
      onStartup: {addListener: () => {}}, onInstalled: {addListener: () => {}},
      connectNative: () => ({onMessage: {addListener: fn => { native = fn; }}, onDisconnect: {addListener: () => {}},
        disconnect: () => {}, postMessage: message => posted.push(message)})},
    scripting: {executeScript: async request => [{frameId: 0, documentId: 'doc-a', result: request.func(...request.args)}]},
  };
  await import(`./background.js?${tag}`);
  await new Promise(resolve => receive({type: 'connect'}, {id: 'test', url: 'chrome-extension://test/popup.html'}, resolve));
  await native({event: 'ready'});
  let sequence = 0;
  const ask = async fields => {
    const id = `00000000-0000-4000-8000-${String(++sequence).padStart(12, '0')}`;
    await native({id, ...fields});
    const reply = posted.at(-1);
    assert.equal(reply.id, id);
    return reply;
  };
  return {ask, posted};
}

test('a 160-link snapshot over the frame limit is posted within it, keeps every element, and id 0 clicks the same link', async () => {
  const {interactWithPage} = await import('./interact.js');
  const page = resultsPage();
  const uncapped = interactWithPage({operation: 'snapshot'});
  assert.equal(uncapped.elements.length, 160);
  assert.ok(frameBytes({...uncapped, id: '00000000-0000-4000-8000-000000000000'}) > FRAME_LIMIT, 'the uncapped reply is over the limit');
  const {ask} = await nativeHarness('oversize-snapshot', page.url);
  const snapshot = await ask({operation: 'snapshot'});
  assert.ok(frameBytes(snapshot) <= FRAME_LIMIT, `posted ${frameBytes(snapshot)} bytes`);
  assert.equal(snapshot.error, undefined);
  assert.equal(snapshot.elements.length, 160);
  assert.deepEqual(snapshot.elements.map(element => [element.id, element.label]), page.links.map((link, index) => [index, link.innerText]));
  const clicked = await ask({operation: 'click', token: snapshot.token, element: 0, expiresAt: Date.now() + 10000});
  assert.equal(clicked.executed, true);
  assert.deepEqual(page.clicked, [0]);
});

test('an oversized snapshot with two "더 보기" links still lists both, so the click stays ambiguous', async () => {
  const {interactWithPage} = await import('./interact.js');
  const page = resultsPage({labelFor: index => [3, 150].includes(index) ? '더 보기' : `상품 ${index} `.padEnd(120, '나')});
  assert.ok(frameBytes({...interactWithPage({operation: 'snapshot'}), id: '00000000-0000-4000-8000-000000000000'}) > FRAME_LIMIT);
  const {ask} = await nativeHarness('oversize-duplicates', page.url);
  const snapshot = await ask({operation: 'snapshot'});
  assert.ok(frameBytes(snapshot) <= FRAME_LIMIT);
  assert.deepEqual(snapshot.elements.filter(element => element.label === '더 보기').map(element => element.id), [3, 150]);
  assert.equal(snapshot.elements.length, page.links.length, 'no element the page kept is dropped');
});

test('a snapshot whose labels alone are over the frame shortens them and keeps all 160 elements', async () => {
  const {interactWithPage} = await import('./interact.js');
  const page = resultsPage({hrefLength: 40, labelFor: () => '\u0001'.repeat(300)});
  assert.equal(interactWithPage({operation: 'snapshot'}).elements.length, 160);
  const {ask} = await nativeHarness('oversize-labels', page.url);
  const snapshot = await ask({operation: 'snapshot'});
  assert.ok(frameBytes(snapshot) <= FRAME_LIMIT, `posted ${frameBytes(snapshot)} bytes`);
  assert.equal(snapshot.error, undefined);
  assert.equal(snapshot.elements.length, 160);
  assert.deepEqual(snapshot.elements.map(element => element.id), page.links.map((_, index) => index));
});

const unnameable = label => /[\n"'”’]/.test(label);

test('control-padded labels are shortened so 160 links fit, and "더 보기" stays exact and clickable', async () => {
  const {interactWithPage} = await import('./interact.js');
  const page = resultsPage({labelFor: index => index === 0 ? '더 보기' : ('결과 ' + index + ' ').padEnd(300, '\u0001')});
  const uncapped = interactWithPage({operation: 'snapshot'});
  const hrefless = {...uncapped, id: '00000000-0000-4000-8000-000000000000',
    elements: uncapped.elements.map(element => ({...element, href: ''}))};
  assert.ok(frameBytes(hrefless) > FRAME_LIMIT, 'even without hrefs the page reply is over the limit');
  const {ask} = await nativeHarness('oversize-control-labels', page.url);
  const snapshot = await ask({operation: 'snapshot'});
  assert.ok(frameBytes(snapshot) <= FRAME_LIMIT, `posted ${frameBytes(snapshot)} bytes`);
  assert.equal(snapshot.error, undefined);
  assert.equal(snapshot.elements.length, 160);
  assert.deepEqual(snapshot.elements.map(element => element.id), page.links.map((_, index) => index));
  assert.equal(snapshot.elements[0].label, '더 보기');
  assert.ok(snapshot.elements.slice(1).every(element => unnameable(element.label)), 'every shortened label is unnameable');
  const clicked = await ask({operation: 'click', token: snapshot.token, element: 0, expiresAt: Date.now() + 10000});
  assert.equal(clicked.executed, true);
  assert.deepEqual(page.clicked, [0]);
  const again = await ask({operation: 'snapshot'});
  assert.equal(again.error, undefined);
  const second = await ask({operation: 'click', token: again.token, element: 1, expiresAt: Date.now() + 10000});
  assert.equal(second.executed, true);
  assert.deepEqual(page.clicked, [0, 1]);
});

test('a shortened fake "더 보기" and both of two Swift-equal labels can never be picked by name', async () => {
  const {interactWithPage} = await import('./interact.js');
  const labelFor = index => index === 0 ? '더 보기'
    : index === 5 ? '더 보기'.padEnd(300, '\u0001')
    : index === 7 ? '각'.repeat(14).normalize('NFD')
    : index === 8 ? '각'.repeat(14)
    : ('결과 ' + index + ' ').padEnd(300, '\u0001');
  const page = resultsPage({labelFor});
  assert.equal(page.links[7].innerText.length, 42);
  const original = interactWithPage({operation: 'snapshot'}).elements.map(element => element.label);
  const {ask} = await nativeHarness('oversize-swift-equal', page.url);
  const snapshot = await ask({operation: 'snapshot'});
  assert.ok(frameBytes(snapshot) <= FRAME_LIMIT, `posted ${frameBytes(snapshot)} bytes`);
  assert.equal(snapshot.error, undefined);
  assert.equal(snapshot.elements.length, 160);
  assert.deepEqual(snapshot.elements.filter(element => element.label.normalize('NFC') === '더 보기').map(element => element.id), [0]);
  assert.deepEqual(snapshot.elements.filter(element => element.label.normalize('NFC') === '각'.repeat(14)).map(element => element.id), []);
  const changed = snapshot.elements.filter((element, index) => element.label !== original[index]);
  assert.ok(changed.some(element => element.id === 8), 'the short Swift-equal label is changed too');
  assert.ok(changed.every(element => unnameable(element.label)), JSON.stringify(changed.find(element => !unnameable(element.label))));
});

test('a snapshot that cannot fit even after shortening labels answers restricted within the frame', async () => {
  const {interactWithPage} = await import('./interact.js');
  const page = resultsPage({count: 3, hrefLength: 40});
  globalThis.location.href = 'https://shop.example.com/search?q=' + 'x'.repeat(FRAME_LIMIT);
  assert.equal(interactWithPage({operation: 'snapshot'}).elements.length, 3);
  const {ask} = await nativeHarness('oversize-url', globalThis.location.href);
  const snapshot = await ask({operation: 'snapshot'});
  assert.deepEqual(snapshot, {error: 'restricted', id: snapshot.id});
  assert.ok(frameBytes(snapshot) <= FRAME_LIMIT);
  assert.equal(page.links.length, 3);
});

const loneSurrogate = reply => /\\ud[89a-f][0-9a-f]{2}/i.test(JSON.stringify(reply));

test('a snapshot label and title cut on an emoji drop the whole emoji, so the reply stays valid JSON for the Mac', async () => {
  const {interactWithPage} = await import('./interact.js');
  const label = '가'.repeat(299) + '😀 더 보기';
  resultsPage({count: 3, hrefLength: 40, labelFor: () => label});
  globalThis.document.title = '나'.repeat(299) + '🎉';
  const reply = interactWithPage({operation: 'snapshot'});
  assert.equal(reply.elements.length, 3);
  assert.equal(reply.elements[0].label, '가'.repeat(299));
  assert.equal(reply.title, '나'.repeat(299));
  assert.equal(loneSurrogate(reply), false, JSON.stringify(reply).slice(-120));
});

test('a form listing title and label cut on an emoji drop the whole emoji', async () => {
  const {secureFormOnPage} = await import('./interact.js');
  loginPage({extra: [{name: 'nick', labels: [{innerText: '닉'.repeat(119) + '🙂'}]}]});
  globalThis.document.title = '로'.repeat(299) + '🔐';
  const reply = secureFormOnPage({operation: 'formList'});
  assert.equal(reply.title, '로'.repeat(299));
  assert.ok(reply.fields.some(field => field.label === '닉'.repeat(119)));
  assert.equal(loneSurrogate(reply), false);
});
