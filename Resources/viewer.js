// Peek's viewer page. Swift calls window.Peek.*; the page talks back with
// webkit.messageHandlers.peek.postMessage({type, ...}).
(() => {
  'use strict';
  const post = (m) => window.webkit?.messageHandlers?.peek?.postMessage(m);
  const $ = (s) => document.querySelector(s);
  let scroller, doc, heads, headsList, findBox, findInput, fade, base;
  let mode = 'peek';
  let headings = [];

  // ── Markdown ────────────────────────────────────────────────
  const md = window.markdownit({
    html: true,
    linkify: true,
    highlight(code, lang) {
      lang = (lang || '').toLowerCase();
      if (lang && window.hljs?.getLanguage(lang)) {
        try {
          return '<pre class="hljs"><code>' + hljs.highlight(code, { language: lang, ignoreIllegals: true }).value + '</code></pre>';
        } catch (_) { /* plain below */ }
      }
      return '';
    },
  });

  // GitHub-style heading ids ("C++" -> "c", repeats get -1, -2), so links written for GitHub work.
  const slug = (t) => t.toLowerCase().trim().replace(/[^\p{L}\p{N}\p{M} _-]/gu, '').replace(/ /g, '-');
  md.core.ruler.push('peek_ids', (state) => {
    const seen = {};
    const toks = state.tokens;
    for (let i = 0; i < toks.length; i++) {
      if (toks[i].type !== 'heading_open') continue;
      const inline = toks[i + 1];
      const text = (inline.children || []).filter((c) => c.type === 'text' || c.type === 'code_inline')
        .map((c) => c.content).join('');
      let id = slug(text);
      const n = seen[id] || 0;
      seen[id] = n + 1;
      if (n) id += '-' + n;
      toks[i].attrSet('id', id);
    }
  });

  function stripFrontMatter(src) {
    const m = src.match(/^---\r?\n[\s\S]*?\r?\n(?:---|\.\.\.)\s*(?:\r?\n|$)/);
    return m ? src.slice(m[0].length) : src;
  }

  // "- [ ] x" / "- [x] x" -> checkboxes
  function taskLists() {
    for (const li of doc.querySelectorAll('li')) {
      const first = li.firstChild?.nodeType === 3 ? li.firstChild : li.firstElementChild?.tagName === 'P' ? li.firstElementChild.firstChild : null;
      if (!first || first.nodeType !== 3) continue;
      const m = first.data.match(/^\[([ xX])\]\s/);
      if (!m) continue;
      first.data = first.data.slice(m[0].length);
      const box = document.createElement('input');
      box.type = 'checkbox';
      box.disabled = true;
      box.checked = m[1] !== ' ';
      first.parentNode.insertBefore(box, first);
      li.classList.add('task');
    }
  }

  function render(src, info) {
    const keep = info.keepScroll ? scroller.scrollTop : 0;
    base.href = info.base;
    doc.innerHTML = md.render(stripFrontMatter(src.replace(/^﻿/, '')));
    hits = []; hitIndex = -1; hitQuery = '';
    taskLists();
    $('#name').textContent = info.name;
    $('#dir').textContent = info.dir;
    $('#edit-label').textContent = 'Edit in ' + (info.editor || 'Zed');
    document.title = info.name;
    buildHeadings();
    if (info.keepScroll) scroller.scrollTop = keep;
    else if (info.hash) jump(info.hash, false);
    else scroller.scrollTop = 0;
    onScroll();
    post({ type: 'rendered' });
  }

  // ── Headings popover ────────────────────────────────────────
  function buildHeadings() {
    headings = [...doc.querySelectorAll('h1, h2, h3')];
    const top = Math.min(...headings.map((h) => +h.tagName[1]), 9);
    headsList.replaceChildren(...headings.map((h) => {
      const a = document.createElement('a');
      a.href = '#' + h.id;
      a.textContent = h.textContent;
      const depth = +h.tagName[1] - top;
      if (depth === 1) a.className = 'sub';
      if (depth >= 2) a.className = 'sub2';
      return a;
    }));
    $('#b-heads').hidden = headings.length < 2;
  }

  function toggleHeadings(open) {
    const show = open ?? heads.hidden;
    if (show && headings.length < 2) return;
    heads.hidden = !show;
    $('#b-heads').setAttribute('aria-pressed', String(show));
    if (show) markCurrent();
  }

  function markCurrent() {
    let cur = -1;
    const y = scroller.scrollTop + 24;
    headings.forEach((h, i) => { if (h.offsetTop <= y) cur = i; });
    [...headsList.children].forEach((a, i) => a.classList.toggle('current', i === cur));
  }

  function jump(id, smooth = true) {
    const el = document.getElementById(id) || document.getElementsByName(id)[0];
    if (!el) return;
    scroller.scrollTo({ top: Math.max(0, el.offsetTop - 16), behavior: smooth ? 'smooth' : 'auto' });
  }

  function onScroll() {
    const atEnd = scroller.scrollTop + scroller.clientHeight >= scroller.scrollHeight - 4;
    fade.classList.toggle('off', atEnd);
    if (!heads.hidden) markCurrent();
  }

  // ── Find ────────────────────────────────────────────────────
  function openFind() {
    findBox.hidden = false;
    findInput.focus();
    findInput.select();
  }
  function closeFind() {
    findBox.hidden = true;
    clearMarks();
    scroller.focus();
  }
  // Every match is wrapped in <mark class="hit">; Enter / Shift-Enter step through them.
  let hits = [], hitIndex = -1, hitQuery = '';
  function clearMarks() {
    for (const m of doc.querySelectorAll('mark.hit')) m.replaceWith(...m.childNodes);
    doc.normalize();
    hits = []; hitIndex = -1; hitQuery = '';
  }
  function markAll(q) {
    clearMarks();
    hitQuery = q;
    if (!q) return;
    const needle = q.toLowerCase();
    const walker = document.createTreeWalker(doc, NodeFilter.SHOW_TEXT);
    const nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    for (const node of nodes) {
      const text = node.data.toLowerCase();
      let at = text.indexOf(needle);
      if (at < 0) continue;
      let cur = node;
      let offset = 0;
      while (at >= 0) {
        const match = cur.splitText(at - offset);
        const rest = match.splitText(q.length);
        const mark = document.createElement('mark');
        mark.className = 'hit';
        match.replaceWith(mark);
        mark.appendChild(match);
        hits.push(mark);
        offset = at + q.length;
        cur = rest;
        at = text.indexOf(needle, offset);
      }
    }
  }
  function findNext(backwards) {
    const q = findInput.value;
    if (q !== hitQuery) markAll(q);
    if (!hits.length) { findInput.classList.toggle('none', !!q); return; }
    findInput.classList.remove('none');
    hits[hitIndex]?.classList.remove('cur');
    hitIndex = (hitIndex + (backwards ? -1 : 1) + hits.length) % hits.length;
    const m = hits[hitIndex];
    m.classList.add('cur');
    const top = m.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop;
    scroller.scrollTo({ top: Math.max(0, top - scroller.clientHeight / 3) });
  }

  // ── Theme ───────────────────────────────────────────────────
  const hex = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
  const toHex = (c) => '#' + c.map((v) => Math.round(Math.min(255, Math.max(0, v))).toString(16).padStart(2, '0')).join('');
  const mix = (a, b, t) => { const x = hex(a), y = hex(b); return toHex(x.map((v, i) => v * (1 - t) + y[i] * t)); };
  const lum = (h) => {
    const [r, g, b] = hex(h).map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; });
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  };
  const contrast = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
  // Same hue, nudged toward the text colour until small text is readable (4.5:1).
  const readable = (c, bg, fg, min = 4.5) => {
    for (let t = 0; t <= 1; t += 0.05) { const m = mix(c, fg, t); if (contrast(m, bg) >= min) return m; }
    return fg;
  };

  function theme(p, systemMode) {
    const root = document.documentElement;
    const vars = ['--bg', '--panel', '--raised', '--code', '--line', '--fg', '--muted', '--accent', '--accent-soft',
      '--kw', '--str', '--num', '--fn', '--type', '--bi', '--cmt'];
    if (!p) {
      vars.forEach((v) => root.style.removeProperty(v));
      root.classList.remove('themed');
      root.classList.toggle('dark', systemMode === 'dark');
      return;
    }
    const dark = p.mode === 'dark';
    const bg = p.background, fg = p.foreground;
    const set = {
      '--bg': bg,
      '--panel': mix(bg, fg, 0.04),
      '--raised': dark ? mix(bg, fg, 0.06) : mix(bg, '#ffffff', 0.55),
      '--code': mix(bg, fg, dark ? 0.08 : 0.06),
      '--line': mix(bg, fg, dark ? 0.16 : 0.14),
      '--fg': fg,
      '--muted': readable(p.muted, bg, fg),
      '--accent': readable(p.accent, bg, fg),
      '--accent-soft': mix(bg, p.accent, dark ? 0.28 : 0.22),
      '--kw': readable(p.magenta, bg, fg),
      '--str': readable(p.green, bg, fg),
      '--num': readable(p.orange, bg, fg),
      '--fn': readable(p.blue, bg, fg),
      '--type': readable(p.yellow, bg, fg),
      '--bi': readable(p.cyan, bg, fg),
      '--cmt': readable(p.muted, bg, fg),
    };
    for (const [k, v] of Object.entries(set)) root.style.setProperty(k, v);
    root.classList.add('themed');
    root.classList.toggle('dark', dark);
    root.style.colorScheme = dark ? 'dark' : 'light';
  }

  // ── Keys ────────────────────────────────────────────────────
  function onKey(e) {
    if (e.target === findInput) {
      if (e.key === 'Escape') { closeFind(); e.preventDefault(); }
      else if (e.key === 'Enter') { findNext(e.shiftKey); e.preventDefault(); }
      return;
    }
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const page = scroller.clientHeight;
    const by = (dy) => scroller.scrollBy({ top: dy, behavior: 'auto' });
    switch (e.key) {
      case 'Escape':
        if (!heads.hidden) toggleHeadings(false);
        else if (!findBox.hidden) closeFind();
        else if (mode === 'peek') post({ type: 'close' });
        break;
      case 'j': case 'ArrowDown': by(64); break;
      case 'k': case 'ArrowUp': by(-64); break;
      case 'd': by(page / 2); break;
      case 'u': by(-page / 2); break;
      case ' ': by(e.shiftKey ? -page * 0.9 : page * 0.9); break;
      case 'g': scroller.scrollTo({ top: 0 }); break;
      case 'G': scroller.scrollTo({ top: scroller.scrollHeight }); break;
      case 't': toggleHeadings(); break;
      case '/': openFind(); break;
      default: return;
    }
    e.preventDefault();
  }

  function onClick(e) {
    const a = e.target.closest('a');
    if (!a) {
      if (!heads.hidden && !e.target.closest('#heads, #b-heads')) toggleHeadings(false);
      return;
    }
    e.preventDefault();
    const href = a.getAttribute('href') || '';
    if (href.startsWith('#')) {
      jump(decodeURIComponent(href.slice(1)));
      if (a.closest('#heads')) toggleHeadings(false);
      return;
    }
    post({ type: 'open', url: a.href });
  }

  document.addEventListener('DOMContentLoaded', () => {
    scroller = $('#scroller');
    doc = $('#doc');
    heads = $('#heads');
    headsList = $('#heads-list');
    findBox = $('.find');
    findInput = $('#find');
    fade = $('.fade');
    base = document.querySelector('base');
    scroller.addEventListener('scroll', onScroll, { passive: true });
    document.addEventListener('keydown', onKey);
    document.addEventListener('click', onClick);
    findInput.addEventListener('input', () => findNext(false));
    $('#b-heads').addEventListener('click', () => toggleHeadings());
    $('#b-edit').addEventListener('click', () => post({ type: 'edit' }));
    $('#b-expand').addEventListener('click', () => post({ type: 'expand' }));
    $('#b-close').addEventListener('click', () => post({ type: 'close' }));
    new ResizeObserver(onScroll).observe(scroller);
    post({ type: 'ready' });
  });

  window.Peek = {
    render,
    theme,
    mode(m) { mode = m; document.body.dataset.mode = m; },
    focus() { (findBox && !findBox.hidden ? findInput : scroller)?.focus(); },
    find: openFind,
    toggleHeadings: () => toggleHeadings(),
  };
})();
