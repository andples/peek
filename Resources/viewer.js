// Peek's viewer page. Swift calls window.Peek.*; the page talks back with
// webkit.messageHandlers.peek.postMessage({type, ...}).
(() => {
  'use strict';
  const post = (m) => window.webkit?.messageHandlers?.peek?.postMessage(m);
  const $ = (s) => document.querySelector(s);
  let recentBox, recentList, keysBox, keysList, editorsBox, editorsList;
  let scroller, zoomer, doc, heads, headsList, sideBox, sideList, findBox, findInput, fade, base;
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
  // Only link bare URLs that start with http(s):// or www., so file names like install.sh stay text.
  md.linkify.set({ fuzzyLink: false });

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

  // ==highlight== -> <mark> (Obsidian / Typora style; <mark> in raw HTML works too).
  // `==` runs are delimiters, paired by markdown-it's balance_pairs like ~~strike~~, so code
  // spans and links keep their own `==` (as markdown-it-mark does).
  md.inline.ruler.before('emphasis', 'peek_mark', (state, silent) => {
    if (silent || state.src.charCodeAt(state.pos) !== 0x3D) return false;
    const scanned = state.scanDelims(state.pos, true);
    let len = scanned.length;
    if (len < 2) return false;
    if (len % 2) { state.push('text', '', 0).content = '='; len--; }
    for (let i = 0; i < len; i += 2) {
      state.push('text', '', 0).content = '==';
      if (!scanned.can_open && !scanned.can_close) continue;
      state.delimiters.push({ marker: 0x3D, length: 0, token: state.tokens.length - 1,
        end: -1, open: scanned.can_open, close: scanned.can_close });
    }
    state.pos += scanned.length;
    return true;
  });
  function markPairs(state, delimiters) {
    const lone = [];
    for (const open of delimiters) {
      if (open.marker !== 0x3D || open.end === -1) continue;
      const close = delimiters[open.end];
      Object.assign(state.tokens[open.token], { type: 'mark_open', tag: 'mark', nesting: 1, markup: '==', content: '' });
      Object.assign(state.tokens[close.token], { type: 'mark_close', tag: 'mark', nesting: -1, markup: '==', content: '' });
      const before = state.tokens[close.token - 1];
      if (before.type === 'text' && before.content === '=') lone.push(close.token - 1);
    }
    // An odd run (`===`) splits as `=` + `==`: a lone `=` before a close moves after it.
    while (lone.length) {
      const i = lone.pop();
      let j = i + 1;
      while (j < state.tokens.length && state.tokens[j].type === 'mark_close') j++;
      j--;
      if (i !== j) [state.tokens[i], state.tokens[j]] = [state.tokens[j], state.tokens[i]];
    }
  }
  md.inline.ruler2.before('emphasis', 'peek_mark', (state) => {
    markPairs(state, state.delimiters);
    for (const meta of state.tokens_meta || []) if (meta?.delimiters) markPairs(state, meta.delimiters);
  });

  // ── Optional modules ────────────────────────────────────────
  // Maths and diagrams are modules: a file in modules/, its library in vendor/, and one
  // <script> line in viewer.html. Deleting those leaves Peek as it was. A module calls
  // Peek.module({ name, ... }) with any of these hooks; `name` is its switch in config.toml
  // (math = false), and a module that's switched off is never asked anything:
  //   markdown(md, on)    add markdown-it rules once; they should check on() each time
  //   fence(lang, code)   HTML for a ```lang block it draws (else nothing: plain code)
  //   rendered(doc)       after each render       theme()   after the theme changes
  //   print()             before printing or a PDF export (may return a promise)
  // Its library should load only when a document needs it (Peek.util.script / style).
  const modules = [];
  let features = {};
  const isOn = (m) => features[m.name] !== false;
  const each = (hook, ...args) => modules.filter(isOn).map((m) => {
    try { return m[hook]?.(...args); } catch (e) { console.error(`module ${m.name}:`, e); }
  });
  function addModule(m) {
    modules.push(m);
    m.markdown?.(md, () => isOn(m));
  }
  const fence = md.renderer.rules.fence;
  md.renderer.rules.fence = (toks, i, opts, env, self) => {
    const t = toks[i];
    const lang = t.info.trim().split(/\s+/)[0].toLowerCase();
    for (const m of modules) {
      const html = isOn(m) && m.fence?.(lang, t.content);
      if (html) return html;
    }
    return fence(toks, i, opts, env, self);
  };
  // Loads a file of Peek's own once (an absolute URL: <base> points at the document's folder).
  const loaded = new Map();
  function loadOnce(path, make) {
    const url = 'peek://app/' + path;
    if (!loaded.has(url)) {
      loaded.set(url, new Promise((ok, fail) => {
        const el = make(url);
        el.onload = ok;
        el.onerror = () => { loaded.delete(url); el.remove(); fail(new Error(`${path} couldn't be loaded.`)); };
        document.head.append(el);
      }));
    }
    return loaded.get(url);
  }
  const util = {
    script: (path) => loadOnce(path, (url) => Object.assign(document.createElement('script'), { src: url })),
    style: (path) => loadOnce(path, (url) => Object.assign(document.createElement('link'), { rel: 'stylesheet', href: url })),
    escape: (s) => md.utils.escapeHtml(s),
    doc: () => doc,
    keepPlace: (change) => keepPlace(change),
  };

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

  // Printing: each heading goes in a block with what follows it, which pages don't split
  // (WebKit ignores break-after: avoid). The next render puts the document back as it was.
  function keepHeadings() {
    for (const h of doc.querySelectorAll(':scope > :is(h1, h2, h3, h4, h5, h6)')) {
      const next = h.nextElementSibling;
      if (!next || /^H\d$/.test(next.tagName)) continue;
      const box = document.createElement('div');
      box.className = 'print-keep';
      h.before(box);
      box.append(h, next);
    }
  }

  function unkeepHeadings() {
    doc.querySelectorAll(':scope > .print-keep').forEach((box) => box.replaceWith(...box.childNodes));
  }

  // A heading's text for the headings list: a module's drawing (maths) counts as its
  // data-text, the source it was drawn from.
  function plainText(el) {
    const copy = el.cloneNode(true);
    copy.querySelectorAll('[data-nofind]').forEach((d) => d.replaceWith(d.dataset.text ?? ''));
    return copy.textContent;
  }

  function render(src, info) {
    zoom.end();
    // A link to another document: remember where you were first (back comes here).
    if (info.nav === 'link' && current && hist.length) push(info.path || '');
    glide.stop();
    const keep = info.keepScroll ? scroller.scrollTop : 0;
    base.href = info.base;
    doc.innerHTML = md.render(stripFrontMatter(src.replace(/^﻿/, '')));
    hits = []; hitIndex = -1; hitQuery = '';
    delete document.body.dataset.empty;
    current = info.path || '';
    toggleRecent(false);
    taskLists();
    each('rendered', doc);
    $('#name').textContent = info.name;
    $('#dir').textContent = info.dir;
    if (info.editor) setEditor(info.editor);
    if ('smooth' in info) smooth = info.smooth;
    document.title = info.name;
    buildHeadings();
    if (info.keepScroll) scroller.scrollTop = keep;
    else if (info.nav === 'history' && info.top != null) scroller.scrollTop = info.top;
    else if (info.hash) jump(info.hash, false);
    else scroller.scrollTop = 0;
    // Opened from outside Peek (Finder, open -a, ⌘O): a new history starts here.
    if (info.nav === 'history') histWait = false;
    else if (info.nav === 'fresh' || (!info.keepScroll && info.nav !== 'link') || !hist.length) {
      hist = [{ path: current, top: 0 }]; hi = 0; histWait = false; histState();
    }
    onScroll();
    post({ type: 'rendered' });
  }

  function setEditor(name) {
    $('#edit-label').textContent = 'Edit in ' + name;
    $('#b-edit').title = 'Edit in ' + name + ' (i or ⌘E)';
  }

  // ── Headings: a popover, or in the window a sidebar ─────────
  // h1–h3, indented by level. Both lists mark the section you're in as you scroll.
  function buildHeadings() {
    headings = [...doc.querySelectorAll('h1, h2, h3')];
    const top = Math.min(...headings.map((h) => +h.tagName[1]), 9);
    const links = headings.map((h) => {
      const a = document.createElement('a');
      a.href = '#' + h.id;
      a.textContent = plainText(h);
      a.title = a.textContent;
      const depth = +h.tagName[1] - top;
      if (depth === 1) a.className = 'sub';
      if (depth >= 2) a.className = 'sub2';
      return a;
    });
    headsList.replaceChildren(...links);
    if (links.length) sideList.replaceChildren(...links.map((a) => a.cloneNode(true)));
    else {
      const e = document.createElement('div');
      e.className = 'empty';
      e.textContent = 'No headings';
      sideList.replaceChildren(e);
    }
    lastCur = -2;
    pin = { i: -1, top: 0 };
    if (sideKeys) focusSide(true);
    headsButton();
  }

  function toggleHeadings(open) {
    const show = open ?? heads.hidden;
    if (!show && sideKeys) focusSide(false);
    if (show && headings.length < 2) return;
    if (show) { toggleRecent(false); toggleEditors(false); }
    heads.hidden = !show;
    headsButton();
    if (show) {
      markCurrent();
      const items = [...headsList.children];
      select(items, Math.max(0, items.findIndex((a) => a.classList.contains('current'))));
    }
  }

  // The sidebar: open or shut is `sidebar` in config.toml (Swift saves it). It shows only in
  // the window, and only when the window has room for it and the text; otherwise the
  // headings key opens the popover instead.
  let sideOpen = true, sideKeys = false, lastCur = -2;
  const sideFits = () => matchMedia('(min-width: 760px)').matches;
  const sideShown = () => mode === 'full' && sideOpen && notHome() && sideFits();

  function setSide(open, save) {
    if (open === sideOpen && !save) return;
    sideOpen = open;
    if (!open) focusSide(false);
    if (doc) keepPlace(() => document.body.toggleAttribute('data-side', open));
    else document.body.toggleAttribute('data-side', open);
    lastCur = -2;
    if (sideShown()) markCurrent();
    headsButton();
    if (save) post({ type: 'sidebar', open });
  }

  // The sidebar takes the list keys (j/k, enter...) until enter, esc or a click elsewhere.
  function focusSide(on) {
    if (on && !sideShown()) on = false;
    if (on) { toggleRecent(false); toggleEditors(false); toggleKeys(false); heads.hidden = true; }
    sideKeys = on;
    const items = [...sideList.querySelectorAll('a')];
    if (on) select(items, Math.max(0, items.findIndex((a) => a.classList.contains('current'))));
    else items.forEach((a) => a.classList.remove('sel'));
  }

  // `space e`, the button and View ▸ Headings: the sidebar in the window, else the popover.
  // Opened by key, the sidebar takes the list keys straight away.
  function headingsAction(byKey) {
    if (mode === 'full' && notHome() && sideFits()) {
      if (!heads.hidden) toggleHeadings(false);
      setSide(!sideOpen, true);
      if (sideOpen && byKey) focusSide(true);
      return;
    }
    toggleHeadings();
  }

  function headsButton() {
    const b = $('#b-heads');
    const side = mode === 'full' && sideFits();
    b.hidden = !side && headings.length < 2;
    b.setAttribute('aria-pressed', String(side ? sideOpen : !heads.hidden));
  }

  let pin = { i: -1, top: 0 };   // the heading jumped to, while the page is still there
  function markCurrent() {
    let cur = -1;
    const y = scroller.scrollTop + 24;
    headings.forEach((h, i) => { if (topOf(h) <= y) cur = i; });
    if (pin.i >= 0 && Math.abs(scroller.scrollTop - pin.top) < 2) cur = pin.i;
    if (cur === lastCur) return;
    lastCur = cur;
    for (const list of [headsList, sideList]) {
      [...list.querySelectorAll('a')].forEach((a, i) => a.classList.toggle('current', i === cur));
    }
    if (sideShown()) reveal(sideBox, sideList.querySelectorAll('a')[cur]);
  }

  // Scrolls a list just enough to show one of its rows.
  function reveal(box, el) {
    if (!el) return;
    const b = box.getBoundingClientRect(), r = el.getBoundingClientRect();
    if (r.top < b.top + 36) box.scrollTop -= b.top + 36 - r.top;
    else if (r.bottom > b.bottom - 16) box.scrollTop += r.bottom - b.bottom + 16;
  }

  // ── Back and forward ────────────────────────────────────────
  // Places you've been: documents reached by a link (or the recent list) and heading jumps
  // within one, each with its scroll position. Opening a file from outside starts afresh.
  let hist = [], hi = -1, histWait = false;
  function histState() { post({ type: 'history', back: hi > 0, forward: hi < hist.length - 1 }); }
  // Leaves the current place for a new one (forward history goes, as in a browser).
  function push(path, top = 0, from = glide.dest()) {
    if (hist[hi]) hist[hi].top = from;
    hist.splice(hi + 1);
    hist.push({ path, top });
    if (hist.length > 200) hist.shift();
    hi = hist.length - 1;
    histState();
  }
  function go(d) {
    const to = hi + d;
    if (histWait || to < 0 || to >= hist.length) return;
    hist[hi].top = glide.dest();
    hi = to;
    const e = hist[hi];
    if (e.path === current) glide.to(e.top);
    else { histWait = true; post({ type: 'go', path: e.path, top: e.top }); }
    histState();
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
    if (show) { toggleHeadings(false); toggleEditors(false); }
    recentBox.hidden = !show;
    $('#b-recent').setAttribute('aria-pressed', String(show));
    if (show) select(listItems(), 0);
  }

  // ── Edit with… ──────────────────────────────────────────────
  // Asks Swift for the apps that edit Markdown; Peek.editors(list) shows them here.
  function toggleEditors(open) {
    const show = open ?? editorsBox.hidden;
    if (!show) {
      editorsBox.hidden = true;
      $('#b-editor').setAttribute('aria-pressed', 'false');
      return;
    }
    if (document.body.dataset.empty !== undefined) return;
    post({ type: 'editors' });
  }

  function showEditors(list) {
    toggleRecent(false); toggleHeadings(false); toggleKeys(false);
    const items = list.map((app) => {
      const a = document.createElement('a');
      a.href = '#';
      a.className = 'app';
      a.dataset.app = app.path;
      a.title = app.path;
      const img = document.createElement('img');
      img.src = app.icon;
      img.alt = '';
      const nm = document.createElement('span');
      nm.className = 'nm';
      nm.textContent = app.name;
      a.append(img, nm);
      if (app.current) {
        a.classList.add('current');
        const tick = document.createElement('span');
        tick.className = 'tick';
        tick.textContent = '✓';
        a.append(tick);
      }
      return a;
    });
    const other = document.createElement('a');
    other.href = '#';
    other.className = 'app other';
    other.dataset.other = '';
    other.textContent = 'Other app…';
    editorsList.replaceChildren(...items, other);
    // under the ⌄, right edges lined up
    const b = $('#b-editor').getBoundingClientRect();
    editorsBox.style.right = Math.max(8, document.documentElement.clientWidth - b.right) + 'px';
    editorsBox.hidden = false;
    $('#b-editor').setAttribute('aria-pressed', 'true');
    select(listItems(), Math.max(0, list.findIndex((a) => a.current)));
  }

  // ── Keyboard lists ──────────────────────────────────────────
  // The open popover (or the Recent page): j/k or arrows move, Enter / l / → opens,
  // gg / G first / last, h / ← / esc closes. The mouse moves the same selection.
  let sel = -1;
  function listItems() {
    if (!editorsBox.hidden) return [...editorsList.querySelectorAll('a')];
    if (!recentBox.hidden) return [...recentList.querySelectorAll('a')];
    if (!heads.hidden) return [...headsList.querySelectorAll('a')];
    if (sideKeys && sideShown()) return [...sideList.querySelectorAll('a')];
    if (keysBox.hidden && document.body.dataset.empty !== undefined) return [...doc.querySelectorAll('.home a.file, #b-open')];
    return null;
  }
  function select(items, i, reveal = true) {
    if (!items) return;
    items.forEach((el) => el.classList.remove('sel'));
    if (!items.length) { sel = -1; return; }
    sel = Math.max(0, Math.min(items.length - 1, i));
    items[sel].classList.add('sel');
    if (reveal) items[sel].scrollIntoView({ block: 'nearest' });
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
    hist = []; hi = -1; histState();
    toggleRecent(false);
    toggleHeadings(false);
    toggleEditors(false);
    scroller.scrollTop = 0;
    select(listItems(), 0);
    onScroll();
    post({ type: 'rendered' });
  }

  function jump(id, anim = smooth) {
    const el = document.getElementById(id) || document.getElementsByName(id)[0];
    if (!el) return;
    glide.to(topOf(el) - 16 * zoom.level(), anim);
  }
  // A heading or #link you chose: a place in the history too.
  function jumpTo(id) {
    const el = document.getElementById(id) || document.getElementsByName(id)[0];
    if (!el) return;
    const from = glide.dest();
    jump(id);
    // A heading near the end can't reach the top of the view; it's still the one you chose.
    pin = { i: headings.indexOf(el), top: glide.dest() };
    if (hist.length) push(current, glide.dest(), from);
  }

  // Animations move by whole display frames, not by the measured gap between callbacks:
  // that gap wobbles by a few ms while the screen shows frames at an exact interval, and
  // following the wobble makes each frame's step uneven (judder). The interval is learned
  // from the callbacks, so 60, 75 and 120 Hz screens all come out even.
  let frameMs = 1000 / 60;
  function frameStep(raw) {
    if (!raw) return frameMs;
    if (raw > 4 && raw < 50) frameMs += (raw - frameMs) * 0.08;
    return Math.min(3, Math.max(1, Math.round(raw / frameMs))) * frameMs;
  }

  // Where an element sits in the scrolled content (works with the document's CSS zoom).
  const topOf = (el) => el.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop;

  // ── Zoom ────────────────────────────────────────────────────
  // Only the document scales (CSS zoom). Relaying out a long document at a new zoom takes
  // ~10+ ms, more than a frame, so while a pinch, ⌘-scroll or ⌘+/⌘- is under way the page
  // is only scaled on the GPU (a transform on #zoomer, no layout at all), and the real zoom
  // is applied once when it settles, keeping the text under the pointer (or the middle of
  // the view, for the keys) where it is.
  const zoom = (() => {
    const MIN = 0.5, MAX = 3, STEP = 1.12;
    let z = 1;                      // applied (CSS) zoom
    let live = false, s = 1;        // previewing, and the extra scale shown on top of z
    let S = 0, S0 = 0;              // the scrollTop the preview stands for; the real one
    let top = 0, left = 0, W = 0, H = 0, viewH = 0, ay = 0;
    let target = 1, raf = 0, last = 0, drawn = false, idle = 0, saveTimer = 0;
    const clampZ = (v) => Math.min(MAX, Math.max(MIN, v));
    function begin() {
      if (live) return;
      glide.stop();
      const r = scroller.getBoundingClientRect();
      top = r.top; left = r.left; W = zoomer.clientWidth; viewH = scroller.clientHeight;
      H = zoomer.getBoundingClientRect().height;
      S = S0 = scroller.scrollTop;
      s = 1; live = true;
    }
    // Scale the preview by f around viewport y p, the way the real zoom will lay it out:
    // centred across (the document is centred), pinned at p down, kept within the page.
    function scaleBy(f, p) {
      const py = p - top;
      s *= f;
      S = Math.max(0, Math.min((py + S) * f - py, H * s - viewH));
      ay = p;
      if (!drawn) { drawn = true; requestAnimationFrame(draw); }
    }
    function draw() {
      drawn = false;
      if (live) zoomer.style.transform = `translate(${W / 2 * (1 - s)}px, ${S0 - S}px) scale(${s})`;
    }
    function commit() {
      clearTimeout(idle);
      if (!live || raf) return;
      live = false;
      if (Math.abs(s - 1) < 1e-4) { zoomer.style.transform = ''; return; }
      // Remember the block under the anchor so it stays put even if the text rewraps.
      const hit = document.elementsFromPoint(left + W / 2, ay).find((el) => el !== doc && doc.contains(el));
      let el = hit;
      while (el && el.parentElement !== doc) el = el.parentElement;
      const r0 = el?.getBoundingClientRect();
      z = clampZ(z * s); s = 1;
      doc.style.zoom = z;
      zoomer.style.transform = '';
      if (r0 && r0.height) {
        const r1 = el.getBoundingClientRect();
        const frac = (ay - r0.top) / r0.height;
        scroller.scrollTop += r1.top + frac * r1.height - ay;
      } else scroller.scrollTop = S;
      onScroll();
      clearTimeout(saveTimer);
      saveTimer = setTimeout(() => post({ type: 'zoom', value: Math.round(z * 1000) / 1000 }), 400);
    }
    function frame(t) {
      const dt = frameStep(last ? t - last : 0);
      last = t;
      const now = z * s, k = 1 - Math.exp(-dt / 55);
      let next = Math.exp(Math.log(now) + (Math.log(target) - Math.log(now)) * k);
      const done = Math.abs(Math.log(target / next)) < 0.002;
      if (done) next = target;
      scaleBy(next / now, ay);
      if (done) { raf = 0; last = 0; commit(); } else raf = requestAnimationFrame(frame);
    }
    function ease(to, y) {
      begin();
      target = clampZ(to);
      if (!raf) {
        ay = y ?? (S < 1 ? top : top + viewH / 2);
        raf = requestAnimationFrame(frame);
      }
    }
    function cancel() {
      if (raf) cancelAnimationFrame(raf);
      raf = 0; last = 0; clearTimeout(idle);
      if (live) { live = false; s = 1; zoomer.style.transform = ''; }
    }
    return {
      level: () => z * s,
      set(v) { cancel(); z = target = clampZ(+v || 1); if (doc) doc.style.zoom = z; },
      // Pinch / ⌘-scroll: follow the fingers; applied when they stop (or end() says so).
      by(f, x, y) {
        if (raf) { cancelAnimationFrame(raf); raf = 0; last = 0; }
        begin();
        scaleBy(clampZ(z * s * f) / (z * s), y ?? top + viewH / 2);
        clearTimeout(idle);
        idle = setTimeout(commit, 150);
      },
      end() { if (raf) { cancelAnimationFrame(raf); raf = 0; last = 0; } commit(); },
      step(d, x, y) { ease((raf ? target : z * s) * (d > 0 ? STEP : 1 / STEP), y); },
      reset() { ease(1); },
    };
  })();

  // ── Scrolling ───────────────────────────────────────────────
  // One critically damped spring chases a target. Jumps (ctrl-d, gg, headings...) move the
  // target; pressing again mid-way carries on from it. Holding j/k moves the target at a
  // steady speed, so the page eases up to that speed, holds it exactly, and eases to a stop
  // on release (the spring starts and ends with no sudden push). A tap moves at least STEP.
  // `scroll = "instant"` in config.toml turns all of it off.
  const glide = (() => {
    const SPEED = 1300;   // px/s while j/k is held
    const STEP = 72;      // px per tap
    const W_HOLD = 22, W_JUMP = 26;   // spring stiffness (1/s): lower is gentler
    let pos = 0, vel = 0, target = null, w = W_JUMP, raf = 0, last = 0;
    let dir = 0, from = 0, pressed = 0;
    const clamp = (y) => Math.max(0, Math.min(scroller.scrollHeight - scroller.clientHeight, y));
    function frame(t) {
      const dt = frameStep(last ? t - last : 0) / 1000;
      last = t;
      if (Math.abs(scroller.scrollTop - pos) > 2) {           // trackpad moved it
        pos = scroller.scrollTop; vel = 0;
        if (!dir) { raf = 0; last = 0; target = null; return; }
        from = pos; pressed = performance.now();
      }
      if (dir) target = from + dir * SPEED * (performance.now() - pressed) / 1000;
      target = clamp(target);
      // Exact step of x'' = -w²(x - target) - 2w x' over dt (stable at any frame rate).
      const e = pos - target, c = vel + w * e, E = Math.exp(-w * dt);
      pos = clamp(target + (e + c * dt) * E);
      vel = (vel - w * c * dt) * E;
      if (!dir && Math.abs(target - pos) < 0.4 && Math.abs(vel) < 8) {
        scroller.scrollTop = pos = target;
        raf = 0; last = 0; vel = 0; target = null;
        return;
      }
      scroller.scrollTop = pos;
      raf = requestAnimationFrame(frame);
    }
    function run() {
      if (raf) return;
      pos = scroller.scrollTop; vel = 0;
      raf = requestAnimationFrame(frame);
    }
    function to(y, anim = smooth) {
      if (!anim) { stop(); scroller.scrollTop = clamp(y); return; }
      dir = 0; w = W_JUMP;
      target = clamp(y);
      run();
    }
    function by(dy) { to((target ?? scroller.scrollTop) + dy); }
    function hold(d) {          // j/k pressed: a step now, gliding on while it's held
      if (!smooth) { by(d * STEP); return; }
      run();
      from = target ?? pos;
      dir = d; w = W_HOLD; pressed = performance.now();
      target = from;
    }
    function release() {        // the target stops; the spring eases onto it
      if (!dir) return;
      if (Math.abs(target - from) < STEP) target = clamp(from + dir * STEP);
      dir = 0;
    }
    function stop() { dir = 0; target = null; vel = 0; if (raf) cancelAnimationFrame(raf); raf = 0; last = 0; }
    // Where the page is headed (or is, if it's still).
    const dest = () => target ?? scroller.scrollTop;
    return { to, by, hold, release, stop, dest };
  })();

  function onScroll() {
    const atEnd = scroller.scrollTop + scroller.clientHeight >= scroller.scrollHeight - 4;
    fade.classList.toggle('off', atEnd);
    if (!heads.hidden || sideShown()) markCurrent();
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
    // Not inside a drawing (maths, diagrams: [data-nofind]); a <mark> there would break it.
    const walker = document.createTreeWalker(doc, NodeFilter.SHOW_TEXT, (n) =>
      n.parentElement?.closest('svg, [data-nofind]') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT);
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
    setTheme(p, systemMode);
    each('theme');
  }
  function setTheme(p, systemMode) {
    const root = document.documentElement;
    const vars = ['--bg', '--panel', '--raised', '--code', '--line', '--fg', '--muted', '--accent', '--accent-soft',
      '--hl', '--kw', '--str', '--num', '--fn', '--type', '--bi', '--cmt'];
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
      '--hl': mix(bg, p.yellow, dark ? 0.32 : 0.38),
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
  // ── Key bindings ───────────────────────────────────────────
  // Every key comes from [keys] in config.toml: Swift checks them and sends each action's
  // keys (Peek.keys). A key is "j", "G", "ctrl-d", "shift-tab", "space"…; keys pressed one
  // after another ("g g", "space o") wait up to a second for the next one. A list's keys win
  // over the page's while it's open; the ⌘, sheet has its own.
  let bindings = [];
  let keymap = { page: new Map(), list: new Map(), settings: new Map() };
  let prefixes = { page: new Set(), list: new Set(), settings: new Set() };
  function setKeys(list) {
    bindings = list || [];
    keymap = { page: new Map(), list: new Map(), settings: new Map() };
    prefixes = { page: new Set(), list: new Set(), settings: new Set() };
    for (const a of bindings) {
      const map = keymap[a.context];
      if (!map) continue;
      for (const k of a.keys) {
        if (!map.has(k)) map.set(k, a.name);
        const parts = k.split(' ');
        for (let n = 1; n < parts.length; n++) prefixes[a.context].add(parts.slice(0, n).join(' '));
      }
    }
    if (keysList) { buildKeyHelp(); showKeyHints(); }
  }
  const isCmd = (k) => /(^|-)cmd-/.test(k);
  // The hints in the header, footer and ⌘, sheet (data-key="action"): the key they show by
  // default if it's still bound, else the action's first key, else hidden.
  function showKeyHints() {
    const byName = Object.fromEntries(bindings.map((a) => [a.name, a]));
    document.querySelectorAll('[data-key]').forEach((el) => {
      const a = byName[el.dataset.key];
      if (!a) return;
      const keys = a.all.filter((k) => isCmd(k) === ('cmd' in el.dataset));
      const k = keys.includes(el.dataset.pref) ? el.dataset.pref : keys[0];
      el.textContent = k ? prettyKey(k) : '';
      (el.closest('.hint') || el).hidden = !k;
    });
  }
  const NAMED = {
    ' ': 'space', Escape: 'esc', Enter: 'enter', Tab: 'tab', ArrowUp: 'up', ArrowDown: 'down',
    ArrowLeft: 'left', ArrowRight: 'right', PageUp: 'pageup', PageDown: 'pagedown', Home: 'home',
    End: 'end', Backspace: 'backspace', Delete: 'delete',
  };
  // The event as a key name, the way the config writes it; null for a lone modifier.
  function keyName(e) {
    const named = NAMED[e.key];
    if (!named && e.key.length !== 1) return null;
    const shift = named && e.shiftKey ? 'shift-' : '';
    if (e.ctrlKey) return 'ctrl-' + shift + (named || e.key.toLowerCase());
    return shift + (named || e.key);
  }
  // ⌘, ⇧ and arrows as symbols for the key help.
  function prettyKey(k) {
    return k.split(' ').map((p) => {
      const parts = p.split('-');
      let key = parts.pop();
      if (key === '' && p.endsWith('-')) { parts.pop(); key = '-'; }
      const mods = parts.map((m) => ({ ctrl: 'ctrl-', alt: '⌥', shift: '⇧', cmd: '⌘' })[m] || m + '-').join('');
      key = { up: '↑', down: '↓', left: '←', right: '→' }[key] || (key === 'enter' && mods && !mods.endsWith('-') ? '↩' : key);
      if (mods && !mods.endsWith('-') && key.length === 1) key = key.toUpperCase();
      return mods + key;
    }).join(' ');
  }

  let pending = '', pendingTimer = 0;
  const setPending = (k) => {
    pending = k;
    clearTimeout(pendingTimer);
    if (k) pendingTimer = setTimeout(() => { pending = ''; }, 1000);
  };

  function buildKeyHelp() {
    keysList.replaceChildren(...bindings.filter((a) => a.all.length).map((a) => {
      const row = document.createElement('div');
      row.className = 'keyrow';
      const kk = document.createElement('span');
      kk.className = 'k';
      for (const part of a.all) {
        const kbd = document.createElement('kbd');
        kbd.textContent = prettyKey(part);
        kk.append(kbd);
      }
      const dd = document.createElement('span');
      dd.textContent = a.help;
      row.append(kk, dd);
      return row;
    }));
  }

  function toggleKeys(open) {
    const show = open ?? keysBox.hidden;
    if (show) { toggleRecent(false); toggleHeadings(false); toggleEditors(false); }
    keysBox.hidden = !show;
    if (!show) select(listItems(), sel);
  }

  function closeTopmost() {
    if (!settingsBox.hidden) toggleSettings(false);
    else if (!keysBox.hidden) toggleKeys(false);
    else if (!editorsBox.hidden) toggleEditors(false);
    else if (!recentBox.hidden) toggleRecent(false);
    else if (!heads.hidden) toggleHeadings(false);
    else if (sideKeys) focusSide(false);
    else if (!findBox.hidden) closeFind();
    else if (mode === 'peek') post({ type: 'close' });
  }

  // ── Settings (⌘, or space ,) ────────────────────────────────
  // How the document reads: font, size, width, padding, spacing. Every change shows at once
  // behind the sheet, keeping your place, and is saved by Swift (Peek.settings restores it).
  const FONTS = {
    sans: 'var(--sans)',
    serif: 'ui-serif, "New York", Georgia, serif',
    mono: 'var(--mono)',
    rounded: 'ui-rounded, "SF Pro Rounded", var(--sans)',
  };
  const SETTINGS = [
    { key: 'font', label: 'Font', options: [['sans', 'Sans'], ['serif', 'Serif'], ['mono', 'Mono'], ['rounded', 'Rounded']] },
    { key: 'size', label: 'Size', min: 12, max: 24 },
    { key: 'width', label: 'Width', options: [['narrow', 'Narrow'], ['normal', 'Normal'], ['wide', 'Wide']] },
    { key: 'padding', label: 'Padding', options: [['compact', 'Compact'], ['normal', 'Normal'], ['roomy', 'Roomy']] },
    { key: 'spacing', label: 'Spacing', options: [['tight', 'Tight'], ['normal', 'Normal'], ['airy', 'Airy']] },
  ];
  const DEFAULTS = { font: 'sans', size: 15, width: 'normal', padding: 'normal', spacing: 'normal' };
  const WIDTH = { narrow: -120, normal: 0, wide: 200 };     // px added to the text column
  const PAD = { compact: 0.55, normal: 1, roomy: 1.5 };
  const GAP = { tight: 0.7, normal: 1, airy: 1.35 };
  let prefs = { ...DEFAULTS }, settingsBox, settingsRows, srow = 0;

  function clean(v) {
    const out = { ...DEFAULTS };
    for (const s of SETTINGS) {
      const x = v?.[s.key];
      if (s.options ? s.options.some(([o]) => o === x) : Number.isFinite(+x)) out[s.key] = s.options ? x : Math.min(s.max, Math.max(s.min, Math.round(+x)));
    }
    return out;
  }
  // Re-lay out without losing your place: the block at the top of the view stays there.
  function keepPlace(change) {
    const top = scroller.getBoundingClientRect().top;
    const el = [...doc.children].find((c) => c.getBoundingClientRect().bottom > top);
    const r0 = el?.getBoundingClientRect();
    change();
    if (r0 && scroller.scrollTop > 0) {
      const r1 = el.getBoundingClientRect();
      scroller.scrollTop += r1.top - top - (r0.top - top) * (r1.height / (r0.height || 1));
    }
    onScroll();
  }
  function applyPrefs() {
    const st = document.documentElement.style;
    st.setProperty('--doc-font', FONTS[prefs.font]);
    st.setProperty('--doc-size', prefs.size + 'px');
    st.setProperty('--measure', WIDTH[prefs.width] + 'px');
    st.setProperty('--pad', PAD[prefs.padding]);
    st.setProperty('--gap', GAP[prefs.spacing]);
  }
  function setPref(key, value) {
    if (prefs[key] === value) return;
    glide.stop();
    zoom.end();
    prefs = clean({ ...prefs, [key]: value });
    keepPlace(applyPrefs);
    drawSettings();
    post({ type: 'settings', value: prefs });
  }
  function resetPrefs() {
    glide.stop();
    zoom.end();
    prefs = { ...DEFAULTS };
    keepPlace(applyPrefs);
    drawSettings();
    post({ type: 'settings', value: prefs });
  }

  function buildSettings() {
    settingsRows.replaceChildren(...SETTINGS.map((s, i) => {
      const row = document.createElement('div');
      row.className = 'srow';
      row.addEventListener('mouseenter', () => { srow = i; drawSettings(); });
      const nm = document.createElement('span');
      nm.className = 'nm';
      nm.textContent = s.label;
      row.append(nm);
      if (s.options) {
        const seg = document.createElement('div');
        seg.className = 'seg';
        for (const [v, label] of s.options) {
          const b = document.createElement('button');
          b.type = 'button';
          b.tabIndex = -1;
          b.dataset.v = v;
          b.textContent = label;
          if (s.key === 'font') b.style.fontFamily = FONTS[v];
          b.addEventListener('click', () => setPref(s.key, v));
          seg.append(b);
        }
        row.append(seg);
      } else {
        const st = document.createElement('div');
        st.className = 'stepper';
        const btn = (t, d) => {
          const b = document.createElement('button');
          b.type = 'button';
          b.tabIndex = -1;
          b.textContent = t;
          b.addEventListener('click', () => setPref(s.key, prefs[s.key] + d));
          return b;
        };
        const v = document.createElement('span');
        v.className = 'v';
        st.append(btn('−', -1), v, btn('+', 1));
        row.append(st);
      }
      return row;
    }));
    $('#s-reset').addEventListener('click', resetPrefs);
    settingsBox.addEventListener('mousedown', (e) => { if (e.target === settingsBox) toggleSettings(false); });
  }
  function drawSettings() {
    [...settingsRows.children].forEach((row, i) => {
      const s = SETTINGS[i];
      row.classList.toggle('sel', i === srow);
      if (s.options) row.querySelectorAll('button').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.v === prefs[s.key])));
      else row.querySelector('.v').innerHTML = `${prefs[s.key]}<small>px</small>`;
    });
    $('#s-reset').disabled = SETTINGS.every((s) => prefs[s.key] === DEFAULTS[s.key]);
  }
  function toggleSettings(open) {
    const show = open ?? settingsBox.hidden;
    if (show) { toggleRecent(false); toggleHeadings(false); toggleEditors(false); toggleKeys(false); setPending(''); }
    settingsBox.hidden = !show;
    if (show) drawSettings();
    scroller.focus();
  }
  function nudge(d) {           // ← / →: the next option, or a pixel bigger / smaller
    const s = SETTINGS[srow];
    if (!s.options) { setPref(s.key, prefs[s.key] + d); return; }
    const i = s.options.findIndex(([v]) => v === prefs[s.key]);
    const next = s.options[Math.max(0, Math.min(s.options.length - 1, i + d))];
    setPref(s.key, next[0]);
  }
  // What each action in [keys] does. Returning false lets the key go on to the next match.
  let heldKey = '';
  const notHome = () => document.body.dataset.empty === undefined;
  const ACTIONS = {
    close: () => closeTopmost(),
    // Smooth: the glide carries on while held, so repeats are ignored. Instant: a step each repeat.
    scroll_down: (e) => { if (!e.repeat || !smooth) { heldKey = e.key.toLowerCase(); glide.hold(1); } },
    scroll_up: (e) => { if (!e.repeat || !smooth) { heldKey = e.key.toLowerCase(); glide.hold(-1); } },
    half_page_down: () => glide.by(scroller.clientHeight / 2),
    half_page_up: () => glide.by(-scroller.clientHeight / 2),
    page_down: () => glide.by(scroller.clientHeight * 0.9),
    page_up: () => glide.by(-scroller.clientHeight * 0.9),
    line_down: () => glide.by(32),
    line_up: () => glide.by(-32),
    top: () => glide.to(0),
    bottom: () => glide.to(scroller.scrollHeight),
    find: () => openFind(),
    find_next: () => findNext(false),
    find_previous: () => findNext(true),
    edit: () => { if (notHome()) post({ type: 'edit' }); },
    edit_with: () => toggleEditors(),
    recent: () => toggleRecent(),
    headings: () => headingsAction(true),
    back: () => go(-1),
    forward: () => go(1),
    toggle_window: () => post({ type: 'expand' }),
    settings: () => toggleSettings(),
    keys_help: () => toggleKeys(),
    zoom_in: () => zoom.step(1),
    zoom_out: () => zoom.step(-1),
    zoom_reset: () => zoom.reset(),
    open: () => post({ type: 'openDialog' }),
    print: () => { if (notHome()) post({ type: 'print' }); },
    export_pdf: () => { if (notHome()) post({ type: 'exportPDF' }); },
    close_window: () => post({ type: 'close' }),
    list_down: (e, items) => select(items, sel + 1),
    list_up: (e, items) => select(items, sel - 1),
    list_down_5: (e, items) => select(items, sel + 5),
    list_up_5: (e, items) => select(items, sel - 5),
    list_first: (e, items) => select(items, 0),
    list_last: (e, items) => select(items, items.length - 1),
    list_open: (e, items) => { if (items[sel]) items[sel].click(); },
    list_close: () => {
      if (!notHome() && editorsBox.hidden && recentBox.hidden) return false;
      closeTopmost();
    },
    settings_down: () => { srow = (srow + 1) % SETTINGS.length; drawSettings(); },
    settings_up: () => { srow = (srow + SETTINGS.length - 1) % SETTINGS.length; drawSettings(); },
    settings_more: () => nudge(1),
    settings_less: () => nudge(-1),
    settings_reset: () => resetPrefs(),
    settings_close: () => toggleSettings(false),
  };

  // Runs the action bound to this key (or to the keys before it plus this one).
  function runKey(e, key, contexts, items) {
    const tries = pending ? [pending + ' ' + key, key] : [key];
    setPending('');
    for (const seq of tries) {
      for (const c of contexts) {
        const name = keymap[c].get(seq);
        if (name && ACTIONS[name] && ACTIONS[name](e, items) !== false) return true;
      }
      if (contexts.some((c) => prefixes[c].has(seq))) { setPending(seq); return true; }
    }
    return false;
  }

  function onKey(e) {
    if (e.target === findInput) {
      if (e.key === 'Escape') { closeFind(); e.preventDefault(); }
      else if (e.key === 'Enter') { findNext(e.shiftKey); scroller.focus(); e.preventDefault(); }
      return;
    }
    if (e.metaKey || e.altKey) return;
    const key = keyName(e);
    if (!key) return;
    const inSettings = !settingsBox.hidden;
    const items = inSettings ? null : listItems();
    const contexts = inSettings ? ['settings'] : items ? ['list', 'page'] : ['page'];
    if (runKey(e, key, contexts, items)) { e.preventDefault(); return; }
    // Numbers pick by position: a setting's option, or a recent file.
    if (e.ctrlKey || !/^[1-9]$/.test(e.key)) return;
    if (inSettings) {
      const s = SETTINGS[srow];
      if (s.options?.[+e.key - 1]) setPref(s.key, s.options[+e.key - 1][0]);
    } else {
      if (recentBox.hidden && notHome()) return;
      openRecent(+e.key - 1);
    }
    e.preventDefault();
  }

  function onClick(e) {
    if (e.target.closest('#b-open')) { post({ type: 'openDialog' }); return; }
    const a = e.target.closest('a');
    if (!a) {
      if (!heads.hidden && !e.target.closest('#heads, #b-heads')) toggleHeadings(false);
      if (sideKeys && !e.target.closest('#side, #b-heads')) focusSide(false);
      if (!recentBox.hidden && !e.target.closest('#recent, #b-recent')) toggleRecent(false);
      if (!keysBox.hidden && !e.target.closest('#keys')) toggleKeys(false);
      if (!editorsBox.hidden && !e.target.closest('#editors, #b-editor')) toggleEditors(false);
      return;
    }
    e.preventDefault();
    if (a.dataset.app) { toggleEditors(false); post({ type: 'useEditor', path: a.dataset.app }); return; }
    if ('other' in a.dataset) { toggleEditors(false); post({ type: 'otherEditor' }); return; }
    if (a.dataset.path) { post({ type: 'openPath', path: a.dataset.path }); return; }
    const href = a.getAttribute('href') || '';
    if (href.startsWith('#')) {
      jumpTo(decodeURIComponent(href.slice(1)));
      if (a.closest('#heads')) toggleHeadings(false);
      if (a.closest('#side')) focusSide(false);
      return;
    }
    post({ type: 'open', url: a.href });
  }

  document.addEventListener('DOMContentLoaded', () => {
    scroller = $('#scroller');
    zoomer = $('#zoomer');
    settingsBox = $('#settings');
    settingsRows = $('#settings-rows');
    doc = $('#doc');
    zoom.set(zoom.level());
    heads = $('#heads');
    recentBox = $('#recent');
    keysBox = $('#keys');
    keysList = $('#keys-list');
    editorsBox = $('#editors');
    editorsList = $('#editors-list');
    buildKeyHelp();
    buildSettings();
    applyPrefs();
    recentList = $('#recent-list');
    headsList = $('#heads-list');
    sideBox = $('#side');
    sideList = $('#side-list');
    document.body.toggleAttribute('data-side', sideOpen);
    matchMedia('(min-width: 760px)').addEventListener('change', () => {
      if (!sideFits()) focusSide(false);
      lastCur = -2; headsButton(); onScroll();
    });
    findBox = $('.find');
    findInput = $('#find');
    fade = $('.fade');
    base = document.querySelector('base');
    scroller.addEventListener('scroll', onScroll, { passive: true });
    document.addEventListener('keydown', onKey);
    document.addEventListener('keyup', (e) => {
      if (heldKey && e.key.toLowerCase() === heldKey) { heldKey = ''; glide.release(); }
    });
    window.addEventListener('blur', () => glide.release());
    // Pinch arriving as page gestures (if the web view ever sends them instead of Swift).
    let g0 = 1;
    document.addEventListener('gesturestart', (e) => { e.preventDefault(); g0 = e.scale; });
    document.addEventListener('gesturechange', (e) => { e.preventDefault(); zoom.by(e.scale / g0, e.clientX, e.clientY); g0 = e.scale; });
    document.addEventListener('gestureend', () => zoom.end());
    document.addEventListener('click', onClick);
    findInput.addEventListener('input', () => findNext(false));
    $('#b-heads').addEventListener('click', () => headingsAction(false));
    $('#b-recent').addEventListener('click', () => toggleRecent());
    $('#b-settings').addEventListener('click', () => toggleSettings());
    $('#b-edit').addEventListener('click', () => post({ type: 'edit' }));
    $('#b-editor').addEventListener('click', () => toggleEditors());
    document.addEventListener('mouseover', (e) => {
      const el = e.target.closest('.pop a, #side a, .home a.file, #b-open');
      const items = el && listItems();
      if (items && items.includes(el)) select(items, items.indexOf(el), false);
    });
    $('#b-expand').addEventListener('click', () => post({ type: 'expand' }));
    $('#b-close').addEventListener('click', () => post({ type: 'close' }));
    new ResizeObserver(onScroll).observe(scroller);
    post({ type: 'ready' });
  });

  window.Peek = {
    render,
    theme,
    mode(m) {
      mode = m;
      document.body.dataset.mode = m;
      if (m !== 'full') focusSide(false);
      lastCur = -2;
      if (doc) { headsButton(); onScroll(); }
    },
    sidebar: (open) => setSide(!!open, false),
    back: () => go(-1),
    forward: () => go(1),
    focus() { (findBox && !findBox.hidden ? findInput : scroller)?.focus(); },
    find: openFind,
    toggleHeadings: () => headingsAction(true),
    toggleRecent: () => toggleRecent(),
    recent: setRecent,
    home,
    editor: setEditor,
    editors: showEditors,
    // A wheel-mouse notch from Swift: a list under the pointer scrolls itself, else the page glides.
    wheel(dy, x, y) {
      const pop = document.elementFromPoint(x, y)?.closest('.pop, #side');
      if (pop) pop.scrollTop += dy;
      else glide.by(dy);
    },
    setZoom: (z) => zoom.set(z),
    zoomBy: (f, x, y) => zoom.by(f, x, y),
    zoomEnd: () => zoom.end(),
    toggleSettings: () => toggleSettings(),
    keys: setKeys,
    settings(v) { prefs = clean(v); if (doc) { keepPlace(applyPrefs); if (!settingsBox.hidden) drawSettings(); } },
    zoomStep: (d, x, y) => zoom.step(d, x, y),
    zoomReset: () => zoom.reset(),
    // Swift awaits this before printing or exporting a PDF (modules get ready; at most 5 s).
    preparePrint: () => (keepHeadings(), Promise.race([Promise.all(each('print')), new Promise((ok) => setTimeout(ok, 5000))])),
    endPrint: () => unkeepHeadings(),
    module: addModule,
    util,
    features(f) { features = f || {}; },
  };
})();
