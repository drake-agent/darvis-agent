export const AMBIENT_VERSION = "0.2.4";
export const SELECTION_LIMIT = 20000;
export const ELEMENT_LIMIT = 200;
const TITLE_LIMIT = 300;
const URL_LIMIT = 2048;
export const DEFAULT_MY_APPS = [
  "http://localhost:*",
  "https://team-workspace.ai.example.com",
  "https://team-workspace.ai-dev.example.com",
  "https://team-workspace.hub-dev.example.com",
];
const PATTERN = /^(https?):\/\/([a-z0-9.-]+|\[[0-9a-f:]+\])(?::(\*|\d{1,5}))?\/?$/i;

function cut(text, limit) {
  return text.slice(0, limit).replace(/[\uD800-\uDBFF]$/, "");
}

function line(value, limit) {
  if (typeof value !== "string") return undefined;
  const text = cut(value.replace(/[\u0000-\u001f\u007f]/g, " ").replace(/\s+/g, " ").trim(), limit).trim();
  return text || undefined;
}

export function cleanPatterns(list) {
  if (!Array.isArray(list)) return [];
  return [...new Set(list.filter(item => typeof item === "string").map(item => item.trim().toLowerCase()).filter(item => PATTERN.test(item)))].slice(0, 50);
}

export function onMyApps(pageURL, patterns) {
  let url;
  try { url = new URL(pageURL); } catch { return false; }
  if (url.username || url.password) return false;
  const port = url.port || (url.protocol === "https:" ? "443" : "80");
  return cleanPatterns(patterns).some(pattern => {
    const [, scheme, host, wanted] = pattern.match(PATTERN);
    if (`${scheme}:` !== url.protocol || host !== url.hostname) return false;
    if (wanted === "*") return true;
    return (wanted ?? (scheme === "https" ? "443" : "80")) === port;
  });
}

export function ambientOnPage() {
  const roles = ["Application", "Window", "Group", "List", "Table", "Row", "Cell", "Text", "Heading", "Link", "Image", "Page", "Document"];
  const valid = /^[A-Za-z0-9_-]{1,128}$/;
  const meta = document.querySelector('meta[name="ambient-context"]');
  const optedIn = (meta?.getAttribute("content") ?? "").trim() === "0.2.4";
  const marked = document.querySelector('[data-ambient-sensitive]:not([data-ambient-sensitive="false"])');
  const active = document.activeElement;
  const inField = Boolean(active && (/^(INPUT|TEXTAREA|SELECT)$/.test(active.tagName ?? "")));
  let selection = "";
  if (!inField) selection = String(window.getSelection?.()?.toString() ?? "");
  const elements = [], roots = [];
  if (optedIn) {
    const byNode = new Map();
    for (const element of document.querySelectorAll("[data-ambient-id]")) {
      if (elements.length >= 200) break;
      const id = element.getAttribute("data-ambient-id");
      if (!valid.test(id ?? "")) continue;
      const role = element.getAttribute("data-ambient-role");
      const item = {id, role: roles.includes(role) ? role : "Group", children: []};
      const title = element.getAttribute("data-ambient-title");
      if (typeof title === "string") item.title = title;
      if (element.getAttribute("data-ambient-selected") === "true") item.selected = true;
      if (element.getAttribute("data-ambient-focused") === "true") item.focused = true;
      byNode.set(element, item);
      let parent = element.parentElement?.closest?.("[data-ambient-id]") ?? null;
      while (parent && !byNode.has(parent)) parent = parent.parentElement?.closest?.("[data-ambient-id]") ?? null;
      if (parent) byNode.get(parent).children.push(item);
      else roots.push(item);
      elements.push(item);
    }
  }
  return {url: String(location.href), optedIn, sensitiveMark: Boolean(marked), selection, elements: roots};
}

function cleanTree(items, seen, budget) {
  const out = [];
  for (const item of Array.isArray(items) ? items : []) {
    if (budget.left <= 0) break;
    if (!item || typeof item.id !== "string" || !/^[A-Za-z0-9_-]{1,128}$/.test(item.id) || seen.has(item.id)) continue;
    seen.add(item.id);
    budget.left--;
    const node = {id: item.id, role: typeof item.role === "string" ? item.role : "Group"};
    const title = line(item.title, TITLE_LIMIT);
    if (title) node.title = title;
    if (item.selected === true) node.selected = true;
    if (item.focused === true) node.focused = true;
    const children = cleanTree(item.children, seen, budget);
    if (children.length) node.children = children;
    out.push(node);
  }
  return out;
}

function keepOneFocus(nodes) {
  const holds = node => node.focused === true || (node.children ?? []).some(holds);
  let picked = false;
  for (const node of nodes) {
    if (!picked && holds(node)) {
      picked = true;
      node.focused = true;
      if (node.children) keepOneFocus(node.children);
    } else {
      delete node.focused;
      if (node.children) clearFocus(node.children);
    }
  }
  return nodes;
}

function clearFocus(nodes) {
  for (const node of nodes) { delete node.focused; if (node.children) clearFocus(node.children); }
  return nodes;
}

function pageURL(raw) {
  try {
    const url = new URL(raw);
    url.username = ""; url.password = "";
    return cut(url.href, URL_LIMIT);
  } catch { return undefined; }
}

export function buildAmbient({tab, window: win, page: read, myApps, selectionNumber = 1}) {
  if (!tab || !win || win.incognito || tab.incognito || !Number.isInteger(tab.id) || win.type !== "normal") return {sensitive: false, nodes: []};
  const page = read && typeof read.url === "string" && read.url === tab.url ? read : null;
  const document = {id: `t-${tab.id}`, role: "Document"};
  const title = line(tab.title, TITLE_LIMIT);
  if (title) document.title = title;
  const url = pageURL(tab.url);
  if (url) document.url = url;
  if (win.focused === true) document.focused = true;
  const children = [];
  const selection = typeof page?.selection === "string" ? cut(page.selection.trim(), SELECTION_LIMIT) : "";
  if (selection) children.push({id: `sel-${tab.id}-${selectionNumber}`, role: "Text", text: selection, selected: true, focused: true});
  const optedIn = page?.optedIn === true;
  if (optedIn) {
    const tree = cleanTree(page.elements, new Set([document.id, ...children.map(child => child.id)]), {left: ELEMENT_LIMIT});
    children.push(...(selection ? clearFocus(tree) : keepOneFocus(tree)));
  }
  if (children.length) document.children = children;
  if (!document.focused) clearFocus(children);
  const sensitive = !(optedIn && page?.sensitiveMark !== true && url && onMyApps(url, myApps));
  let detail;
  try { detail = new URL(url).host; } catch {}
  const display = {};
  if (title) display.title = cut(title, 80);
  if (detail) display.detail = cut(detail, 80);
  return {sensitive, display, nodes: [document]};
}
