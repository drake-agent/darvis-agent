import test from 'node:test';
import assert from 'node:assert/strict';

function articlePage(title) {
  const style = {visibility: 'visible', display: 'block'};
  const paragraph = {closest: () => null, getClientRects: () => [{}], checkVisibility: () => true, style};
  const nodes = [{textContent: '본문입니다.', parentElement: paragraph}];
  const document = {title, body: {}, contentType: 'text/html', querySelectorAll: () => [],
    createTreeWalker: () => {
      let index = -1;
      return {nextNode: () => ++index < nodes.length, get currentNode() { return nodes[index]; }};
    }};
  Object.assign(globalThis, {document, NodeFilter: {SHOW_TEXT: 4}, getComputedStyle: element => element.style,
    location: {protocol: 'https:', href: 'https://news.example.com/article'}});
}

test('a tab read whose title is cut on an emoji drops the whole emoji, so the reply stays valid JSON for the Mac', async () => {
  const {capturePage} = await import('./capture.js');
  articlePage('제'.repeat(239) + '📰 속보');
  const page = capturePage();
  assert.equal(page.text, '본문입니다.');
  assert.equal(page.title, '제'.repeat(239));
  assert.doesNotMatch(JSON.stringify(page), /\\ud[89a-f][0-9a-f]{2}/i);
});
