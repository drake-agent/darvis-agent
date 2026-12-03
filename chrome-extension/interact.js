export function interactWithPage(request) {
  const key = '__darvisInteraction';
  const visible = element => {
    const rect = element.getBoundingClientRect();
    const style = getComputedStyle(element);
    return element.isConnected && rect.width > 0 && rect.height > 0 && style.visibility === 'visible' && style.display !== 'none';
  };
  const sensitive = element => /password|passwd|secret|token|api.?key|credit|card.?number|cvc|cvv|otp|one.?time|비밀번호|인증|카드번호/i.test(
    [element.type, element.name, element.id, element.autocomplete, element.getAttribute('aria-label'), element.placeholder].join(' '));
  const label = element => (element.getAttribute('aria-label') ||
    [...(element.labels || [])].map(x => x.innerText).join(' ') || element.innerText || element.placeholder || element.title || '')
    .replace(/\s+/g, ' ').trim().slice(0, 300).replace(/[\uD800-\uDBFF]$/, '');
  const describe = element => ({label: label(element), tag: element.tagName.toLowerCase(), type: element.type || '',
    href: element.tagName === 'A' ? element.href : '', disabled: !!element.disabled, readOnly: !!element.readOnly});
  const blocked = [...document.querySelectorAll('input[type=password], input[autocomplete=one-time-code]')].some(visible);
  if (blocked) return {error: 'sensitive'};
  if (request.operation === 'snapshot') {
    globalThis[key]?.observer?.disconnect();
    const elements = [...document.querySelectorAll('a[href],button,input,textarea,[role=button]')].filter(element =>
      visible(element) && !element.disabled && !sensitive(element) &&
      !['hidden', 'file', 'password'].includes(element.type) && label(element)).slice(0, 160);
    const state = {token: crypto.randomUUID(), created: Date.now(), url: location.href, elements,
      descriptions: elements.map(describe), changed: false};
    state.observer = new MutationObserver(() => { state.changed = true; });
    state.observer.observe(document.documentElement, {subtree: true, childList: true, attributes: true, characterData: true});
    globalThis[key] = state;
    return {token: state.token, url: state.url, title: document.title.slice(0, 300).replace(/[\uD800-\uDBFF]$/, ''), capturedAt: state.created,
      elements: state.descriptions.map((value, index) => ({id: index, ...value}))};
  }
  const state = globalThis[key];
  if (!state || state.token !== request.token || state.changed || state.url !== location.href ||
      Date.now() - state.created > 60000 || !Number.isInteger(request.element)) return {error: 'changed'};
  const element = state.elements[request.element];
  if (!element || !visible(element) || sensitive(element) || JSON.stringify(describe(element)) !== JSON.stringify(state.descriptions[request.element])) return {error: 'changed'};
  if (!['click', 'type'].includes(request.operation)) return {error: 'restricted'};
  if (request.operation === 'type' && (!['INPUT', 'TEXTAREA'].includes(element.tagName) || element.readOnly ||
      !['text', 'search', 'url', 'email', 'tel', 'textarea'].includes(element.type) ||
      typeof request.value !== 'string' || request.value.length > 2000)) return {error: 'restricted'};
  if (request.operation === 'click' && element.tagName === 'A') {
    const url = new URL(element.href, location.href);
    if (url.protocol !== 'https:' || url.origin !== location.origin || url.username || url.password ||
        element.download || (element.target && element.target !== '_self')) return {error: 'restricted'};
  }
  state.observer.disconnect();
  delete globalThis[key];
  element.scrollIntoView({block: 'center', inline: 'nearest'});
  const rect = element.getBoundingClientRect();
  const top = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2);
  if (!top || !(top === element || element.contains(top))) return {error: 'changed'};
  if (request.operation === 'click') element.click();
  else {
    const prototype = element.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(prototype, 'value').set.call(element, request.value);
    element.dispatchEvent(new Event('input', {bubbles: true}));
    element.dispatchEvent(new Event('change', {bubbles: true}));
    if (element.value !== request.value) return {error: 'unconfirmed'};
  }
  return {executed: true};
}

