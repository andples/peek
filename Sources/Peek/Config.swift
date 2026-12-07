import AppKit

/// Peek's settings, as held in `~/.config/peek/config.toml` (or `$XDG_CONFIG_HOME/peek/`).
/// The file is the only place they live: Peek creates it on first launch with every setting
/// at its default, writes changes made in the app back into it, and picks up hand edits live.
struct Config: Equatable {
    var theme = "system"        // "system" or "utheme"
    var openIn = "popup"        // "popup" or "window"
    var sidebar = true          // the headings sidebar, in the window
    var editor = "dev.zed.Zed"
    var scroll = "smooth"       // "smooth" or "instant"
    var zoom = 1.0
    var font = "sans"
    var size = 15
    var width = "normal"
    var padding = "normal"
    var spacing = "normal"
    var math = true             // the optional modules (Resources/modules)
    var diagrams = true
    /// The [keys] section as written, in file order (nil value: not a string or list).
    var keys: [KeyEntry] = []

    struct KeyEntry: Equatable {
        let action: String
        let value: [String]?
    }

    var smoothScroll: Bool { scroll != "instant" }
    var opensInWindow: Bool { openIn == "window" }

    /// The optional modules switched on or off, in the shape viewer.js uses (Peek.features).
    var features: [String: Bool] { ["math": math, "diagrams": diagrams] }

    /// The reading settings in the shape viewer.js uses (Peek.settings / the "settings" message).
    var reading: [String: Any] {
        ["font": font, "size": size, "width": width, "padding": padding, "spacing": spacing]
    }

    static let choices: [String: [String]] = [
        "theme": ["system", "utheme"],
        "open_in": ["popup", "window"],
        "scroll": ["smooth", "instant"],
        "font": ["sans", "serif", "mono", "rounded"],
        "width": ["narrow", "normal", "wide"],
        "padding": ["compact", "normal", "roomy"],
        "spacing": ["tight", "normal", "airy"],
    ]

