import AppKit
import UniformTypeIdentifiers
import WebKit

/// A borderless panel that still takes keyboard focus.
final class PeekPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The dimmed screen behind a peek. Clicking it closes the peek.
final class ScrimView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the one web view and moves it between the peek panel and the full window.
final class PeekController: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate, NSMenuItemValidation {
    enum Mode { case peek, full }

    private(set) var mode: Mode = .peek
    private(set) var fileURL: URL?

    private let config = Config.load()
    private let webView: WKWebView
    private let container = NSView()
    private let panel: PeekPanel
    private let scrim: NSWindow
    private var fullWindow: NSWindow?
    private var ready = false
    private var queued: [String] = []
    private var watcher: FileWatcher?
    private var theme: ThemeFollower?
    private var palette: Palette?
    private var closing = false

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(SchemeHandler(), forURLScheme: "peek")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 880, height: 780), configuration: cfg)
        panel = PeekPanel(contentRect: NSRect(x: 0, y: 0, width: 880, height: 780),
                          styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        scrim = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()

        webView.configuration.userContentController.add(WeakMessageHandler(self), name: "peek")
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        webView.isInspectable = true
        webView.pageZoom = CGFloat(UserDefaults.standard.object(forKey: "zoom") as? Double ?? 1)
        webView.autoresizingMask = [.width, .height]

        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        webView.frame = container.bounds
        container.addSubview(webView)

        panel.contentView = container
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.delegate = self

        let shade = ScrimView()
        shade.wantsLayer = true
        shade.onClick = { [weak self] in self?.closePeek(returnFocus: true) }
        scrim.contentView = shade
        scrim.isOpaque = false
        scrim.backgroundColor = .clear
        scrim.hasShadow = false
        scrim.level = .floating
        scrim.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        scrim.isReleasedWhenClosed = false
        scrim.animationBehavior = .none

        webView.load(URLRequest(url: URL(string: "peek://app/viewer.html")!))

        if config.theme == "utheme" {
            let t = ThemeFollower(app: "peek", version: Peek.version)
            t.onChange = { [weak self] p in self?.apply(p) }
            theme = t
            t.start()
        } else {
            apply(nil)
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemAppearanceChanged),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }

    func shutdown() {
        theme?.stop()
    }

    // MARK: Opening

    func open(_ url: URL, full: Bool) {
        load(url.standardizedFileURL)
        if full || mode == .full { showFull() } else { showPeek() }
    }

    /// Peek opened with no file (Dock, Finder, Spotlight): show the last file, or the recent list.
    func reopen() {
        if fileURL == nil {
            js("Peek.home(\(jsonLiteral(recentList())))")
            showPeek()
        } else if mode == .full {
            showFull()
        } else {
            showPeek()
        }
    }

    @objc func openDocument(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType("net.daringfireball.markdown"), .plainText].compactMap { $0 }
        p.allowsMultipleSelection = false
        p.message = "Choose a Markdown file to peek at"
        NSApp.activate(ignoringOtherApps: true)
        if p.runModal() == .OK, let url = p.url { open(url, full: false) }
    }

    private func load(_ url: URL, hash: String? = nil) {
        fileURL = url
        remember(url)
        render(keepScroll: false, hash: hash)
        js("Peek.recent(\(jsonLiteral(recentList())))")
        watcher = FileWatcher(url: url) { [weak self] in self?.render(keepScroll: true) }
        fullWindow?.title = url.lastPathComponent
        fullWindow?.representedURL = url
    }

    private func render(keepScroll: Bool, hash: String? = nil) {
        guard let url = fileURL else { return }
        let text: String
        if let data = try? Data(contentsOf: url) {
            text = String(decoding: data, as: UTF8.self)
        } else {
            text = "# Can't read this file\n\n`\(url.path)`\n"
        }
        let dir = url.deletingLastPathComponent()
        let info: [String: Any] = [
            "name": url.lastPathComponent,
            "dir": tildePath(dir.path),
            "base": SchemeHandler.localURL(forDirectory: dir),
            "keepScroll": keepScroll,
            "hash": hash ?? NSNull(),
            "editor": editorName,
            "smooth": config.smoothScroll,
            "path": url.path,
        ]
        js("Peek.render(\(jsonLiteral(text)), \(jsonLiteral(info)))")
    }

    // MARK: Recent files

    private static let recentKey = "recent"
    private static let recentMax = 30

    private func remember(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(Self.recentMax)), forKey: Self.recentKey)
    }

    /// Newest first, files that still exist only.
    private func recentList() -> [[String: String]] {
        let fm = FileManager.default
        return (UserDefaults.standard.stringArray(forKey: Self.recentKey) ?? [])
            .filter { fm.fileExists(atPath: $0) }
            .map { path in
                let u = URL(fileURLWithPath: path)
                return ["path": path, "name": u.lastPathComponent, "dir": tildePath(u.deletingLastPathComponent().path)]
            }
    }

    // MARK: Peek

    private func showPeek() {
        closing = false
        if panel.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            container.addSubview(webView)
        }
        js("Peek.mode('peek')")

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let w = min(920, (vf.width * 0.66).rounded())
        let h = min(920, (vf.height * 0.88).rounded())
        let target = NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h).integral
        let start = target.insetBy(dx: w * 0.015, dy: h * 0.015)

        scrim.setFrame(screen.frame, display: false)
        panel.setFrame(start, display: false)
        scrim.alphaValue = 0
        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        scrim.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)
        js("Peek.focus()")

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            scrim.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    private func closePeek(returnFocus: Bool) {
        guard panel.isVisible, !closing else { return }
        closing = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            scrim.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.panel.orderOut(nil)
            self.scrim.orderOut(nil)
            self.closing = false
            // Hand focus back to whatever was in front (Zed, Finder…).
            if returnFocus, self.mode == .peek { NSApp.hide(nil) }
        })
    }

    // MARK: Full window

    private func makeFullWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.minSize = NSSize(width: 480, height: 360)
        w.delegate = self
        w.contentView = NSView()
        w.setFrameAutosaveName("PeekFullWindow")
        fullWindow = w
        apply(palette)
        return w
    }

    private func showFull() {
        guard let url = fileURL else { return }
        let w = fullWindow ?? makeFullWindow()
        let from: NSRect? = panel.isVisible ? panel.frame : nil
        mode = .full
        w.title = url.lastPathComponent
        w.representedURL = url

        webView.removeFromSuperview()
        if let content = w.contentView {
            webView.frame = content.bounds
            content.addSubview(webView)
        }
        js("Peek.mode('full')")

        panel.orderOut(nil)
        scrim.orderOut(nil)
        NSApp.setActivationPolicy(.regular)

        var target = w.frame
        if !w.setFrameUsingName("PeekFullWindow") || w.frame.width < 200 {
            let vf = (panel.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            let width = min(1280, (vf.width * 0.84).rounded())
            let height = (vf.height * 0.9).rounded()
            w.setFrame(NSRect(x: vf.midX - width / 2, y: vf.midY - height / 2, width: width, height: height), display: false)
        }
        target = w.frame
        if let from { w.setFrame(from, display: false) }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(webView)
        if from != nil { w.setFrame(target, display: true, animate: true) }
        js("Peek.focus()")
    }

    /// Full window back to a peek.
    private func shrink() {
        guard let w = fullWindow else { return }
        w.saveFrame(usingName: "PeekFullWindow")
        mode = .peek
        w.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        showPeek()
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, w === fullWindow else { return }
        mode = .peek
        webView.removeFromSuperview()
        webView.frame = container.bounds
        container.addSubview(webView)
        js("Peek.mode('peek')")
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Like a popover: switching to another app closes the peek.
        guard (notification.object as? NSWindow) === panel, mode == .peek else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.mode == .peek, !self.panel.isKeyWindow else { return }
            self.closePeek(returnFocus: false)
        }
    }

    // MARK: Actions (menu items and the page's buttons)

    @objc func closeView(_ sender: Any?) {
        if mode == .full { fullWindow?.performClose(nil) } else { closePeek(returnFocus: true) }
    }

    @objc func toggleFull(_ sender: Any?) {
        if mode == .peek { showFull() } else { shrink() }
    }

    @objc func find(_ sender: Any?) { js("Peek.find()") }
    @objc func toggleHeadings(_ sender: Any?) { js("Peek.toggleHeadings()") }

    @objc func zoomIn(_ sender: Any?) { setZoom(webView.pageZoom * 1.1) }
    @objc func zoomOut(_ sender: Any?) { setZoom(webView.pageZoom / 1.1) }
    @objc func zoomReset(_ sender: Any?) { setZoom(1) }

    private func setZoom(_ z: CGFloat) {
        webView.pageZoom = min(3, max(0.5, z))
        UserDefaults.standard.set(Double(webView.pageZoom), forKey: "zoom")
    }

    private var editorURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: config.editor)
    }

    private var editorName: String {
        guard let u = editorURL else { return "TextEdit" }
        return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
    }

    @objc func editInEditor(_ sender: Any?) {
        guard let url = fileURL else { return }
        let app = editorURL ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        if mode == .peek { closePeek(returnFocus: false) }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleFull(_:)):
            item.title = mode == .full ? "Back to Peek" : "Full Window"
            return fileURL != nil
        case #selector(editInEditor(_:)):
            item.title = "Edit in \(editorName)"
            return fileURL != nil
        case #selector(closeView(_:)), #selector(find(_:)), #selector(toggleHeadings(_:)):
            return fileURL != nil && (panel.isVisible || fullWindow?.isVisible == true)
        default:
            return true
        }
    }

    // MARK: Page messages and navigation

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            ready = true
            let q = queued
            queued = []
            q.forEach { webView.evaluateJavaScript($0) }
        case "rendered":
            snapshotForDebugging()
        case "close": closeView(nil)
        case "expand": toggleFull(nil)
        case "edit": editInEditor(nil)
        case "openPath":
            if let path = body["path"] as? String { load(URL(fileURLWithPath: path)) }
        case "openDialog": openDocument(nil)
        case "open":
            if let s = body["url"] as? String, let u = URL(string: s) { follow(u) }
        default: break
        }
    }

    /// A link in the document: other Markdown opens here, everything else in its own app.
    private func follow(_ url: URL) {
        if url.scheme == "peek", url.host == "local" {
            let file = URL(fileURLWithPath: url.path)
            if Self.markdownExtensions.contains(file.pathExtension.lowercased()) {
                load(file, hash: url.fragment)
            } else {
                NSWorkspace.shared.open(file)
            }
        } else if let scheme = url.scheme, ["http", "https", "mailto"].contains(scheme) {
            if mode == .peek { closePeek(returnFocus: false) }
            NSWorkspace.shared.open(url)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        if url?.absoluteString == "peek://app/viewer.html" || action.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if let url, action.navigationType == .linkActivated { follow(url) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        queued = []
        webView.load(URLRequest(url: URL(string: "peek://app/viewer.html")!))
        apply(palette)
        js("Peek.mode('\(mode == .full ? "full" : "peek")')")
        render(keepScroll: false)
    }

    /// `PEEK_SNAPSHOT=/path/to.png`: save a picture of the page after it renders (for
    /// checking the look without screen-recording access).
    private func snapshotForDebugging() {
        guard let path = ProcessInfo.processInfo.environment["PEEK_SNAPSHOT"], !path.isEmpty else { return }
        if let script = ProcessInfo.processInfo.environment["PEEK_SNAPSHOT_JS"] {
            webView.evaluateJavaScript(script)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.webView.takeSnapshot(with: nil) { image, _ in
                guard let image, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    private func js(_ script: String) {
        if ready { webView.evaluateJavaScript(script) } else { queued.append(script) }
    }

    // MARK: Theme

    @objc private func systemAppearanceChanged() {
        if palette == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.apply(nil) } }
    }

    private func apply(_ p: Palette?) {
        palette = p
        let dark: Bool
        let bg: NSColor
        let fg: NSColor
        if let p, let b = p.hex("background").flatMap(NSColor.init(hex:)), let f = p.hex("foreground").flatMap(NSColor.init(hex:)) {
            dark = p.isDark
            bg = b
            fg = f
        } else {
            dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            bg = NSColor(hex: dark ? "#0d1117" : "#ffffff")!
            fg = NSColor(hex: dark ? "#e6edf3" : "#1f2328")!
        }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.appearance = appearance
        fullWindow?.appearance = appearance
        container.layer?.backgroundColor = bg.cgColor
        container.layer?.borderColor = bg.mixed(with: fg, dark ? 0.16 : 0.13).cgColor
        let shade = dark ? NSColor.black.withAlphaComponent(0.45) : fg.withAlphaComponent(0.2)
        scrim.contentView?.layer?.backgroundColor = shade.cgColor
        fullWindow?.backgroundColor = bg.mixed(with: fg, 0.04)

        if let p {
            var vals = p.values
            vals["mode"] = p.mode
            vals["name"] = p.name
            js("Peek.theme(\(jsonLiteral(vals)))")
        } else {
            js("Peek.theme(null, \(dark ? "'dark'" : "'light'"))")
        }
    }
}
