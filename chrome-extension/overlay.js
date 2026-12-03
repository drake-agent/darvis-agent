export async function missionOverlay(command) {
  const key = "__darvisMissionOverlay";
  const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches;
  const clean = (value, limit) => typeof value === "string"
    ? value.replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim().slice(0, limit).replace(/[\uD800-\uDBFF]$/, "").trim()
    : "";
  const css = `
    * { box-sizing: border-box; user-select: none; -webkit-user-select: none; }
    [hidden] { display: none !important; }
    .banner { position: fixed; top: 0; left: 0; right: 0; height: 32px; display: flex; align-items: center; gap: 8px;
      padding: 0 8px 0 12px; background: #14131D; color: #E8E8F0; white-space: nowrap; pointer-events: none;
      font: 500 12.5px/32px -apple-system, BlinkMacSystemFont, "Apple SD Gothic Neo", "Segoe UI", sans-serif;
      -webkit-font-smoothing: antialiased; box-shadow: 0 1px 0 rgba(232, 232, 240, .08), 0 6px 18px rgba(0, 0, 0, .22); }
    .dot { flex: none; width: 7px; height: 7px; border-radius: 50%; background: #E8E8F0; animation: pulse 1.6s ease-in-out infinite; }
    .lead { flex: none; }
    .lead::before, .note::before, .count::before, .stop::before, .chip::before { content: attr(data-text); }
    .banner.has-note .lead::after { content: "·"; margin-left: 8px; opacity: .5; }
    .notes { position: relative; flex: 1 1 auto; min-width: 0; height: 32px; }
    .note { position: absolute; inset: 0; overflow: hidden; text-overflow: ellipsis; color: rgba(232, 232, 240, .82);
      opacity: 0; transition: opacity .22s ease; }
    .note.on { opacity: 1; }
    .count { flex: none; font-variant-numeric: tabular-nums; color: rgba(232, 232, 240, .82); }
    .count[data-text=""] { display: none; }
    .stop { flex: none; pointer-events: auto; height: 22px; padding: 0 10px; border-radius: 999px; cursor: pointer;
      border: 1px solid rgba(232, 232, 240, .38); background: transparent; color: #E8E8F0;
      font: inherit; font-size: 12px; font-weight: 600; line-height: 20px; }
    .stop:hover { background: rgba(232, 232, 240, .12); }
    .stop:focus-visible { outline: 2px solid #E8E8F0; outline-offset: 2px; }
    .stop:disabled { cursor: default; opacity: .6; }
    .cursor { position: fixed; left: 0; top: 0; pointer-events: none; will-change: transform;
      transition: transform .45s ease-out; filter: drop-shadow(0 2px 4px rgba(0, 0, 0, .3)); }
    .cursor svg { display: block; width: 18px; height: 22px; }
    .chip, .tag { background: #14131D; color: #E8E8F0; border: 1px solid rgba(232, 232, 240, .22); border-radius: 999px;
      padding: 0 7px; white-space: nowrap; font: 600 11px/18px -apple-system, BlinkMacSystemFont, "Apple SD Gothic Neo", "Segoe UI", sans-serif;
      -webkit-font-smoothing: antialiased; }
    .chip { position: absolute; left: 14px; top: 18px; }
    .tag { position: fixed; left: 0; top: 0; max-width: 240px; overflow: hidden; text-overflow: ellipsis; pointer-events: none;
      box-shadow: 0 2px 8px rgba(0, 0, 0, .25); opacity: 0; transition: opacity .2s ease; }
    .tag.on { opacity: 1; }
    .tag::before { content: "● " attr(data-text); }
    @keyframes pulse { 0%, 100% { opacity: 1; transform: scale(1); } 50% { opacity: .35; transform: scale(.72); } }
    @media (prefers-reduced-motion: reduce) { .dot { animation: none; } .cursor, .note, .tag { transition: none; } }
  `;

  const install = () => {
    const host = document.createElement("div");
    host.style.cssText = "all: initial !important; display: block !important; position: fixed !important; inset: 0 !important;"
      + " z-index: 2147483647 !important; pointer-events: none !important; contain: strict !important;"
      + " visibility: visible !important; opacity: 1 !important;";
    const root = host.attachShadow({mode: "closed"});
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(css);
    root.adoptedStyleSheets = [sheet];
    const make = (tag, className, parent) => {
      const element = document.createElement(tag);
      element.className = className;
      parent.append(element);
      return element;
    };
    const banner = make("div", "banner", root);
    make("span", "dot", banner);
    make("span", "lead", banner).dataset.text = "Darvis가 이 창을 쓰고 있어요";
    const notes = make("span", "notes", banner);
    const layers = [make("span", "note", notes), make("span", "note", notes)];
    const count = make("span", "count", banner);
    count.dataset.text = "";
    const stop = make("button", "stop", banner);
    stop.type = "button";
    const cursor = make("div", "cursor", root);
    cursor.setAttribute("aria-hidden", "true");
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("viewBox", "0 0 18 22");
    const arrow = document.createElementNS("http://www.w3.org/2000/svg", "path");
    arrow.setAttribute("d", "M1.5 1.5v16.2l4.3-4.1 3 6.6 2.7-1.2-3-6.5h6z");
    arrow.setAttribute("fill", "#14131D");
    arrow.setAttribute("stroke", "#E8E8F0");
    arrow.setAttribute("stroke-width", "1.3");
    arrow.setAttribute("stroke-linejoin", "round");
    svg.append(arrow);
    cursor.append(svg);
    make("span", "chip", cursor).dataset.text = "Darvis";
    const tagLayer = make("div", "tags", root);
    tagLayer.setAttribute("aria-hidden", "true");

    const overlay = {host, note: null, front: 0, tags: [], frame: 0, releaseTimer: 0};
    const setStopping = on => {
      stop.disabled = on;
      stop.dataset.text = on ? "멈추는 중" : "중지";
      stop.setAttribute("aria-label", stop.dataset.text);
    };
    const setNote = text => {
      if (text === overlay.note) return;
      overlay.note = text;
      const next = layers[1 - overlay.front], previous = layers[overlay.front];
      next.dataset.text = text;
      next.classList.add("on");
      previous.classList.remove("on");
      overlay.front = 1 - overlay.front;
      banner.classList.toggle("has-note", Boolean(text));
    };
    const moveCursor = (x, y) => {
      cursor.style.transform = `translate(${Math.round(x)}px, ${Math.round(y)}px)`;
    };
    const placeTag = entry => {
      const boxes = [...entry.range.getClientRects()].filter(box => box.width > 0 || box.height > 0);
      const last = boxes.at(-1);
      entry.tag.hidden = !last;
      if (!last) return;
      const width = entry.tag.offsetWidth, height = entry.tag.offsetHeight || 20;
      let x = last.right + 8, y = last.top + (last.height - height) / 2;
      if (x + width > innerWidth - 8) {
        x = Math.max(8, Math.min(boxes[0].left, innerWidth - width - 8));
        y = boxes[0].top - height - 4;
        if (y < 36) y = last.bottom + 4;
      }
      entry.tag.style.transform = `translate(${Math.round(x)}px, ${Math.round(y)}px)`;
    };
    const relayout = () => {
      overlay.frame = 0;
      overlay.tags.forEach(placeTag);
    };
    const schedule = () => { if (!overlay.frame) overlay.frame = requestAnimationFrame(relayout); };
    addEventListener("scroll", schedule, {capture: true, passive: true});
    addEventListener("resize", schedule, {passive: true});
    stop.addEventListener("click", event => {
      if (!event.isTrusted || stop.disabled) return;
      setStopping(true);
      try { chrome.runtime.sendMessage({type: "missionStop"}).catch(() => {}); } catch {}
    });

    overlay.sync = next => {
      clearTimeout(overlay.releaseTimer);
      banner.hidden = false;
      cursor.hidden = false;
      stop.hidden = false;
      setNote(clean(next.note, 120));
      const label = clean(next.countLabel, 12);
      count.dataset.text = Number.isInteger(next.count) ? `${next.count} ${label}`.trim() : "";
      setStopping(next.stopping === true);
    };
    overlay.release = next => {
      overlay.sync(next);
      stop.hidden = true;
      overlay.releaseTimer = setTimeout(() => { banner.hidden = true; cursor.hidden = true; }, 4000);
    };
    overlay.find = quote => {
      const needle = quote.replace(/\s+/g, "");
      if (!needle) return null;
      const seen = new Map();
      const visible = element => {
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
      const excluded = 'script, style, noscript, template, form, input, textarea, select, button, [contenteditable]:not([contenteditable="false"]), [role="textbox"]';
      const space = /\s/;
      const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
      const nodes = [], owners = [], offsets = [];
      let joined = "", visits = 0;
      while (walker.nextNode()) {
        if (++visits > 50000 || joined.length > 300000) break;
        const node = walker.currentNode, parent = node.parentElement;
        if (!parent || parent.closest(excluded) || !visible(parent)) continue;
        const data = node.data;
        for (let index = 0; index < data.length; index++) {
          if (space.test(data[index])) continue;
          joined += data[index];
          owners.push(nodes.length);
          offsets.push(index);
        }
        nodes.push(node);
      }
      let first = null;
      for (let at = joined.indexOf(needle), tries = 0; at >= 0 && tries < 20; at = joined.indexOf(needle, at + 1), tries++) {
        const end = at + needle.length - 1;
        const range = document.createRange();
        range.setStart(nodes[owners[at]], offsets[at]);
        range.setEnd(nodes[owners[end]], offsets[end] + 1);
        first ??= range;
        if (range.getBoundingClientRect().bottom > 0) return range;
      }
      return first;
    };
    overlay.mark = async next => {
      overlay.sync(next);
      const range = overlay.find(clean(next.quote, 80));
      if (!range) return false;
      range.startContainer.parentElement.scrollIntoView({block: "center", inline: "nearest", behavior: "instant"});
      const box = [...range.getClientRects()].find(line => line.width > 0 && line.height > 0);
      if (!box || box.bottom <= 0 || box.top >= innerHeight || box.right <= 0 || box.left >= innerWidth) return false;
      moveCursor(box.left - 3, box.top + box.height / 2);
      if (!reduced()) await new Promise(resolve => setTimeout(resolve, 450));
      const tag = make("span", "tag", tagLayer);
      tag.dataset.text = clean(next.label, 60);
      const entry = {range, tag};
      overlay.tags.push(entry);
      while (overlay.tags.length > 12) overlay.tags.shift().tag.remove();
      placeTag(entry);
      void tag.offsetWidth;
      tag.classList.add("on");
      return true;
    };
    overlay.teardown = () => {
      removeEventListener("scroll", schedule, {capture: true});
      removeEventListener("resize", schedule);
      cancelAnimationFrame(overlay.frame);
      clearTimeout(overlay.releaseTimer);
      host.remove();
    };

    moveCursor(innerWidth / 2 - 40, 72);
    setStopping(false);
    return overlay;
  };

  const current = globalThis[key];
  if (command.action === "remove") {
    current?.teardown();
    delete globalThis[key];
    return {removed: true};
  }
  const overlay = current ?? install();
  globalThis[key] = overlay;
  if (!overlay.host.isConnected) document.documentElement.append(overlay.host);
  if (command.action === "mark") return {marked: await overlay.mark(command)};
  if (command.action === "release") { overlay.release(command); return {released: true}; }
  overlay.sync(command);
  return {shown: true};
}
