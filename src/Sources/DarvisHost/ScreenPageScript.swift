import Foundation

enum ScreenPageScript {
    static let inspect = #"""
    (() => {
      const root = document.querySelector('main,article,[role=main]') || document.body;
      if (!root) throw Error('본문 없음');
      const visible = e => {
        for (let p=e; p; p=p.parentElement) {
          const ps=getComputedStyle(p);
          if (ps.display==='none' || ps.visibility==='hidden' || Number(ps.opacity)===0) return false;
          if (p.tagName==='DETAILS' && !p.open && !p.querySelector(':scope > summary')?.contains(e)) return false;
        }
        const s = getComputedStyle(e), r = e.getBoundingClientRect();
        return s.display !== 'none' && s.visibility !== 'hidden' && Number(s.opacity) !== 0 && r.width > 0 && r.height > 0;
      };
      if ([...document.querySelectorAll('input[type=password],input[autocomplete=one-time-code]')].some(visible)) throw Error('인증 화면은 읽지 않습니다');
      const skip = 'script,style,noscript,template,nav,header,footer,aside,form,input,textarea,select,button,[aria-hidden=true],[hidden]';
      const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
      let node, nodes = 0, words = 0;
      const regions = [], images = [], occluded = [], issues = [];
      const w = innerWidth, h = innerHeight, sy = scrollY;
      function box(r) { return {x:r.left, y:r.top + sy, width:r.width, height:r.height}; }
      while (node = walker.nextNode()) {
        const index = ++nodes, e = node.parentElement;
        if (nodes > 30000) throw Error('본문 노드 한도 초과');
        if (!e || e.closest(skip) || !visible(e) || !node.textContent.trim()) continue;
        const all = document.createRange(); all.selectNodeContents(node);
        const nr = all.getBoundingClientRect();
        if (nr.bottom <= 0 || nr.top >= h) continue;
        let line = null;
        const flush = () => { if (line) { regions.push(line); line = null; } };
        for (const m of node.textContent.matchAll(/\S+/gu)) {
          if (++words > 40000) throw Error('화면 글자 분할 한도 초과');
          const range = document.createRange(); range.setStart(node,m.index); range.setEnd(node,m.index+m[0].length);
          const r = range.getBoundingClientRect();
          if (r.left < 0 || r.right > w) { issues.push('가로 화면 밖으로 잘린 글'); flush(); continue; }
          if (r.top < 0 || r.bottom > h || r.width <= 0) { flush(); continue; }
          const hit = document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
          if (hit && hit !== e && !e.contains(hit) && !hit.contains(e)) { occluded.push({key:index+':'+m.index,text:m[0],...box(r)}); flush(); continue; }
          if (!line || Math.abs(line.y - (r.top+sy)) > 3) {
            flush(); line = {key:index+':'+m.index,text:m[0],...box(r)};
          } else { line.text += ' '+m[0]; line.width = r.right-line.x; }
        }
        flush();
      }
      for (const [index,e] of [...root.querySelectorAll('img,canvas,svg,iframe,video,object,embed')].entries()) {
        if (e.closest(skip) || !visible(e)) continue;
        const r=e.getBoundingClientRect();
        if (r.bottom <= 0 || r.top >= h || r.width < 40 || r.height < 24) continue;
        if (e.tagName==='IMG' && e.getAttribute('alt')==='') continue;
        if (['IFRAME','VIDEO','OBJECT','EMBED'].includes(e.tagName)) { issues.push('지원하지 않는 내장 화면'); continue; }
        if (e.tagName==='IMG' && (!e.complete || e.naturalWidth===0)) { issues.push('이미지 로딩 미완료'); continue; }
        const top=Math.max(0,r.top), bottom=Math.min(h,r.bottom);
        images.push({key:'image:'+index,x:Math.max(0,r.left),y:top+sy,width:Math.min(w,r.right)-Math.max(0,r.left),height:bottom-top});
      }
      for (const e of root.querySelectorAll('main,article,section,div,pre')) {
        if (e.closest(skip) || !visible(e)) continue;
        const s=getComputedStyle(e),r=e.getBoundingClientRect();
        if (r.bottom>0 && r.top<h && s.backgroundImage.includes('url(')) issues.push('배경 이미지 안의 내용은 확인하지 못함');
        if (r.bottom>0 && r.top<h && ((e.scrollHeight>e.clientHeight+4 && ['auto','scroll'].includes(s.overflowY)) || (e.scrollWidth>e.clientWidth+4 && ['auto','scroll'].includes(s.overflowX)))) issues.push('별도 스크롤 영역: 일부 내용 미확인');
      }
      return JSON.stringify({url:location.href,title:document.title,y:sy,height:h,width:w,total:Math.max(root.scrollHeight,document.documentElement.scrollHeight),regions,images,occluded,issues:[...new Set(issues)]});
    })()
    """#
}
