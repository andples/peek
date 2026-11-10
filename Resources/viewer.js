// Peek's viewer page. Swift calls window.Peek.*; the page talks back with
// webkit.messageHandlers.peek.postMessage({type, ...}).
(() => {
  'use strict';
  const post = (m) => window.webkit?.messageHandlers?.peek?.postMessage(m);
  const $ = (s) => document.querySelector(s);
  let recentBox, recentList, keysBox, keysList;
  let scroller, doc, heads, headsList, findBox, findInput, fade, base;
  let mode = 'peek';
  let smooth = true;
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
    glide.stop();
    const keep = info.keepScroll ? scroller.scrollTop : 0;
    base.href = info.base;
    doc.innerHTML = md.render(stripFrontMatter(src.replace(/^﻿/, '')));
    hits = []; hitIndex = -1; hitQuery = '';
    delete document.body.dataset.empty;
    current = info.path || '';
    toggleRecent(false);
    taskLists();
    $('#name').textContent = info.name;
    $('#dir').textContent = info.dir;
    $('#edit-label').textContent = 'Edit in ' + (info.editor || 'Zed');
    if ('smooth' in info) smooth = info.smooth;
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
    if (show) toggleRecent(false);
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

  // ── Recent files ────────────────────────────────────────────
  // Swift sends the list (newest first) after every open; the file on screen is left out.
  let recent = [], current = '';
  const others = () => recent.filter((f) => f.path !== current).slice(0, 9);

  function fileLink(f, i) {
    const a = document.createElement('a');
    a.href = '#';
    a.className = 'file';
    a.dataset.path = f.path;
    a.title = f.path;
    const n = document.createElement('span');
    n.className = 'n';
    n.textContent = String(i + 1);
    const what = document.createElement('span');
    what.className = 'what';
    const nm = document.createElement('span');
    nm.className = 'nm';
    nm.textContent = f.name;
    const dr = document.createElement('span');
    dr.className = 'dr';
    dr.textContent = f.dir;
    what.append(nm, dr);
    a.append(n, what);
    return a;
  }

  function setRecent(list) {
    recent = list || [];
    const items = others();
    if (items.length) recentList.replaceChildren(...items.map(fileLink));
    else {
      const e = document.createElement('div');
      e.className = 'empty';
      e.textContent = 'Nothing else yet. Files you open in Peek show up here.';
      recentList.replaceChildren(e);
    }
    if (document.body.dataset.empty !== undefined) home(recent);
  }

  function toggleRecent(open) {
    const show = open ?? recentBox.hidden;
    if (show) toggleHeadings(false);
    recentBox.hidden = !show;
    $('#b-recent').setAttribute('aria-pressed', String(show));
  }

  function openRecent(i) {
    const list = document.body.dataset.empty !== undefined ? recent : others();
    if (list[i]) post({ type: 'openPath', path: list[i].path });
  }

  // No file open (Peek started on its own): the recent files are the page.
  function home(list) {
    recent = list || recent;
    current = '';
    document.body.dataset.empty = '';
    $('#name').textContent = 'Peek';
    $('#dir').textContent = '';
    document.title = 'Peek';
    const wrap = document.createElement('div');
    wrap.className = 'home';
    const h = document.createElement('h1');
    h.textContent = recent.length ? 'Recent' : 'Nothing opened yet';
    wrap.append(h, ...recent.slice(0, 9).map(fileLink));
    const actions = document.createElement('p');
    actions.className = 'actions';
    const open = document.createElement('button');
    open.type = 'button';
    open.className = 'pill';
    open.id = 'b-open';
    open.textContent = 'Open a file…';
    const key = document.createElement('span');
    key.className = 'key';
    key.textContent = '⌘O';
    open.append(key);
    actions.append(open);
    wrap.append(actions);
    doc.replaceChildren(wrap);
    headings = [];
    toggleRecent(false);
    toggleHeadings(false);
    scroller.scrollTop = 0;
    onScroll();
    post({ type: 'rendered' });
  }

  function jump(id, anim = smooth) {
    const el = document.getElementById(id) || document.getElementsByName(id)[0];
    if (!el) return;
    glide.to(el.offsetTop - 16, anim);
  }

  // ── Scrolling ───────────────────────────────────────────────
  // Jumps (ctrl-d, gg, headings...) ease to where they're going, and pressing again mid-way
  // carries on from the target. Tapping j/k moves a step; holding it glides at a steady
  // speed that eases in and out. `scroll = "instant"` in config.toml turns all of it off.
  const glide = (() => {
    const SPEED = 1300;   // px/s while j/k is held
    const STEP = 72;      // px per tap
    let pos = 0, target = null, dir = 0, vel = 0, raf = 0, last = 0, holdTimer = 0;
    const clamp = (y) => Math.max(0, Math.min(scroller.scrollHeight - scroller.clientHeight, y));
    function frame(t) {
      const dt = last ? Math.min(40, t - last) : 16;
      last = t;
      if (Math.abs(scroller.scrollTop - pos) > 2) pos = scroller.scrollTop; // trackpad moved it
      vel += (dir * SPEED - vel) * (1 - Math.exp(-dt / (dir ? 90 : 70)));
      if (target !== null) {
        target = clamp(target);
        pos += (target - pos) * (1 - Math.exp(-dt / 65));
        if (Math.abs(target - pos) < 0.5) { pos = target; target = null; }
      }
      pos = clamp(pos + vel * dt / 1000);
      scroller.scrollTop = pos;
      if (target !== null || dir || Math.abs(vel) > 3) raf = requestAnimationFrame(frame);
      else { raf = 0; last = 0; vel = 0; }
    }
    function run() {
      if (raf) return;
      pos = scroller.scrollTop;
      raf = requestAnimationFrame(frame);
    }
    function to(y, anim = smooth) {
      if (!anim) { stop(); scroller.scrollTop = clamp(y); return; }
      target = clamp(y);
      run();
    }
    function by(dy) { to((target ?? scroller.scrollTop) + dy); }
    function hold(d) {          // j/k pressed: one step now, gliding if still held
      if (!smooth) { by(d * STEP); return; }
      clearTimeout(holdTimer);
      by(d * STEP);
      holdTimer = setTimeout(() => { target = null; dir = d; run(); }, 160);
    }
    function release() { clearTimeout(holdTimer); dir = 0; }
    function stop() { release(); target = null; vel = 0; if (raf) cancelAnimationFrame(raf); raf = 0; last = 0; }
    return { to, by, hold, release, stop };
  })();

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
    glide.to(top - scroller.clientHeight / 3);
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
  // ── Keys: vim-style, laid out like the Zed config's (space is the leader) ──
  // Two-key sequences (`gg`, `space o`) wait up to a second for the second key.
  const KEYS = [
    ['esc  q', 'close (or the open list / find)'],
    ['j  k', 'scroll'],
    ['ctrl-d  ctrl-u', 'half a page down / up'],
    ['ctrl-f  ctrl-b', 'a page down / up'],
    ['gg  G', 'top / bottom'],
    ['/', 'find; Enter, then n / N for next / previous'],
    ['i', 'edit in Zed (also ⌘E)'],
    ['space o  space f', 'recent files; 1–9 opens one'],
    ['space e', 'headings'],
    ['space /', 'find'],
    ['space p', 'full window ⇄ peek (also ⌘↩)'],
    ['space ?', 'these keys'],
  ];
  let pending = '', pendingTimer = 0;
  const setPending = (k) => {
    pending = k;
    clearTimeout(pendingTimer);
    if (k) pendingTimer = setTimeout(() => { pending = ''; }, 1000);
  };

  function buildKeyHelp() {
    keysList.replaceChildren(...KEYS.map(([k, d]) => {
      const row = document.createElement('div');
      row.className = 'keyrow';
      const kk = document.createElement('span');
      kk.className = 'k';
      for (const part of k.split('  ')) {
        const kbd = document.createElement('kbd');
        kbd.textContent = part;
        kk.append(kbd);
      }
      const dd = document.createElement('span');
      dd.textContent = d;
      row.append(kk, dd);
      return row;
    }));
  }

  function toggleKeys(open) {
    const show = open ?? keysBox.hidden;
    if (show) { toggleRecent(false); toggleHeadings(false); }
    keysBox.hidden = !show;
  }

  function closeTopmost() {
    if (!keysBox.hidden) toggleKeys(false);
    else if (!recentBox.hidden) toggleRecent(false);
    else if (!heads.hidden) toggleHeadings(false);
    else if (!findBox.hidden) closeFind();
    else if (mode === 'peek') post({ type: 'close' });
  }

  function onKey(e) {
    if (e.target === findInput) {
      if (e.key === 'Escape') { closeFind(); e.preventDefault(); }
      else if (e.key === 'Enter') { findNext(e.shiftKey); scroller.focus(); e.preventDefault(); }
      return;
    }
    if (e.metaKey || e.altKey) return;
    const page = scroller.clientHeight;
    const by = glide.by;

    if (e.ctrlKey) {
      const k = e.key.toLowerCase();
      if (k === 'd') by(page / 2);
      else if (k === 'u') by(-page / 2);
      else if (k === 'f') by(page * 0.9);
      else if (k === 'b') by(-page * 0.9);
      else if (k === 'e') by(32);
      else if (k === 'y') by(-32);
      else return;
      e.preventDefault();
      return;
    }

    const lead = pending;
    setPending('');
    if (lead === ' ') {
      switch (e.key) {
        case 'o': case 'f': toggleRecent(); break;
        case 'e': toggleHeadings(); break;
        case '/': openFind(); break;
        case 'p': post({ type: 'expand' }); break;
        case '?': toggleKeys(); break;
        default: return;
      }
      e.preventDefault();
      return;
    }
    if (lead === 'g') {
      if (e.key === 'g') { glide.to(0); e.preventDefault(); return; }
    }

    switch (e.key) {
      case ' ': setPending(' '); break;
      case 'g': setPending('g'); break;
      case 'Escape': case 'q': closeTopmost(); break;
      case 'j': case 'ArrowDown': if (!e.repeat) glide.hold(1); break;
      case 'k': case 'ArrowUp': if (!e.repeat) glide.hold(-1); break;
      case 'G': glide.to(scroller.scrollHeight); break;
      case 'PageDown': by(page * 0.9); break;
      case 'PageUp': by(-page * 0.9); break;
      case '/': openFind(); break;
      case 'n': findNext(false); break;
      case 'N': findNext(true); break;
      case 'i': if (document.body.dataset.empty === undefined) post({ type: 'edit' }); break;
      case '?': toggleKeys(); break;
      case '1': case '2': case '3': case '4': case '5': case '6': case '7': case '8': case '9':
        if (recentBox.hidden && document.body.dataset.empty === undefined) return;
        openRecent(+e.key - 1);
        break;
      default: return;
    }
    e.preventDefault();
  }

  function onClick(e) {
    if (e.target.closest('#b-open')) { post({ type: 'openDialog' }); return; }
    const a = e.target.closest('a');
    if (!a) {
      if (!heads.hidden && !e.target.closest('#heads, #b-heads')) toggleHeadings(false);
      if (!recentBox.hidden && !e.target.closest('#recent, #b-recent')) toggleRecent(false);
      if (!keysBox.hidden && !e.target.closest('#keys')) toggleKeys(false);
      return;
    }
    e.preventDefault();
    if (a.dataset.path) { post({ type: 'openPath', path: a.dataset.path }); return; }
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
    recentBox = $('#recent');
    keysBox = $('#keys');
    keysList = $('#keys-list');
    buildKeyHelp();
    recentList = $('#recent-list');
    headsList = $('#heads-list');
    findBox = $('.find');
    findInput = $('#find');
    fade = $('.fade');
    base = document.querySelector('base');
    scroller.addEventListener('scroll', onScroll, { passive: true });
    document.addEventListener('keydown', onKey);
    document.addEventListener('keyup', (e) => {
      if (['j', 'k', 'J', 'K', 'ArrowDown', 'ArrowUp'].includes(e.key)) glide.release();
    });
    window.addEventListener('blur', () => glide.release());
    document.addEventListener('click', onClick);
    findInput.addEventListener('input', () => findNext(false));
    $('#b-heads').addEventListener('click', () => toggleHeadings());
    $('#b-recent').addEventListener('click', () => toggleRecent());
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
    toggleRecent: () => toggleRecent(),
    recent: setRecent,
    home,
  };
})();
