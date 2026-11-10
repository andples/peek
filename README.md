# Peek

A Markdown viewer for macOS that pops up over whatever you're doing, like Arc's peek,
and expands into a normal window when you want to stay.

- **Peek** (default): a rounded popup in the middle of the screen, the rest dimmed.
  `esc` or a click outside closes it and hands focus back to the app you were in.
- **Full window**: `⌘↩` grows the peek into a normal window (Dock, Cmd-Tab, full screen).
  `⌘↩` again goes back to the peek.
- Follows [utheme](../utheme) live (its client protocol), else GitHub-style light/dark.
- Reloads when the file is saved, keeping your place.
- Links: `#sections` jump, other `.md` files open in Peek, web links open in your browser.
  Images next to the file show up. Raw HTML renders, but scripts in documents never run.

## Keys

| Key | Does |
|---|---|
| `esc` | close the peek (or the headings list / find box) |
| `⌘↩` | full window ⇄ peek |
| `⌘E` | edit in Zed (closes the peek) |
| `t` | headings list |
| `/` or `⌘F` | find (Enter / Shift-Enter: next / previous) |
| `j` `k`, `d` `u`, `space`, `g` `G` | scroll |
| `⌘+` `⌘-` `⌘0` | zoom |
| `⌘W` | close |

## Use

```sh
./scripts/build-app.sh --install   # builds build/Peek.app and copies it to /Applications
open -a Peek notes.md              # or the `peek` command from the dotfiles
```

Development: `swift run Peek [--full] file.md`. `PEEK_SNAPSHOT=/tmp/p.png` saves a picture
of the page after each render (`PEEK_SNAPSHOT_JS='Peek.toggleHeadings()'` runs JS first),
which is how the look is checked without screen-recording access.

## Settings

`~/.config/peek/config.toml` (optional):

```toml
theme = "utheme"        # or "system"
editor = "dev.zed.Zed"  # bundle id of the app ⌘E opens
```

## How it's built

Swift/AppKit (`Sources/Peek`), one `WKWebView` that moves between a borderless panel (peek)
and a normal window (full). The page (`Resources/viewer.*`) renders with markdown-it and
highlight.js, bundled under `Resources/vendor` so it works offline. `peek://app/…` serves the
viewer, `peek://local/<path>` serves files next to the document.

Design: the Peek design canvas (Claude artifact).

## Next

- Phase 2: full window with a headings sidebar, back/forward, tabs.
- Phase 3: Peek as the default `.md` app, `peek --full`, a utheme integration file.
