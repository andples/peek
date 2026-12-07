# Peek

A minimal MacOS Markdown viewer built to be clean, quick and customisable.

- Opens as a popup over your current app, or as a normal window 
- Vim inspired hotkeys for scrolling, search and navigation
- Reloads immediately when the file changes
- Links to other Markdown files open in Peek
- Maths with KaTeX, and diagrams with Mermaid as an optional extra

## Install

Requires macOS and Swift.

```sh
./scripts/build-app.sh --install   # builds Peek.app into /Applications
open -a Peek notes.md
```

Mermaid diagrams are left out by default because they add about 5.5 MB. To include them, add
`--with-diagrams` to the build command.

Peek sets itself as the default app for `.md` files the first time it runs.

## Keys

Space is the leader key.

| Key | Action |
|---|---|
| `esc` / `q` | close |
| `j` `k` `ctrl-d` `ctrl-u` `gg` `G` | scroll |
| `/` followed by `n` `N` | search |
| `i` / `⌘E` | open in your editor |
| `space o` | recent files |
| `space e` | document headings (a sidebar in the window) |
| `ctrl-o` `ctrl-i` or `⌘[` `⌘]` | back and forward |
| `⌘↩` / `space p` | switch between popup and window |
| `⌘+` `⌘-` `⌘0`, ⌘-scroll or pinch | zoom |
| `⌘,` | reading settings (font, size, width) |
| `⌘P` | print |
| `space ?` | all keys |

Every key can be changed in the `[keys]` section of the config.

## Config

The app's config can be found at `~/.config/peek/config.toml`,
with the following settings:

```toml
theme = "system"        # or "utheme" see below:
open_in = "popup"       # or "window" to open files in the full window
sidebar = true          # headings sidebar in the window
editor = "dev.zed.Zed"  # bundle id of your editor
scroll = "smooth"       # or "instant"
zoom = 1.0              # 0.5 to 3
font = "sans"           # "serif", "mono" or "rounded"
size = 15               # 12 to 24
width = "normal"        # "narrow" or "wide"
padding = "normal"      # "compact" or "roomy"
spacing = "normal"      # "tight" or "airy"
math = true             # maths with KaTeX
diagrams = true         # diagrams with Mermaid, if built --with-diagrams
```

Peek creates the file the first time it runs, saves changes you make in the app to it, and picks up edits you make by hand straight away.

## Development

```sh
swift run Peek file.md
```

Peek is Swift/AppKit around a single `WKWebView`. Pages are rendered with markdown-it and
highlight.js, which are bundled in `Resources/vendor`.

## License

MIT

*The theme can be customised with [utheme](https://github.com/andples/utheme).*
