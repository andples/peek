// Maths with KaTeX: $inline$, $$display$$ (in a paragraph or on lines of their own) and
// ```math blocks. An optional module (see "Optional modules" in viewer.js): it goes with
// this file, modules/math.css, vendor/katex/ and its <script> line in viewer.html, and
// `math = false` in config.toml switches it off. KaTeX's script, styles and fonts load the
// first time a document has maths; until then the TeX shows as written.
(() => {
  'use strict';
  const { util } = Peek;
  let ready = null;
  const load = () => (ready ??= Promise.all([
    util.script('vendor/katex/katex.min.js'),
    util.style('vendor/katex/katex.min.css'),
    util.style('modules/math.css'),
  ]).catch((e) => { ready = null; throw e; }));

  // A placeholder holding the TeX, unseen until draw() puts KaTeX's rendering in it (after
  // KaTeX's styles have loaded, so unstyled maths never shows).
  const holder = (tex, display, tag = display ? 'div' : 'span') =>
    `<${tag} class="${display ? 'math-display' : 'math'}" data-tex="${util.escape(tex)}" data-text="${util.escape(tex)}"${display ? ' data-display' : ''} data-nofind style="visibility:hidden">${util.escape(tex)}</${tag}>`;

  function draw(els) {
    for (const el of els) {
      if (!el.isConnected) continue;
      try {
        el.innerHTML = katex.renderToString(el.dataset.tex, {
          displayMode: 'display' in el.dataset, throwOnError: false, errorColor: 'var(--kw)',
        });
      } catch (_) { /* leave the TeX as written */ }
    }
    // Shown once the fonts it uses have arrived, so no symbol appears late (∫, ∑ come from
    // fonts of their own). Laying it out (still unseen) is what starts those loads.
    void document.body.offsetHeight;
    document.fonts.ready.then(() => els.forEach((el) => { el.style.visibility = ''; }));
  }

  // Pandoc's rules keep prices as text: the opening $ has no space after it, and the closing
  // $ has no space before it and no digit (here, nor letter) after it, so "$5 and $10" and
  // "$20 or $30 at most" stay as written.
  function inline(on) {
    return (state, silent) => {
      const src = state.src, start = state.pos, max = state.posMax;
      if (!on() || src.charCodeAt(start) !== 0x24 /* $ */) return false;
      const display = src.charCodeAt(start + 1) === 0x24;
      const from = start + (display ? 2 : 1);
      if (from >= max || (!display && /\s/.test(src[from]))) return false;
      let end = -1;
      for (let i = from; i < max; i++) {
        if (src[i] === '\\') { i++; continue; }
        if (src[i] !== '$') continue;
        if (display) {
          if (src[i + 1] === '$' && i + 1 < max) end = i;
        } else if (!/\s/.test(src[i - 1]) && !/[\p{L}\p{N}]/u.test(src[i + 1] || '')) {
          end = i;
        }
        break;   // the first $ closes it, or it isn't maths
      }
      if (end < 0 || !src.slice(from, end).trim()) return false;
      if (!silent) {
        const t = state.push('math_inline', 'math', 0);
        t.content = src.slice(from, end);
        t.meta = { display };
      }
      state.pos = end + (display ? 2 : 1);
      return true;
    };
  }

  // $$ on a line of its own, the TeX, then $$ (or all of it on one line).
  function block(on) {
    return (state, startLine, endLine, silent) => {
      const line = (n) => state.src.slice(state.bMarks[n] + state.tShift[n], state.eMarks[n]);
      if (!on() || state.sCount[startLine] - state.blkIndent >= 4) return false;
      const first = line(startLine);
      if (!first.startsWith('$$')) return false;
      const rest = first.slice(2).trimEnd();
      let body, last = startLine;
      if (rest.endsWith('$$')) body = rest.slice(0, -2);          // $$ x $$ on one line
      else if (rest.includes('$$')) return false;                   // $$x$$ and then text: inline
      else {
        const lines = [rest];
        for (last = startLine + 1; last < endLine; last++) {
          if (state.sCount[last] < state.blkIndent && !state.isEmpty(last)) return false;
          const l = line(last).trimEnd();
          if (l.endsWith('$$')) { lines.push(l.slice(0, -2)); break; }
          lines.push(l);
        }
        if (last >= endLine) return false;                          // never closed
        body = lines.join('\n');
      }
      if (!body.trim()) return false;
      if (silent) return true;
      const t = state.push('math_block', 'math', 0);
      t.block = true;
      t.content = body;
      t.map = [startLine, last + 1];
      t.markup = '$$';
      state.line = last + 1;
      return true;
    };
  }

  Peek.module({
    name: 'math',
    markdown(md, on) {
      md.inline.ruler.after('escape', 'math_inline', inline(on));
      md.block.ruler.before('fence', 'math_block', block(on), { alt: ['paragraph', 'reference', 'blockquote', 'list'] });
      // $$x$$ inside a paragraph is display maths too, set in a <span> as KaTeX does.
      md.renderer.rules.math_inline = (toks, i) => holder(toks[i].content, toks[i].meta.display, 'span');
      md.renderer.rules.math_block = (toks, i) => holder(toks[i].content, true) + '\n';
    },
    fence: (lang, code) => lang === 'math' && holder(code, true) + '\n',
    // Printing straight after opening: wait until the maths is drawn and its fonts are in.
    print: () => ready?.then(() => document.fonts.ready).catch(() => {}),
    // Once KaTeX is here, maths is drawn before the page is shown (no jump on reload).
    rendered(doc) {
      const els = [...doc.querySelectorAll('[data-tex]')];
      if (!els.length) return;
      if (window.katex) { draw(els); return; }
      // If KaTeX can't load, the TeX shows as written.
      load().then(() => util.keepPlace(() => draw(els)),
        (e) => { console.error(e); els.forEach((el) => { el.style.visibility = ''; }); });
    },
  });
})();
