import test from "node:test";
import assert from "node:assert/strict";
import {cleanPRLine, isPRFilesPage, prLineOnPage, PATH_BUDGET} from "./prline.js";

const HASH = "a".repeat(64);
const URL = "https://github.com/example-org/darvis/pull/12/files";

function node(tag, attributes = {}, children = []) {
  const item = {tagName: tag, attributes, children, parentElement: null};
  item.getAttribute = name => attributes[name] ?? null;
  item.contains = other => { for (let current = other; current; current = current.parentElement) if (current === item) return true; return false; };
  item.closest = selector => {
    for (let current = item; current; current = current.parentElement) {
      if (current.tagName.toLowerCase() === selector) return current;
      if (selector.startsWith(".") && selector.split(",").some(name => (current.attributes.class ?? "").split(" ").includes(name.slice(1)))) return current;
    }
    return null;
  };
  item.querySelectorAll = () => { const all = []; const walk = n => n.children.forEach(c => { all.push(c); walk(c); }); walk(item); return all.filter(c => Object.keys(c.attributes).length); };
  children.forEach(child => { child.parentElement = item; });
  return item;
}

function page({hovered = [], paths = [], url = URL} = {}) {
  globalThis.location = {href: url};
  globalThis.document = {
    querySelectorAll: selector => selector === ":hover" ? hovered
      : paths.map(path => node("div", {"data-tagsearch-path": path})),
  };
}

test("only a PR's files or changes page counts", () => {
  assert.equal(isPRFilesPage(URL), true);
  assert.equal(isPRFilesPage(URL + "#diff-" + HASH + "R3"), true);
  assert.equal(isPRFilesPage("https://github.com/o/r/pull/12/changes"), true);
  assert.equal(isPRFilesPage("https://github.com/o/r/pull/12"), false);
  assert.equal(isPRFilesPage("https://github.com/o/r/pull/12/files/abc"), false);
  assert.equal(isPRFilesPage("https://evil.example/github.com/o/r/pull/12/files"), false);
  assert.equal(isPRFilesPage("http://github.com/o/r/pull/12/files"), false);
  assert.equal(isPRFilesPage("https://github.com/settings/tokens#/pull/7/files"), false);
  assert.equal(isPRFilesPage("https://github.com/login?return_to=/r/pull/7/files"), false);
  assert.equal(isPRFilesPage(URL + "?w=1#" + "x".repeat(2100)), false);
});

test("unified view: the code cell points at the new number; a deleted line at the old one", () => {
  const code = node("td", {}, [node("span")]);
  const row = node("tr", {}, [node("td", {id: `diff-${HASH}L4`}), node("td", {id: `diff-${HASH}R5`}), code]);
  page({hovered: [row, code, code.children[0]], paths: ["src/a.swift"]});
  let read = prLineOnPage();
  assert.deepEqual(read.row, [`diff-${HASH}L4`, `diff-${HASH}R5`]);
  assert.equal(read.pointer, `diff-${HASH}R5`);
  assert.deepEqual(read.paths, ["src/a.swift"]);

  const deletedCode = node("td");
  const deleted = node("tr", {}, [node("td", {id: `diff-${HASH}L9`}), node("td"), deletedCode]);
  page({hovered: [deleted, deletedCode]});
  read = prLineOnPage();
  assert.equal(read.pointer, `diff-${HASH}L9`);
});

test("split view: the left code cell is the old side; an empty right side never borrows the left line", () => {
  const leftCode = node("td");
  const row = node("tr", {}, [node("td", {"data-line-anchor": `diff-${HASH}L7`}), leftCode, node("td", {"data-line-anchor": `diff-${HASH}R8`}), node("td")]);
  page({hovered: [row, leftCode]});
  assert.equal(prLineOnPage().pointer, `diff-${HASH}L7`);
  const rightCode = node("td");
  const deletion = node("tr", {}, [node("td", {id: `diff-${HASH}L7`}), node("td"), node("td"), rightCode]);
  page({hovered: [deletion, rightCode]});
  const read = prLineOnPage();
  assert.equal(read.pointer, null);
  assert.equal(read.pointed, true);
});

test("a review comment's Markdown table is not a diff row; links never count", () => {
  const cell = node("td", {}, [node("a", {href: `#diff-${HASH}R99`})]);
  const table = node("tr", {}, [cell]);
  node("div", {class: "comment-body markdown-body"}, [node("table", {}, [table])]);
  page({hovered: [table, cell]});
  const read = prLineOnPage();
  assert.deepEqual(read.row, []);
  assert.equal(read.pointer, null);
  const linkRow = node("tr", {}, [node("td", {}, [node("a", {href: `#diff-${HASH}R5`})])]);
  page({hovered: [linkRow, linkRow.children[0]]});
  assert.deepEqual(prLineOnPage().row, []);
});

test("the page's commit: one value read from its review forms, else none", () => {
  const one = "a".repeat(40), two = "b".repeat(40);
  const input = value => node("input", {name: "comparison_end_oid", value});
  globalThis.location = {href: URL};
  globalThis.document = {querySelectorAll: selector => selector === ":hover" ? [] : selector.startsWith("input") ? [input(one), input(one)] : []};
  assert.equal(prLineOnPage().head, one);
  globalThis.document = {querySelectorAll: selector => selector === ":hover" ? [] : selector.startsWith("input") ? [input(one), input(two)] : []};
  assert.equal(prLineOnPage().head, null);
});

test("nothing under the pointer: no row, no pointer", () => {
  page({hovered: [node("div")]});
  const read = prLineOnPage();
  assert.deepEqual(read.row, []);
  assert.equal(read.pointer, null);
});

test("clean: another tab sends nothing; a page that changed under the read is dropped; paths are capped", () => {
  const empty = {url: "", row: [], pointer: null, pointed: false, paths: [], head: null};
  assert.deepEqual(cleanPRLine({url: "https://mail.example/inbox"}, {url: "https://mail.example/inbox", paths: ["x"]}), empty);
  const read = {url: URL, row: [`diff-${HASH}R5`, "javascript:alert(1)"], pointer: `#diff-${HASH}R5`, pointed: true, paths: ["a", 7, "", "b"]};
  assert.deepEqual(cleanPRLine({url: URL}, {...read, head: "f".repeat(40)}),
    {url: URL, row: [`diff-${HASH}R5`], pointer: `diff-${HASH}R5`, pointed: true, paths: ["a", "b"], head: "f".repeat(40)});
  assert.equal(cleanPRLine({url: URL}, {...read, head: "nope"}).head, null);
  assert.deepEqual(cleanPRLine({url: URL + "#diff-" + HASH + "R9"}, read), {...empty, url: URL, changed: true});
  assert.deepEqual(cleanPRLine({url: URL}, null), {...empty, url: URL, changed: true});
  const many = Array.from({length: 200}, (_, i) => `${i}`.padStart(900, "p"));
  const capped = cleanPRLine({url: URL}, {url: URL, paths: many}).paths;
  assert.ok(capped.reduce((sum, path) => sum + path.length, 0) <= PATH_BUDGET);
  assert.ok(capped.length > 0 && capped.length < many.length);
});
