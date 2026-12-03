export async function readMissionPage(request) {
  const seen = new Map();
  const visible = element => {
    if (!element) return false;
    if (seen.has(element)) return seen.get(element);
    let result = false;
    if (!element.closest('[hidden], [inert], [aria-hidden="true"]')) {
      const style = getComputedStyle(element);
      result = style.visibility === "visible" && style.display !== "none" && element.getClientRects().length > 0
        && element.checkVisibility({checkOpacity: true, checkVisibilityCSS: true});
    }
    seen.set(element, result);
    return result;
  };
  const rendered = element => element.getClientRects().length > 0 && element.checkVisibility({checkOpacity: true, checkVisibilityCSS: true});
  const sensitive = () => [...document.querySelectorAll('input[type="password" i], input[autocomplete~="one-time-code" i]')].some(rendered);
  const clean = value => value.replace(/\s+/g, " ")
    .replace(/[\u0000-\u001f\u007f]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/g, "").trim();
  const settle = () => new Promise(resolve => {
    let quiet = 0, cap = 0;
    const done = () => { observer.disconnect(); clearTimeout(quiet); clearTimeout(cap); resolve(); };
    const observer = new MutationObserver(() => { clearTimeout(quiet); quiet = setTimeout(done, 250); });
    observer.observe(document.documentElement, {subtree: true, childList: true, attributes: true, characterData: true});
    quiet = setTimeout(done, 250);
    cap = setTimeout(done, 1200);
  });

  if (location.protocol !== "https:") return {error: "restricted"};
  if (document.readyState === "loading") return {error: "loading"};
  if (sensitive()) return {error: "sensitive"};
  if (!document.body || document.contentType !== "text/html") return {error: "empty"};

  const root = document.scrollingElement || document.documentElement;
  const hidesOverflow = element => /^(hidden|clip)$/.test(getComputedStyle(element).overflowY);
  const scroller = (() => {
    if (root.scrollHeight - root.clientHeight > 1 && !hidesOverflow(document.documentElement) && !hidesOverflow(document.body)) return root;
    for (let element = document.elementFromPoint(innerWidth / 2, innerHeight / 2); element && element !== document.body && element !== document.documentElement; element = element.parentElement) {
      if (/^(auto|scroll|overlay)$/.test(getComputedStyle(element).overflowY) && element.scrollHeight - element.clientHeight > 1) return element;
    }
    return root;
  })();
  const direction = request?.scroll === "up" ? "up" : "down";
  if (request?.scroll) {
    const height = scroller === root ? innerHeight : scroller.clientHeight;
    const distance = Math.round(height * 0.85) * (direction === "up" ? -1 : 1);
    (scroller === root ? window : scroller).scrollBy({top: distance, left: 0, behavior: "instant"});
    await settle();
    seen.clear();
    if (sensitive()) return {error: "sensitive"};
  }

  const range = document.createRange();
  const belowTop = (node, parent) => {
    const box = parent.getBoundingClientRect();
    if (box.bottom <= 0) return false;
    if (box.top >= 0) return true;
    range.selectNodeContents(node);
    for (const line of range.getClientRects()) if (line.bottom > 0) return true;
    return false;
  };
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const excluded = 'script, style, noscript, template, form, input, textarea, select, button, [contenteditable]:not([contenteditable="false"]), [role="textbox"]';
  const blocks = 'p, li, h1, h2, h3, h4, h5, h6, section, article, div, td, pre, blockquote';
  let text = "", lastBlock = null, visits = 0, truncated = false;
  while (walker.nextNode()) {
    if (++visits > 50000) { truncated = true; break; }
    const node = walker.currentNode, parent = node.parentElement;
    if (!parent || parent.closest(excluded) || !visible(parent)) continue;
    const value = clean(node.textContent);
    if (!value || !belowTop(node, parent)) continue;
    const block = parent.closest(blocks);
    text += (text ? (block !== lastBlock ? "\n\n" : " ") : "") + value;
    lastBlock = block;
    if (text.length > 8000) { truncated = true; break; }
  }
  text = text.slice(0, 8000).replace(/[\uD800-\uDBFF]$/, "").trim();

  const links = [], hrefs = new Set();
  let anchors = 0;
  for (const anchor of document.body.querySelectorAll("a[href]")) {
    if (links.length >= 60 || ++anchors > 5000) break;
    if (!(anchor instanceof HTMLAnchorElement) || anchor.href.length > 2048 || hrefs.has(anchor.href)) continue;
    let url;
    try { url = new URL(anchor.href); } catch { continue; }
    if (url.protocol !== "https:" || url.username || url.password) continue;
    if (!visible(anchor) || anchor.getBoundingClientRect().bottom <= 0) continue;
    const label = clean(anchor.innerText || anchor.getAttribute("aria-label") || "");
    if (!label) continue;
    hrefs.add(anchor.href);
    links.push({text: label.length > 80 ? label.slice(0, 79).replace(/[\uD800-\uDBFF]$/, "") + "…" : label, href: anchor.href});
  }

  if (!text) return {error: document.readyState === "complete" ? "empty" : "loading"};
  const top = scroller.scrollTop, end = scroller.scrollHeight - scroller.clientHeight;
  return {
    url: location.href,
    title: clean(document.title).slice(0, 240).replace(/[\uD800-\uDBFF]$/, ""),
    text,
    truncated,
    links,
    capturedAt: Date.now(),
    atEnd: direction === "up" ? top <= 1 : top >= end - 1,
  };
}
