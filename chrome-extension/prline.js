export const PR_LINE_OPERATION = "prDiffLine";
export const PATH_LIMIT = 3000;
export const PATH_BUDGET = 60000;
const ANCHOR = /^#?(diff-[0-9a-f]{64}[LR][0-9]{1,7})$/;
export const URL_LIMIT = 2048;

export function isPRFilesPage(url) {
  if (typeof url !== "string" || url.length > URL_LIMIT) return false;
  let parsed;
  try { parsed = new URL(url); } catch { return false; }
  if (parsed.protocol !== "https:" || parsed.hostname !== "github.com" || parsed.port || parsed.username || parsed.password) return false;
  return /^\/[^/]+\/[^/]+\/pull\/[0-9]{1,9}\/(files|changes)\/?$/i.test(parsed.pathname);
}

export function prLineOnPage() {
  const anchorPattern = /^#?(diff-[0-9a-f]{64}[LR][0-9]{1,7})$/;
  const attributes = ["id", "data-line-anchor", "data-anchor"];
  function anchorOf(node) {
    if (!node || typeof node.getAttribute !== "function") return null;
    for (const name of attributes) {
      const value = node.getAttribute(name);
      const match = typeof value === "string" ? value.match(anchorPattern) : null;
      if (match) return match[1];
    }
    return null;
  }
  function anchorsIn(cell) {
    const found = [];
    const own = anchorOf(cell);
    if (own) found.push(own);
    for (const node of cell?.querySelectorAll?.("[id],[data-line-anchor],[data-anchor]") ?? []) {
      const anchor = anchorOf(node);
      if (anchor && !found.includes(anchor)) found.push(anchor);
    }
    return found;
  }
  const hovered = [...document.querySelectorAll(":hover")];
  const deepest = hovered[hovered.length - 1] ?? null;
  const inComment = deepest?.closest?.(".markdown-body,.comment-body,.js-comment-body") ?? null;
  const row = inComment ? null : (deepest?.closest?.("tr") ?? null);
  const result = {url: String(location.href), row: [], pointer: null, pointed: false, paths: []};
  if (row) {
    result.row = anchorsIn(row).slice(0, 8);
    const cells = [...(row.children ?? [])];
    let index = cells.findIndex(cell => cell === deepest || cell.contains?.(deepest));
    if (index >= 0) {
      result.pointed = true;
      const stop = cells.length >= 4 && index >= cells.length / 2 ? Math.ceil(cells.length / 2) : 0;
      for (; index >= stop; index--) {
        const anchors = anchorsIn(cells[index]);
        if (anchors.length === 1) { result.pointer = anchors[0]; break; }
        if (anchors.length > 1) break;
      }
    }
  }
  const paths = new Set();
  for (const node of document.querySelectorAll("[data-tagsearch-path],[data-path],[data-file-path]")) {
    for (const name of ["data-tagsearch-path", "data-path", "data-file-path"]) {
      const value = node.getAttribute(name);
      if (typeof value === "string" && value && value.length <= 1000) paths.add(value);
    }
    if (paths.size >= 3000) break;
  }
  result.paths = [...paths];
  const heads = new Set();
  for (const node of document.querySelectorAll('input[name="comparison_end_oid"],input[name="commit_id"],[data-end-commit-oid]')) {
    const value = node.getAttribute("value") ?? node.getAttribute("data-end-commit-oid");
    if (typeof value === "string" && /^[0-9a-f]{40}$/.test(value)) heads.add(value);
    if (heads.size > 1) break;
  }
  result.head = heads.size === 1 ? [...heads][0] : null;
  return result;
}

export function cleanPRLine(tab, read) {
  const empty = {url: "", row: [], pointer: null, pointed: false, paths: [], head: null};
  const url = typeof tab?.url === "string" ? tab.url : "";
  if (!isPRFilesPage(url)) return empty;
  if (!read || read.url !== url) return {...empty, url: url.split("#")[0], changed: true};
  const anchors = list => (Array.isArray(list) ? list : []).filter(item => typeof item === "string" && ANCHOR.test(item))
    .map(item => item.replace(/^#/, ""));
  const pointer = typeof read.pointer === "string" && ANCHOR.test(read.pointer) ? read.pointer.replace(/^#/, "") : null;
  const paths = [];
  let size = 0;
  for (const item of Array.isArray(read.paths) ? read.paths : []) {
    if (typeof item !== "string" || item.length === 0 || item.length > 1000) continue;
    if (paths.length >= PATH_LIMIT || size + item.length > PATH_BUDGET) break;
    paths.push(item); size += item.length;
  }
  const head = typeof read.head === "string" && /^[0-9a-f]{40}$/.test(read.head) ? read.head : null;
  return {url, row: anchors(read.row).slice(0, 8), pointer, pointed: read.pointed === true, paths, head};
}