    /// Top-level keys in file order, with their value as TOML and a comment for a new file.
    var fields: [(key: String, value: String, comment: String)] {
        [
            ("theme", Toml.quote(theme), #""system" (light/dark following macOS) or "utheme""#),
            ("open_in", Toml.quote(openIn), #"open files in the "popup" or the full "window" (⌘↩ switches)"#),
            ("sidebar", String(sidebar), "show the headings sidebar in the window (space e toggles it)"),
            ("editor", Toml.quote(editor), "bundle id of the app ⌘E opens (File ▸ Edit With sets it)"),
            ("scroll", Toml.quote(scroll), #""smooth" or "instant""#),
            ("zoom", Toml.number(zoom), "document zoom, 0.5 to 3 (⌘+ ⌘- ⌘0, pinch, ⌘-scroll)"),
            ("font", Toml.quote(font), #""sans", "serif", "mono" or "rounded""#),
            ("size", String(size), "text size, 12 to 24"),
            ("width", Toml.quote(width), #""narrow", "normal" or "wide""#),
            ("padding", Toml.quote(padding), #""compact", "normal" or "roomy""#),
            ("spacing", Toml.quote(spacing), #""tight", "normal" or "airy""#),
            ("math", String(math), "maths with KaTeX: $inline$, $$display$$ and ```math blocks"),
            ("diagrams", String(diagrams), "Mermaid diagrams in ```mermaid blocks (needs a build with --with-diagrams)"),
        ]
    }

    /// Reads the file's text. Bad values are logged and left at their defaults.
    static func parse(_ text: String, warn: (String) -> Void) -> Config {
        var c = Config()
        var section = ""
        var seenKeys = Set<String>()
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                section = line.dropFirst().prefix { $0 != "]" }.trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let (key, token, _) = Toml.splitLine(raw) else { continue }
            let value = Toml.value(token)
            if section == "keys" {
                if seenKeys.contains(key) { warn("[keys] \(key) is set twice; the first one is used"); continue }
                seenKeys.insert(key)
                switch value {
                case .string(let s): c.keys.append(KeyEntry(action: key, value: [s]))
                case .list(let l): c.keys.append(KeyEntry(action: key, value: l))
                default: c.keys.append(KeyEntry(action: key, value: nil))
                }
                continue
            }
            guard section.isEmpty else { continue }
            func choice(_ field: String, _ set: (String) -> Void) {
                if case .string(let s) = value, Config.choices[field]?.contains(s) == true { set(s) }
                else { warn("\(field) = \(token) isn't one of \(Config.choices[field]!.joined(separator: ", ")); using the default") }
            }
            switch key {
            case "theme": choice(key) { c.theme = $0 }
            case "open_in": choice(key) { c.openIn = $0 }
            case "scroll": choice(key) { c.scroll = $0 }
            case "font": choice(key) { c.font = $0 }
            case "width": choice(key) { c.width = $0 }
            case "padding": choice(key) { c.padding = $0 }
            case "spacing": choice(key) { c.spacing = $0 }
            case "editor":
                if case .string(let s) = value, !s.isEmpty { c.editor = s } else { warn("editor = \(token) isn't a bundle id") }
            case "zoom":
                if let z = value.number { c.zoom = min(3, max(0.5, z)) } else { warn("zoom = \(token) isn't a number") }
            case "math", "diagrams", "sidebar":
                if case .bare(let b) = value, b == "true" || b == "false" {
                    switch key {
                    case "math": c.math = b == "true"
                    case "diagrams": c.diagrams = b == "true"
                    default: c.sidebar = b == "true"
                    }
                } else { warn("\(key) = \(token) should be true or false") }
            case "size":
                if let s = value.number { c.size = min(24, max(12, Int(s.rounded()))) } else { warn("size = \(token) isn't a number") }
            default:
                warn("unknown setting \(key)")
            }
        }
        return c
    }

    /// The top-level settings in their groups, as the file lays them out: a group's comment
    /// line (nil: none) and its keys in order. Every key in `fields` is in one group.
    static let groups: [(header: String?, keys: [String])] = [
        (nil, ["theme", "open_in", "sidebar", "editor", "scroll", "zoom"]),
        ("# Reading settings (⌘,)", ["font", "size", "width", "padding", "spacing"]),
        ("# Optional features: false leaves their blocks as plain code", ["math", "diagrams"]),
    ]

    /// The comment at the top of [keys].
    static let keysHeader = [
        "# Each action takes one key or a list of keys. A key is a character (\"j\", \"G\", \"/\")",
        "# or a name: space, esc, enter, tab, up, down, left, right, pageup, pagedown, home, end,",
        "# backspace, delete. Modifiers go in front: \"ctrl-d\", \"shift-tab\", \"cmd-shift-t\".",
        "# Keys pressed one after another are separated by a space: \"g g\", \"space o\".",
        "# cmd keys go on the menu bar, so an action uses its first one. [] unbinds an action.",
        "# Setting an action replaces all of its default keys.",
    ]

    /// Where the `#` of a new file's top-level comments goes (counted from 0).
    static let commentColumn = 24

    /// `key = value`, then its comment with the `#` at `column` (or two spaces on, if the line is longer).
    static func row(_ line: String, _ comment: String, column: Int) -> String {
        line.padding(toLength: max(column, line.count + 2), withPad: " ", startingAt: 0) + "# " + comment
    }

    /// An action's default line in [keys], without its comment.
    static func keyLine(_ a: KeyMap.Action) -> String {
        let v = a.defaults.count == 1 ? Toml.quote(a.defaults[0]) : "[" + a.defaults.map(Toml.quote).joined(separator: ", ") + "]"
        return "\(a.name) = \(v)"
    }

    /// The file Peek writes on first launch: every setting and key at its default.
    static func defaultText(_ c: Config = Config()) -> String {
        let f = Dictionary(uniqueKeysWithValues: c.fields.map { ($0.key, $0) })
        var out = [
            "# Peek's settings. Peek writes changes you make in the app (⌘, zoom, Edit With) back",
            "# to this file, and picks up edits you make here straight away.",
        ]
        for g in groups {
            out.append("")
            if let h = g.header { out.append(h) }
            out += g.keys.map { k in row("\(k) = \(f[k]!.value)", f[k]!.comment, column: commentColumn) }
        }
        out += ["", "[keys]"] + keysHeader
        let keyRows = KeyMap.actions.map { (keyLine($0), $0.help) }
        let width = (keyRows.map(\.0.count).max() ?? 0) + 2
        out += keyRows.map { row($0.0, $0.1, column: width) }
        return out.joined(separator: "\n") + "\n"
    }

    /// Settings and [keys] actions added to Peek after the file was written: each missing one
    /// is added at its default, with its comment, next to its neighbours in the default
    /// layout. Nothing already in the file changes or moves. nil: nothing was missing.
    static func addingMissing(to text: String) -> (text: String, added: [String])? {
        var lines = text.components(separatedBy: "\n")
        var added: [String] = []
        let defaults = Dictionary(uniqueKeysWithValues: Config().fields.map { ($0.key, $0) })

        /// Where things are now: top-level keys and [keys] actions by line, and the sections.
        struct Layout {
            var top: [String: Int] = [:]
            var actions: [String: Int] = [:]
            var firstSection: Int?
            var keysHeader: Int?
            var keysEnd = 0          // just after the last non-blank line of [keys]
        }
        func scan() -> Layout {
            var l = Layout()
            var section = ""
            for (n, raw) in lines.enumerated() {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("[") {
                    section = t.dropFirst().prefix { $0 != "]" }.trimmingCharacters(in: .whitespaces)
                    if l.firstSection == nil { l.firstSection = n }
                    if section == "keys", l.keysHeader == nil { l.keysHeader = n; l.keysEnd = n + 1 }
                    continue
                }
                if section == "keys", !t.isEmpty { l.keysEnd = n + 1 }
                guard !t.isEmpty, !t.hasPrefix("#"), let (key, _, _) = Toml.splitLine(raw) else { continue }
                if section.isEmpty, l.top[key] == nil { l.top[key] = n }
                if section == "keys", l.actions[key] == nil { l.actions[key] = n }
            }
            return l
        }
        /// The column of the `#` in a line's trailing comment, if it has one.
        func commentColumn(_ line: String) -> Int? {
            guard let (_, _, rest) = Toml.splitLine(line) else { return nil }
            let gap = rest.prefix { $0 == " " || $0 == "\t" }
            guard rest.dropFirst(gap.count).hasPrefix("#") else { return nil }
            return line.count - rest.count + gap.count
        }
        /// A new line with its comment lined up with a neighbour's (`col`), if it fits there.
        func line(_ text: String, _ comment: String, _ col: Int?, else fallback: Int) -> String {
            row(text, comment, column: col.flatMap { $0 >= text.count + 2 ? $0 : nil } ?? fallback)
        }
        /// Inserts a key next to the nearest one before it in `order` that the file has, else
        /// just before the nearest one after it. false: none of them is in the file.
        func insertNear(_ key: String, in order: [String], present: [String: Int], make: (Int?) -> String) -> Bool {
            let i = order.firstIndex(of: key)!
            if let prev = order[..<i].reversed().first(where: { present[$0] != nil }), let at = present[prev] {
                lines.insert(make(commentColumn(lines[at])), at: at + 1)
                return true
            }
            if let next = order[(i + 1)...].first(where: { present[$0] != nil }), let at = present[next] {
                lines.insert(make(commentColumn(lines[at])), at: at)
                return true
            }
            return false
        }

        // Top-level settings, above the first [section].
        for g in groups {
            var block: [String] = []
            for key in g.keys where scan().top[key] == nil {
                let d = defaults[key]!
                let make = { (col: Int?) in line("\(key) = \(d.value)", d.comment, col, else: Self.commentColumn) }
                if !insertNear(key, in: g.keys, present: scan().top, make: make) { block.append(make(nil)) }
                added.append(key)
            }
            guard !block.isEmpty else { continue }
            let l = scan()
            var at = l.firstSection ?? lines.count
            while at > 0 {
                let t = lines[at - 1].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || (l.firstSection != nil && t.hasPrefix("#")) { at -= 1 } else { break }
            }
            let header = g.header.map { [$0] } ?? []
            let gapAfter = at < lines.count && !lines[at].trimmingCharacters(in: .whitespaces).isEmpty ? [""] : []
            lines.insert(contentsOf: [""] + header + block + gapAfter, at: at)
        }

        // [keys] actions.
        let order = KeyMap.actions.map(\.name)
        let width = (KeyMap.actions.map { keyLine($0).count }.max() ?? 0) + 2
        var block: [String] = []
        for a in KeyMap.actions where scan().actions[a.name] == nil {
            let make = { (col: Int?) in line(keyLine(a), a.help, col, else: width) }
            let l = scan()
            if !insertNear(a.name, in: order, present: l.actions, make: make) {
                if let h = l.keysHeader {
                    // A [keys] section with no actions in it: after its last line.
                    lines.insert(make(nil), at: max(l.keysEnd, h + 1))
                } else {
                    block.append(make(nil))
                }
            }
            added.append(a.name)
        }
        if !block.isEmpty {
            // No [keys] section at all: a new one at the end.
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            lines += ["", "[keys]"] + keysHeader + block + [""]
        }
        return added.isEmpty ? nil : (lines.joined(separator: "\n"), added)
    }
}

/// Just enough TOML: `key = "string"`, numbers, one-line lists of strings, `# comments`.
enum Toml {
    enum Value {
        case string(String), list([String]), bare(String)
        var number: Double? {
            switch self {
            case .bare(let s): return Double(s)
            case .string(let s): return Double(s)
            default: return nil
            }
        }
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func number(_ d: Double) -> String { String((d * 1000).rounded() / 1000) }

    /// `  key = value   # comment` -> ("key", "value", "   # comment"), the value token exactly as written.
    static func splitLine(_ line: String) -> (key: String, token: String, rest: String)? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        let key = line[..<eq].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !key.hasPrefix("#"), !key.hasPrefix("[") else { return nil }
        let after = line[line.index(after: eq)...]
        let start = after.firstIndex { $0 != " " && $0 != "\t" } ?? after.endIndex
        let tail = after[start...]
        var end = tail.startIndex
        if tail.first == "\"" || tail.first == "'" {
            let q = tail.first!
            var i = tail.index(after: tail.startIndex)
            while i < tail.endIndex, tail[i] != q {
                if tail[i] == "\\", q == "\"", tail.index(after: i) < tail.endIndex { i = tail.index(after: i) }
                i = tail.index(after: i)
            }
            end = i < tail.endIndex ? tail.index(after: i) : i
        } else if tail.first == "[" {
            var inQuote = false
            var i = tail.startIndex
            while i < tail.endIndex {
                let ch = tail[i]
                if ch == "\\", inQuote { i = tail.index(after: i) }
                else if ch == "\"" { inQuote.toggle() }
                else if ch == "]", !inQuote { i = tail.index(after: i); break }
                if i < tail.endIndex { i = tail.index(after: i) }
            }
            end = i
        } else {
            end = tail.firstIndex { $0 == "#" } ?? tail.endIndex
            while end > tail.startIndex, tail[tail.index(before: end)] == " " || tail[tail.index(before: end)] == "\t" {
                end = tail.index(before: end)
            }
        }
        return (key, String(tail[..<end]), String(tail[end...]))
    }

    static func value(_ token: String) -> Value {
        if token.hasPrefix("\"") || token.hasPrefix("'") { return .string(unquote(token)) }
        if token.hasPrefix("[") {
            var items: [String] = []
            var i = token.index(after: token.startIndex)
            while i < token.endIndex {
                let ch = token[i]
                if ch == "\"" || ch == "'" {
                    var j = token.index(after: i)
                    while j < token.endIndex, token[j] != ch {
                        if token[j] == "\\", ch == "\"", token.index(after: j) < token.endIndex { j = token.index(after: j) }
                        j = token.index(after: j)
                    }
                    let end = j < token.endIndex ? token.index(after: j) : j
                    items.append(unquote(String(token[i..<end])))
                    i = end
                } else if ch == "]" {
                    break
                } else if ch == "," || ch == " " || ch == "\t" {
                    i = token.index(after: i)
                } else {
                    return .bare(token)   // something other than strings in the list
                }
            }
            return .list(items)
        }
        return .bare(token)
    }

    private static func unquote(_ s: String) -> String {
        guard let q = s.first else { return s }
        var body = s.dropFirst()
        if body.last == q { body = body.dropLast() }
        guard q == "\"" else { return String(body) }
        var out = ""
        var escaped = false
        for ch in body {
            if escaped {
                switch ch {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    /// Sets top-level `key = value` lines, keeping each line's comment (and its column where
    /// it can). Keys not in the file are added at the end of the top-level settings.
    static func setting(_ pairs: [(String, String)], in text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        var section = ""
        var firstSection: Int?
        var done = Set<String>()
        for (n, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") {
                section = String(t.dropFirst().prefix { $0 != "]" })
                if firstSection == nil { firstSection = n }
                continue
            }
            guard section.isEmpty, !t.hasPrefix("#"), let (key, token, rest) = splitLine(line),
                  let new = pairs.first(where: { $0.0 == key })?.1 else { continue }
            done.insert(key)
            if token == new { continue }
            let head = line[..<line.range(of: "=")!.upperBound]
            let spaces = line[head.endIndex...].prefix { $0 == " " || $0 == "\t" }
            var tail = rest
            let gap = rest.prefix { $0 == " " }
            if rest.dropFirst(gap.count).hasPrefix("#"), !gap.isEmpty {
                let width = max(1, gap.count + token.count - new.count)
                tail = String(repeating: " ", count: width) + rest.dropFirst(gap.count)
            }
            lines[n] = String(head) + spaces + new + tail
        }
        let missing = pairs.filter { !done.contains($0.0) }.map { "\($0.0) = \($0.1)" }
        if !missing.isEmpty {
            var at = firstSection ?? lines.count
            while at > 0 {
                let t = lines[at - 1].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || (firstSection != nil && t.hasPrefix("#")) { at -= 1 } else { break }
            }
            lines.insert(contentsOf: missing, at: at)
        }
        return lines.joined(separator: "\n")
    }
}

/// Owns the config file: creates it, migrates old UserDefaults values into it, writes the
/// app's changes, and watches it for hand edits.
final class ConfigStore {
    static let url: URL = {
        let env = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let base = (env?.isEmpty == false) ? URL(fileURLWithPath: env!)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("peek/config.toml")
    }()

    private(set) var config: Config
    private(set) var keys: KeyMap
    /// Called after a hand edit with the old and new settings.
    var onChange: ((Config, Config) -> Void)?
    /// The text Peek last wrote or read, so its own writes don't come back as edits.
    private var lastText: String?
    private var watcher: FileWatcher?

    init() {
        let url = Self.url
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Config.defaultText().write(to: url, atomically: true, encoding: .utf8)
        }
        let read = try? String(contentsOf: url, encoding: .utf8)
        var text = read ?? ""
        config = Config.parse(text, warn: Self.warn)
        keys = KeyMap(config.keys, warn: Self.warn)
        lastText = text
        // Settings and actions added since the file was written go in at their defaults (only
        // at launch, so a hand edit in progress isn't fought; never into a file that couldn't be read).
        if read != nil, let (filled, added) = Config.addingMissing(to: text) {
            NSLog("Peek config.toml: added %@", added.joined(separator: ", "))
            write(filled)
            text = filled
        }
        migrateUserDefaults()
        watcher = FileWatcher(url: url) { [weak self] in self?.reload() }
    }

    static func warn(_ message: String) { NSLog("Peek config.toml: %@", message) }

    /// Changes settings from the app and writes the ones that changed.
    func update(_ change: (inout Config) -> Void) {
        // A hand edit the watcher hasn't picked up yet applies first; once this writes the
        // file, the watcher would take the edit for Peek's own write and skip it.
        reload()
        var next = config
        change(&next)
        let old = Dictionary(uniqueKeysWithValues: config.fields.map { ($0.key, $0.value) })
        let pairs = next.fields.filter { old[$0.key] != $0.value }.map { ($0.key, $0.value) }
        config = next
        guard !pairs.isEmpty else { return }
        let text = (try? String(contentsOf: Self.url, encoding: .utf8)) ?? Config.defaultText()
        write(Toml.setting(pairs, in: text))
    }

    private func write(_ text: String) {
        lastText = text
        // Write through a symlink (dotfiles), not over it.
        let target = Self.url.resolvingSymlinksInPath()
        do { try text.write(to: target, atomically: true, encoding: .utf8) }
        catch { Self.warn("couldn't save: \(error.localizedDescription)") }
    }

    private func reload() {
        guard let text = try? String(contentsOf: Self.url, encoding: .utf8), text != lastText else { return }
        lastText = text
        let old = config
        config = Config.parse(text, warn: Self.warn)
        if config.keys != old.keys { keys = KeyMap(config.keys, warn: Self.warn) }
        if config != old { onChange?(old, config) }
    }

    /// Reading settings, zoom and the Edit With choice used to live in UserDefaults. Move any
    /// that are still there into the file, then forget them, so this happens once.
    private func migrateUserDefaults() {
        let d = UserDefaults.standard
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
        guard d.object(forKey: "readingSettings") != nil || d.object(forKey: "zoom") != nil
                || d.object(forKey: "editor") != nil else { return }
        update { c in
            if let s = d.dictionary(forKey: "readingSettings") {
                for (key, field) in [("font", \Config.font), ("width", \.width), ("padding", \.padding), ("spacing", \.spacing)] {
                    if let v = s[key] as? String, Config.choices[key]?.contains(v) == true { c[keyPath: field] = v }
                }
                if let size = number(s["size"]) { c.size = min(24, max(12, Int(size.rounded()))) }
            }
            if let z = number(d.object(forKey: "zoom")) { c.zoom = min(3, max(0.5, z)) }
            if let e = d.string(forKey: "editor"), !e.isEmpty { c.editor = e }
        }
        ["readingSettings", "zoom", "editor"].forEach(d.removeObject(forKey:))
    }
}

/// Every hotkey, by action. Keys without cmd work in the page (viewer.js); keys with cmd are
/// the menu bar's key equivalents (MainMenu), which also work while peeking.
struct KeyMap {
    struct Action {
        let name: String
        /// Where its non-cmd keys apply: "page", "list" (a list is open), "settings" (the ⌘, sheet).
        let context: String
        let defaults: [String]
        let help: String
        var page = true    // has a page handler (non-cmd keys work)
        var menu = false   // has a menu item (a cmd key works)
    }

    static let actions: [Action] = [
        Action(name: "close", context: "page", defaults: ["esc", "q"], help: "close the open list or find, else the popup"),
        Action(name: "scroll_down", context: "page", defaults: ["j", "down"], help: "scroll down (hold to keep going)"),
        Action(name: "scroll_up", context: "page", defaults: ["k", "up"], help: "scroll up"),
        Action(name: "half_page_down", context: "page", defaults: ["ctrl-d"], help: "half a page down"),
        Action(name: "half_page_up", context: "page", defaults: ["ctrl-u"], help: "half a page up"),
        Action(name: "page_down", context: "page", defaults: ["ctrl-f", "pagedown"], help: "a page down"),
        Action(name: "page_up", context: "page", defaults: ["ctrl-b", "pageup"], help: "a page up"),
        Action(name: "line_down", context: "page", defaults: ["ctrl-e"], help: "a little down"),
        Action(name: "line_up", context: "page", defaults: ["ctrl-y"], help: "a little up"),
        Action(name: "top", context: "page", defaults: ["g g"], help: "top"),
        Action(name: "bottom", context: "page", defaults: ["G"], help: "bottom"),
        Action(name: "find", context: "page", defaults: ["/", "space /", "cmd-f"], help: "find; enter, then next / previous", menu: true),
        Action(name: "find_next", context: "page", defaults: ["n"], help: "next match"),
        Action(name: "find_previous", context: "page", defaults: ["N"], help: "previous match"),
        Action(name: "edit", context: "page", defaults: ["i", "cmd-e"], help: "edit in your editor", menu: true),
        Action(name: "edit_with", context: "page", defaults: ["space i"], help: "edit with another app"),
        Action(name: "recent", context: "page", defaults: ["space o", "space f"], help: "recent files; 1–9 opens one"),
        Action(name: "headings", context: "page", defaults: ["space e", "cmd-shift-t"], help: "headings (in the window, the sidebar)", menu: true),
        Action(name: "back", context: "page", defaults: ["ctrl-o", "cmd-["], help: "back to where you were before a link or heading", menu: true),
        Action(name: "forward", context: "page", defaults: ["ctrl-i", "cmd-]"], help: "forward again", menu: true),
        Action(name: "toggle_window", context: "page", defaults: ["space p", "cmd-enter"], help: "switch between popup and window", menu: true),
        Action(name: "settings", context: "page", defaults: ["space ,", "cmd-,"], help: "reading settings", menu: true),
        Action(name: "keys_help", context: "page", defaults: ["space ?", "?"], help: "these keys"),
        Action(name: "zoom_in", context: "page", defaults: ["cmd-+"], help: "zoom in (or pinch, or ⌘-scroll)", menu: true),
        Action(name: "zoom_out", context: "page", defaults: ["cmd--"], help: "zoom out", menu: true),
        Action(name: "zoom_reset", context: "page", defaults: ["cmd-0"], help: "actual size", menu: true),
        Action(name: "open", context: "page", defaults: ["cmd-o"], help: "open a file", menu: true),
        Action(name: "print", context: "page", defaults: ["cmd-p"], help: "print", menu: true),
        Action(name: "export_pdf", context: "page", defaults: [], help: "export as PDF", menu: true),
        Action(name: "close_window", context: "page", defaults: ["cmd-w"], help: "close the popup or window", menu: true),
        Action(name: "copy", context: "page", defaults: ["cmd-c"], help: "copy", page: false, menu: true),
        Action(name: "select_all", context: "page", defaults: ["cmd-a"], help: "select all", page: false, menu: true),
        Action(name: "hide", context: "page", defaults: ["cmd-h"], help: "hide Peek", page: false, menu: true),
        Action(name: "quit", context: "page", defaults: ["cmd-q"], help: "quit Peek", page: false, menu: true),
        Action(name: "minimize", context: "page", defaults: ["cmd-m"], help: "minimise the window", page: false, menu: true),
        Action(name: "list_down", context: "list", defaults: ["j", "down", "tab", "ctrl-j", "ctrl-n"], help: "in a list: next"),
        Action(name: "list_up", context: "list", defaults: ["k", "up", "shift-tab", "ctrl-k", "ctrl-p"], help: "in a list: previous"),
        Action(name: "list_down_5", context: "list", defaults: ["ctrl-d"], help: "in a list: 5 down"),
        Action(name: "list_up_5", context: "list", defaults: ["ctrl-u"], help: "in a list: 5 up"),
        Action(name: "list_first", context: "list", defaults: ["g g", "home"], help: "in a list: first"),
        Action(name: "list_last", context: "list", defaults: ["G", "end"], help: "in a list: last"),
        Action(name: "list_open", context: "list", defaults: ["enter", "l", "right"], help: "in a list: open"),
        Action(name: "list_close", context: "list", defaults: ["h", "left"], help: "in a list: close it"),
        Action(name: "settings_down", context: "settings", defaults: ["j", "down", "tab"], help: "settings: next row"),
        Action(name: "settings_up", context: "settings", defaults: ["k", "up", "shift-tab"], help: "settings: previous row"),
        Action(name: "settings_more", context: "settings", defaults: ["l", "right", "+", "="], help: "settings: next option / bigger"),
        Action(name: "settings_less", context: "settings", defaults: ["h", "left", "-"], help: "settings: previous option / smaller"),
        Action(name: "settings_reset", context: "settings", defaults: ["r"], help: "settings: back to defaults"),
        Action(name: "settings_close", context: "settings", defaults: ["esc", "q", "enter", ","], help: "settings: close"),
    ]

    /// Action -> its keys, canonical ("ctrl-d", "space o", "cmd-shift-t").
    private(set) var bindings: [String: [String]] = [:]

    init(_ entries: [Config.KeyEntry] = [], warn: (String) -> Void = { _ in }) {
        let byName = Dictionary(uniqueKeysWithValues: Self.actions.map { ($0.name, $0) })
        var chosen: [String: [String]] = [:]
        for a in Self.actions { chosen[a.name] = a.defaults.compactMap(Self.normalise) }

        // The file's own bindings, checked; anything unusable keeps the action's defaults.
        var explicit: [String] = []
        for e in entries {
            guard let a = byName[e.action] else { warn("[keys] has no action called \(e.action)"); continue }
            guard let list = e.value else { warn("[keys] \(e.action) should be a key or a list of keys; using the default"); continue }
            var keys: [String] = []
            var bad: String?
            for k in list {
                guard let n = Self.normalise(k) else { bad = "\"\(k)\" isn't a key"; break }
                let cmd = Self.isCmd(n)
                if cmd, !a.menu { bad = "\"\(k)\": \(a.name) can't use a cmd key"; break }
                if cmd, n.contains(" ") { bad = "\"\(k)\": a cmd key can't be a sequence"; break }
                if !cmd, !a.page { bad = "\"\(k)\": \(a.name) only takes a cmd key"; break }
                if !cmd, n.split(separator: " ").contains(where: { $0.contains("alt-") }) { bad = "\"\(k)\": alt only works with cmd"; break }
                keys.append(n)
            }
            if let bad { warn("[keys] \(e.action): \(bad); using the default"); continue }
            chosen[a.name] = keys
            explicit.append(a.name)
        }

        // One action per key in each place. The file's bindings come first (in file order),
        // then the defaults; on a clash the first keeps the key.
        let order = explicit + Self.actions.map(\.name).filter { !explicit.contains($0) }
        var owner: [String: String] = [:]
        for name in order {
            let a = byName[name]!
            var kept: [String] = []
            var menuKey = false
            for k in chosen[name] ?? [] {
                let cmd = Self.isCmd(k)
                let slot = (cmd ? "menu" : a.context) + " " + k
                if let other = owner[slot], other != name {
                    warn("[keys] \(k) is bound to both \(other) and \(name); \(other) keeps it")
                    continue
                }
                if cmd, menuKey { warn("[keys] \(name): only the first cmd key is used (\(k) is ignored)"); continue }
                if cmd { menuKey = true }
                owner[slot] = name
                if !kept.contains(k) { kept.append(k) }
            }
            bindings[name] = kept
        }
    }

    static func isCmd(_ key: String) -> Bool { key.hasPrefix("cmd-") || key.contains("-cmd-") }

    func menuKey(_ action: String) -> String? { bindings[action]?.first(where: Self.isCmd) }

    /// What viewer.js needs: each action's page keys, every key for the help, and its description.
    var forPage: [[String: Any]] {
        Self.actions.map { a in
            let all = bindings[a.name] ?? []
            return ["name": a.name, "context": a.context, "help": a.help,
                    "keys": all.filter { !Self.isCmd($0) }, "all": all]
        }
    }

    private static let names: [String: String] = [
        "space": "space", "esc": "esc", "escape": "esc", "enter": "enter", "return": "enter",
        "tab": "tab", "up": "up", "down": "down", "left": "left", "right": "right",
        "pageup": "pageup", "pagedown": "pagedown", "home": "home", "end": "end",
        "backspace": "backspace", "delete": "delete",
    ]
    private static let modifiers: [String: String] = [
        "ctrl": "ctrl", "control": "ctrl", "alt": "alt", "opt": "alt", "option": "alt",
        "shift": "shift", "cmd": "cmd", "command": "cmd",
    ]

    /// "Ctrl-D" -> "ctrl-d", "shift-g" -> "G", "g  g" -> "g g"; nil if it isn't a key.
    static func normalise(_ s: String) -> String? {
        let parts = s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !parts.isEmpty else { return nil }
        var out: [String] = []
        for p in parts {
            var rest = Substring(p)
            var mods = Set<String>()
            while let dash = rest.firstIndex(of: "-"), dash != rest.startIndex, rest.index(after: dash) < rest.endIndex,
                  let m = modifiers[rest[..<dash].lowercased()] {
                mods.insert(m)
                rest = rest[rest.index(after: dash)...]
            }
            var key: String
            if rest.count == 1 {
                key = String(rest)
                let letter = key.lowercased() != key.uppercased()
                if mods.contains("cmd") {
                    // Menu keys are lowercase plus a shift flag: cmd-T is cmd-shift-t.
                    if letter, key != key.lowercased() { mods.insert("shift") }
                    if letter { key = key.lowercased() }
                } else if mods.contains("ctrl") {
                    // The page reads ctrl keys without case: ctrl-D is ctrl-d.
                    if letter { key = key.lowercased() }
                    mods.remove("shift")
                } else if mods.contains("shift") {
                    // A character already says whether shift is down: shift-g is G.
                    if letter { key = key.uppercased() }
                    mods.remove("shift")
                }
            } else if let n = names[rest.lowercased()] {
                key = n
            } else {
                return nil
            }
            let ordered = ["ctrl", "alt", "shift", "cmd"].filter(mods.contains)
            out.append((ordered.map { $0 + "-" }.joined()) + key)
        }
        return out.joined(separator: " ")
    }

    /// "cmd-shift-t" -> ("t", [.command, .shift]) for an NSMenuItem.
    static func keyEquivalent(_ key: String) -> (String, NSEvent.ModifierFlags)? {
        var rest = Substring(key)
        var flags: NSEvent.ModifierFlags = []
        let map: [String: NSEvent.ModifierFlags] = ["ctrl": .control, "alt": .option, "shift": .shift, "cmd": .command]
        while let dash = rest.firstIndex(of: "-"), dash != rest.startIndex, rest.index(after: dash) < rest.endIndex,
              let f = map[String(rest[..<dash])] {
            flags.insert(f)
            rest = rest[rest.index(after: dash)...]
        }
        let special: [String: Int] = [
            "enter": 0x0d, "tab": 0x09, "esc": 0x1b, "space": 0x20, "backspace": 0x08, "delete": 0x7f,
            "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey, "left": NSLeftArrowFunctionKey,
            "right": NSRightArrowFunctionKey, "pageup": NSPageUpFunctionKey, "pagedown": NSPageDownFunctionKey,
            "home": NSHomeFunctionKey, "end": NSEndFunctionKey,
        ]
        if rest.count == 1 { return (String(rest), flags) }
        guard let code = special[String(rest)], let scalar = UnicodeScalar(code) else { return nil }
        return (String(Character(scalar)), flags)
    }
}