export function secureFormOnPage(request) {
  const key = '__darvisSecureForm';
  const lifetime = 10 * 60 * 1000;
  const textTypes = ['text', 'email', 'password', 'tel', 'url', 'search', 'number'];
  let address;
  try { address = new URL(location.href); } catch { return {error: 'restricted'}; }
  if (window.top !== window.self || address.protocol !== 'https:' || address.username || address.password) {
    delete globalThis[key];
    return {error: 'restricted'};
  }
  const visible = element => {
    const rect = element.getBoundingClientRect();
    const style = getComputedStyle(element);
    return element.isConnected && rect.width > 0 && rect.height > 0 && style.visibility === 'visible' && style.display !== 'none';
  };
  const label = element => (element.getAttribute('aria-label') ||
    [...(element.labels || [])].map(x => x.innerText).join(' ') || element.placeholder || element.title || element.name || '')
    .replace(/\s+/g, ' ').trim().slice(0, 120).replace(/[\uD800-\uDBFF]$/, '');
  const role = element => {
    const complete = String(element.autocomplete || '').toLowerCase();
    const hints = [element.type, element.name, element.id, complete, element.getAttribute('aria-label'), element.placeholder, label(element)]
      .join(' ').toLowerCase();
    if (/cc-|card|credit|cvc|cvv|csc|expir|iban|카드|결제|유효\s*기간/.test(hints)) return 'payment';
    if (complete.includes('one-time-code') || /otp|one.?time|2fa|totp|인증\s*(코드|번호)/.test(hints)) return 'otp';
    if (element.type === 'password' || complete.includes('password')) return 'password';
    if (/(^|\s)username(\s|$)/.test(complete) || /user|login|account|아이디/.test(hints)) return 'username';
    if (element.type === 'email' || complete.includes('email') || /e-?mail|이메일/.test(hints)) return 'email';
    return 'other';
  };
  const listable = element => (element.tagName === 'TEXTAREA' || (element.tagName === 'INPUT' && textTypes.includes(element.type || 'text'))) &&
    visible(element) && !element.disabled && !element.readOnly;
  const describe = element => JSON.stringify([element.tagName, element.type, element.name, element.id, element.autocomplete, label(element), role(element)]);
  if (request.operation === 'formList') {
    const elements = [...document.querySelectorAll('input, textarea')].filter(listable).slice(0, 40);
    const state = {token: crypto.randomUUID(), created: Date.now(), url: location.href, origin: address.origin, document, elements,
      descriptions: elements.map(describe), baseline: null};
    globalThis[key] = state;
    return {token: state.token, origin: state.origin, url: state.url, title: String(document.title || '').slice(0, 300).replace(/[\uD800-\uDBFF]$/, ''),
      capturedAt: state.created, fields: elements.map((element, id) => ({id, role: role(element), label: label(element)}))};
  }
  const state = globalThis[key];
  if (!state || typeof request.token !== 'string' || state.token !== request.token) return {error: 'changed'};
  const same = index => {
    const element = state.elements[index];
    return element.isConnected && element.ownerDocument === state.document && describe(element) === state.descriptions[index];
  };
  const samePage = () => location.href === state.url && document === state.document &&
    (() => { try { return new URL(location.href).origin === state.origin; } catch { return false; } })();
  if (!samePage() || state.origin !== address.origin || Date.now() - state.created > lifetime ||
      !state.elements.every((element, index) => same(index))) {
    delete globalThis[key];
    return {error: 'changed'};
  }
  const listed = id => Number.isInteger(id) && id >= 0 && id < state.elements.length;
  if (request.operation === 'formFill') {
    delete globalThis[key];
    if (request.origin !== state.origin) return {error: 'origin'};
    const fields = request.fields;
    if (!Array.isArray(fields) || !fields.length || fields.length > state.elements.length) return {error: 'restricted'};
    const ids = fields.map(field => field?.id);
    if (!ids.every(listed) || new Set(ids).size !== ids.length ||
        !fields.every(field => typeof field.value === 'string' && field.value.length > 0 && field.value.length <= 2000)) return {error: 'restricted'};
    if (ids.some(id => role(state.elements[id]) === 'payment')) return {error: 'payment'};
    const writable = id => same(id) && listable(state.elements[id]) && role(state.elements[id]) !== 'payment';
    const written = [];
    let stopped = false;
    for (const field of fields) {
      const element = state.elements[field.id];
      if (!samePage()) return {error: 'changed'};
      if (!writable(field.id)) { stopped = true; break; }
      const prototype = element.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      Object.getOwnPropertyDescriptor(prototype, 'value').set.call(element, field.value);
      element.dispatchEvent(new Event('input', {bubbles: true}));
      element.dispatchEvent(new Event('change', {bubbles: true}));
      written.push(field);
      if (element.value !== field.value) { stopped = true; break; }
    }
    if (!samePage()) return {error: 'changed'};
    const filled = written.filter(field => writable(field.id) && state.elements[field.id].value === field.value).map(field => field.id);
    if (stopped || filled.length !== fields.length) return {error: 'partial', filled: filled.length, total: fields.length};
    return {filled};
  }
  if (request.operation === 'formFocus') {
    if (!listed(request.id)) return {error: 'restricted'};
    const element = state.elements[request.id];
    if (role(element) === 'payment') return {error: 'restricted'};
    if (!visible(element) || element.disabled || element.readOnly) return {error: 'changed'};
    element.focus();
    state.baseline = state.elements.map(x => x.value);
    state.touched = state.elements.map(() => false);
    for (const [index, field] of state.elements.entries()) {
      for (const type of ['input', 'change']) field.addEventListener?.(type, () => { if (state.touched) state.touched[index] = true; });
    }
    return {focused: true};
  }
  if (request.operation === 'formStatus') {
    return {fields: state.elements.map((element, id) => ({id, filled: String(element.value || '').length > 0,
      changed: state.baseline !== null && (element.value !== state.baseline[id] || state.touched?.[id] === true)}))};
  }
  return {error: 'restricted'};
}
