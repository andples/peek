// Mermaid diagrams in ```mermaid blocks. An optional module (see "Optional modules" in
// viewer.js): it goes with this file, modules/diagrams.css, vendor/mermaid/ and its <script>
// line in viewer.html, and `diagrams = false` in config.toml switches it off.
// Mermaid is large, so it loads the first time a document has a diagram. Diagrams take the
// page's colours and are drawn again when the theme changes. Each drawing is kept (by colours
// and source), so a reload after a save puts diagrams back at once without the page jumping.
// A diagram that doesn't parse shows its source and Mermaid's message.
(() => {
  'use strict';
  const { util } = Peek;
  const FONT = '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif';
  // Printing is always light (viewer.css, @media print): the default light colours.
  const LIGHT = { bg: '#ffffff', panel: '#f6f8fa', code: '#f3f5f7', line: '#d8dee4', fg: '#1f2328',
    muted: '#59636e', accent: '#0969da', 'accent-soft': '#ddf4ff', hl: '#fff1a8' };
  const cache = new Map();          // colours + source -> { svg } or { error }
  let ready = null, queue = Promise.resolve(), gen = 0, seq = 0;

  const load = () => (ready ??= Promise.all([
    util.script('vendor/mermaid/mermaid.min.js'),
    util.style('modules/diagrams.css'),
  ]).catch((e) => { ready = null; throw e; }));

  function colours(print) {
    const css = getComputedStyle(document.documentElement);
    const v = (n) => (print ? LIGHT[n] : css.getPropertyValue('--' + n).trim()) || LIGHT[n];
    return {
      darkMode: !print && document.documentElement.classList.contains('dark'),
      fontFamily: FONT, fontSize: '14px', background: v('bg'),
      primaryColor: v('accent-soft'), primaryBorderColor: v('accent'), primaryTextColor: v('fg'),
      secondaryColor: v('panel'), tertiaryColor: v('code'), lineColor: v('muted'), textColor: v('fg'),
      mainBkg: v('accent-soft'), nodeBorder: v('accent'), titleColor: v('fg'),
      clusterBkg: v('panel'), clusterBorder: v('line'), edgeLabelBackground: v('bg'),
      noteBkgColor: v('hl'), noteTextColor: v('fg'), noteBorderColor: v('line'),
      actorBkg: v('accent-soft'), actorBorder: v('accent'), actorTextColor: v('fg'),
      signalColor: v('fg'), signalTextColor: v('fg'),
    };
  }
  const keyOf = (c, src) => JSON.stringify(c) + '\n' + src;

  // One at a time: initialize() is global, so a render must not overlap another's.
  function draw(src, c) {
    const key = keyOf(c, src);
    if (cache.has(key)) return Promise.resolve(cache.get(key));
    const job = queue.then(async () => {
      if (cache.has(key)) return cache.get(key);
      mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: 'base', themeVariables: c,
        darkMode: c.darkMode, fontFamily: FONT, suppressErrorRendering: true });
      const id = 'peek-mermaid-' + ++seq;
      // Mermaid measures in a scratch element; give it one off screen, so nothing it draws
      // there (in whatever colours) is ever seen.
      const scratch = document.createElement('div');
      scratch.style.cssText = 'position:fixed;left:-10000px;top:0;width:2000px;visibility:hidden;pointer-events:none';
      scratch.setAttribute('aria-hidden', 'true');
      document.body.append(scratch);
      let out;
      try {
        out = { svg: (await mermaid.render(id, src, scratch)).svg };
      } catch (e) {
        out = { error: String(e?.message || e || 'This diagram has an error.').trim() };
      }
      scratch.remove();
      // Anything Mermaid still put elsewhere.
      document.getElementById(id)?.remove();
      document.getElementById('d' + id)?.remove();
      if (cache.size > 200) cache.clear();
      cache.set(key, out);
      return out;
    });
    queue = job.catch(() => {});
    return job;
  }

  function show(el, r, print) {
    if (r.error) {
      if (print && el.querySelector('.diagram-error')) return;
      const box = document.createElement('div');
      box.className = 'diagram-error';
      const msg = document.createElement('div');
      msg.className = 'msg';
      msg.textContent = r.error;
      const pre = document.createElement('pre');
      const code = document.createElement('code');
      code.textContent = el.dataset.mermaid;
      pre.append(code);
      box.append(msg, pre);
      el.replaceChildren(box);
      return;
    }
    const box = document.createElement('div');
    box.className = print ? 'for-print' : 'for-screen';
    box.dataset.nofind = '';
    box.innerHTML = r.svg;      // sanitised by Mermaid (securityLevel strict); no script runs (CSP)
    const old = el.querySelector(':scope > .' + box.className);
    if (old) old.replaceWith(box);
    else {
      el.querySelector(':scope > .pending, :scope > .diagram-error')?.remove();
      if (print) el.append(box); else el.prepend(box);
    }
  }

  // After each render and theme change: every diagram in the current colours.
  function update() {
    const doc = util.doc();
    const els = doc ? [...doc.querySelectorAll('[data-mermaid]')] : [];
    const my = ++gen;
    if (!els.length) return;
    const c = colours(false);
    const todo = els.filter((el) => {
      const hit = cache.get(keyOf(c, el.dataset.mermaid));
      if (hit) show(el, hit);
      return !hit;
    });
    if (!todo.length) return;
    load().then(async () => {
      for (const el of todo) {
        const r = await draw(el.dataset.mermaid, c);
        if (my !== gen) return;
        if (el.isConnected) util.keepPlace(() => show(el, r));
      }
    }, (e) => { if (my === gen) todo.forEach((el) => show(el, { error: e.message })); });
  }

  // Before printing: a light copy of each diagram, which only print shows.
  async function forPrint() {
    const doc = util.doc();
    const els = doc ? [...doc.querySelectorAll('[data-mermaid]')] : [];
    if (!els.length) return;
    try { await load(); } catch (_) { return; }
    const c = colours(true);
    for (const el of els) show(el, await draw(el.dataset.mermaid, c), true);
  }

  Peek.module({
    name: 'diagrams',
    fence(lang, code) {
      if (lang !== 'mermaid') return;
      const src = util.escape(code);
      // Until the drawing is ready, the source holds its place unseen.
      return `<div class="diagram" data-mermaid="${src}"><pre class="pending" style="visibility:hidden"><code>${src}</code></pre></div>\n`;
    },
    rendered: update,
    theme: update,
    print: forPrint,
  });
})();
