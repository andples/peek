# Peek

A Markdown viewer for macOS that pops up over whatever you're doing, like Arc's peek,
and expands into a normal window when you want to stay.

- **Peek** (default): a rounded popup in the middle of the screen, the rest dimmed.
  `esc` or a click outside closes it and hands focus back to the app you were in.
- **Full window**: `⌘↩` grows the peek into a normal window (Dock, Cmd-Tab, full screen).
  `⌘↩` again goes back to the peek.
- Follows [utheme](../utheme) live (its client protocol), else GitHub-style light/dark.
- Reloads when the file is saved, keeping your place.
- Opens Markdown files by default: it claims `.md` on first launch (once; pick another app in
  Finder's Get Info and it stays that way). Peek ▸ Make Peek the Default sets it again.
  Zed still shows the raw text.
- Links: `#sections` jump, other `.md` files open in Peek, web links open in your browser.
  Images next to the file show up. Raw HTML renders, but scripts in documents never run.

## Keys

Vim-style, matching the leader keys of the Zed config (space is the leader). Scrolling glides:
tap `j`/`k` for a step, hold for a smooth scroll; jumps like `ctrl-d` and `gg` ease into place.

| Key | Does |
|---|---|
| `esc` `q` | close (or the open list / find box first) |
| `j` `k`, `ctrl-d` `ctrl-u`, `ctrl-f` `ctrl-b`, `gg` `G` | scroll |
| `/` | find; Enter, then `n` / `N` for next / previous |
| `i` or `⌘E` | edit in Zed (closes the peek) |
| `space o` `space f` | recent files; `1`–`9` opens one |
| `space e` | headings |
| `space p` or `⌘↩` | full window ⇄ peek |
| `space ?` | the keys |
| `⌘+` `⌘-` `⌘0` | zoom |

Opened without a file (Finder, Spotlight, the Dock), Peek shows the recent files.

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
scroll = "smooth"       # or "instant"
```

## How it's built

Swift/AppKit (`Sources/Peek`), one `WKWebView` that moves between a borderless panel (peek)
and a normal window (full). The page (`Resources/viewer.*`) renders with markdown-it and
highlight.js, bundled under `Resources/vendor` so it works offline. `peek://app/…` serves the
viewer, `peek://local/<path>` serves files next to the document.

The icon is `Icon/Peek.icon` (Icon Composer layers); `scripts/build-icon.sh` compiles it into
the committed `Icon/Assets.car` and `Icon/Peek.icns`, so building the app doesn't need Xcode.

Design: the Peek design canvas (Claude artifact).

## Next

- Phase 2: full window with a headings sidebar, back/forward, tabs.
- Phase 3: `peek --full`, a utheme integration file.
