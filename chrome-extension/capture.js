export function capturePage() {
  const visible = element => {
    if (!element || element.closest('[hidden], [inert], [aria-hidden="true"]')) return false;
    const style = getComputedStyle(element);
    return style.visibility === "visible" && style.display !== "none" && element.getClientRects().length > 0
      && element.checkVisibility({checkOpacity: true, checkVisibilityCSS: true});
  };
  if (location.protocol !== "https:") return {error: "restricted"};
  if ([...document.querySelectorAll('input[type="password"]')].some(visible)) return {error: "sensitive"};
  if (!document.body || document.contentType !== "text/html") return {error: "empty"};
  const readProduct = () => {
    const source = new URL(location.href);
    if (!["keychron.com", "www.keychron.com"].includes(source.hostname)
        || !/^\/products\/[^/]+\/?$/.test(source.pathname)) return null;
    const roots = [...document.querySelectorAll('.product-info__sticky')].filter(visible);
    if (roots.length !== 1) return null;
    const root = roots[0];
    const visibleText = (element, limit) => {
      if (!visible(element)) return null;
      const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
      const excluded = 'script, style, input, select, textarea, [contenteditable]:not([contenteditable="false"]), [role="textbox"], .visually-hidden';
      let value = '', visits = 0;
      while (walker.nextNode()) {
        if (++visits > 2000) return null;
        const node = walker.currentNode;
        if (!node.parentElement.closest(excluded) && visible(node.parentElement)) value += ' ' + node.textContent;
        if (value.length > 4096) return null;
      }
      value = value.replace(/\s+/g, ' ').trim();
      return value && value.length <= limit ? value : null;
    };
    const singleText = (parent, selector, limit) => {
      const nodes = [...parent.querySelectorAll(selector)].filter(visible);
      return nodes.length === 1 ? visibleText(nodes[0], limit) : null;
    };
    const title = singleText(root, '.product-info__title h1.product-title', 240);
    if (!title) return null;
    const groups = [...root.querySelectorAll('.product-options > variant-picker > fieldset.option-selector')].filter(visible);
    const options = groups.length <= 8 ? groups.map(group => {
      const name = singleText(group, ':scope > legend', 80);
      if (!name) return null;
      const selected = [...group.querySelectorAll('input.js-option[type="radio"]:checked')];
      const labels = selected.length === 1 ? [...(selected[0].labels ?? [])].filter(label => group.contains(label) && visible(label)) : [];
      return {name, value: labels.length === 1 ? visibleText(labels[0], 240) : null};
    }).filter(Boolean) : [];
    return {
      title,
      displayedPrice: singleText(root, '.product-info__price .price__current > .js-value', 120),
      availabilityText: singleText(root, 'product-form .product-info__add-button > button', 120),
      options: new Set(options.map(option => option.name)).size === options.length ? options : []
    };
  };
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  const excluded = 'script, style, noscript, template, form, input, textarea, select, button, [contenteditable]:not([contenteditable="false"]), [role="textbox"]';
  const blocks = 'p, li, h1, h2, h3, h4, h5, h6, section, article, div, td, pre, blockquote';
  let text = "", lastBlock = null, visits = 0, truncated = false;
  while (walker.nextNode()) {
    if (++visits > 50000) { truncated = true; break; }
    const node = walker.currentNode, parent = node.parentElement;
    if (!parent || parent.closest(excluded) || !visible(parent)) continue;
    const value = node.textContent.replace(/\s+/g, " ").trim();
    if (!value) continue;
    const block = parent.closest(blocks);
    text += (text ? (block !== lastBlock ? "\n\n" : " ") : "") + value;
    lastBlock = block;
    if (text.length > 12000) { truncated = true; break; }
  }
  text = text.slice(0, 12000).replace(/[\uD800-\uDBFF]$/, "").trim();
  if (!text) return {error: "empty"};
  return {title: document.title.slice(0, 240).replace(/[\uD800-\uDBFF]$/, ""), url: location.href, text, capturedAt: Date.now(), truncated, product: readProduct()};
}
