import AppKit
import UniformTypeIdentifiers
import WebKit

/// A borderless panel that still takes keyboard focus.
final class PeekPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// The web view, with pinch and ⌘-scroll turned into the page's own zoom (only the document
/// scales, smoothly, around the pointer; the header and footer stay put).
final class PeekWebView: WKWebView {
    var onZoom: ((_ factor: CGFloat, _ at: NSPoint) -> Void)?
    var onZoomStep: ((_ dir: Int, _ at: NSPoint) -> Void)?
    /// The pinch / ⌘-scroll is over: the page lays itself out at the new zoom now.
    var onZoomEnd: (() -> Void)?
    /// A wheel mouse's notch (page points, + is down). WebKit jumps a whole step per notch
    /// with no animation; the page glides it instead, like j/k.
    var onWheel: ((_ dy: CGFloat, _ at: NSPoint) -> Void)?

    /// Window point -> page point (CSS px from the top left).
    private func pagePoint(_ e: NSEvent) -> NSPoint {
        let p = convert(e.locationInWindow, from: nil)
        return NSPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }

    override func magnify(with event: NSEvent) {
        onZoom?(1 + event.magnification, pagePoint(event))
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { onZoomEnd?() }
    }

    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control])
        if mods.isEmpty, !event.hasPreciseScrollingDeltas, event.scrollingDeltaY != 0,
           event.scrollingDeltaX == 0, !event.modifierFlags.contains(.shift), let onWheel {
            onWheel(-event.scrollingDeltaY * 40, pagePoint(event))   // 40 px a line, as WebKit
            return
        }
        if !mods.isEmpty, event.hasPreciseScrollingDeltas,
           event.momentumPhase.contains(.ended) || (event.momentumPhase.isEmpty && event.phase.contains(.ended)) {
            onZoomEnd?()
        }
        guard !mods.isEmpty, event.scrollingDeltaY != 0 else { return super.scrollWheel(with: event) }
        if event.hasPreciseScrollingDeltas {
            onZoom?(exp(event.scrollingDeltaY * 0.006), pagePoint(event))
        } else {
            onZoomStep?(event.scrollingDeltaY > 0 ? 1 : -1, pagePoint(event))
        }
    }
}

/// The dimmed screen behind a peek. Clicking it closes the peek.
final class ScrimView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func rightMouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the one web view and moves it between the peek panel and the full window.
final class PeekController: NSObject, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    enum Mode { case peek, full }

    private(set) var mode: Mode = .peek
    private(set) var fileURL: URL?

    private let store = ConfigStore()
    private var config: Config { store.config }
    var keyMap: KeyMap { store.keys }
    private let webView: PeekWebView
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
    private var switching = false
    /// Whether the page's history (viewer.js) has somewhere to go, for Go ▸ Back / Forward.
    private var canGoBack = false
    private var canGoForward = false

    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(SchemeHandler(), forURLScheme: "peek")
        Self.unlockFrameRate(cfg.preferences)
        cfg.preferences.shouldPrintBackgrounds = true   // code blocks keep their shading on paper
        webView = PeekWebView(frame: NSRect(x: 0, y: 0, width: 880, height: 780), configuration: cfg)
        panel = PeekPanel(contentRect: NSRect(x: 0, y: 0, width: 880, height: 780),
                          styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        scrim = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()

        webView.configuration.userContentController.add(WeakMessageHandler(self), name: "peek")
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self
        webView.isInspectable = true
        webView.onZoom = { [weak self] f, p in self?.js("Peek.zoomBy(\(f), \(p.x), \(p.y))") }
        webView.onWheel = { [weak self] dy, p in self?.js("Peek.wheel(\(dy), \(p.x), \(p.y))") }
        webView.onZoomEnd = { [weak self] in self?.js("Peek.zoomEnd()") }
        webView.onZoomStep = { [weak self] d, p in self?.js("Peek.zoomStep(\(d), \(p.x), \(p.y))") }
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
        js("Peek.setZoom(\(config.zoom))")
        js("Peek.settings(\(jsonLiteral(config.reading)))")
        js("Peek.keys(\(jsonLiteral(keyMap.forPage)))")
        js("Peek.features(\(jsonLiteral(config.features)))")
        js("Peek.sidebar(\(config.sidebar))")
        store.onChange = { [weak self] old, new in self?.configChanged(from: old, to: new) }

        followTheme()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemAppearanceChanged),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }

    /// WebKit renders at ~60 fps even on faster screens ("Prefer Page Rendering Updates near
    /// 60fps", on by default), which judders on 75/120 Hz displays. Turn that off so scrolling
    /// and zoom animate at the display's own rate. It's a private switch, so look it up and
    /// do nothing if a later WebKit drops it.
    private static func unlockFrameRate(_ prefs: WKPreferences) {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        guard WKPreferences.responds(to: list), prefs.responds(to: set),
              let features = WKPreferences.perform(list)?.takeUnretainedValue() as? [NSObject],
              let near60 = features.first(where: {
                  ($0.value(forKey: "key") as? String) == "PreferPageRenderingUpdatesNear60FPSEnabled"
              }) else { return }
        typealias SetEnabled = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(prefs.method(for: set), to: SetEnabled.self)(prefs, set, false, near60)
    }

    func shutdown() {
        theme?.stop()
    }

    /// `theme` in config.toml: follow utheme live, or Peek's own light/dark.
    private func followTheme() {
        theme?.stop()
        theme = nil
        if config.theme == "utheme" {
            let t = ThemeFollower(app: "peek", version: Peek.version)
            t.onChange = { [weak self] p in self?.apply(p) }
            theme = t
            t.start()
        } else {
            apply(nil)
        }
    }

    /// config.toml was edited by hand: apply what changed.
    private func configChanged(from old: Config, to new: Config) {
        if new.theme != old.theme { followTheme() }
        if new.zoom != old.zoom { js("Peek.setZoom(\(new.zoom))") }
        if NSDictionary(dictionary: new.reading) != NSDictionary(dictionary: old.reading) {
            js("Peek.settings(\(jsonLiteral(new.reading)))")
        }
        if new.features != old.features { js("Peek.features(\(jsonLiteral(new.features)))") }
        if new.sidebar != old.sidebar { js("Peek.sidebar(\(new.sidebar))") }
        if new.scroll != old.scroll || new.features != old.features { render(keepScroll: true) }
        if new.editor != old.editor { cachedEditor = nil; js("Peek.editor(\(jsonLiteral(editorName)))") }
        if new.keys != old.keys {
            js("Peek.keys(\(jsonLiteral(keyMap.forPage)))")
            MainMenu.applyKeys(keyMap)
        }
        // open_in needs nothing here: it's read each time a file opens.
    }

    // MARK: Opening

    /// `full` nil: the window if it's already up, the popup if that's up, else `open_in`.
    func open(_ url: URL, full: Bool? = nil) {
        load(url.standardizedFileURL, nav: .fresh)
        let full = full ?? (!panel.isVisible && config.opensInWindow)
        if full || mode == .full { showFull() } else { showPeek() }
    }

    /// Peek opened with no file (Dock, Finder, Spotlight): show the last file, or the recent list.
    func reopen() {
        if fileURL == nil {
            js("Peek.home(\(jsonLiteral(recentList())))")
            showPeek()
        } else if mode == .full || (!panel.isVisible && config.opensInWindow) {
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
        if runModal(p) == .OK, let url = p.url { open(url) }
    }

    /// Open and save dialogs go above the peek (which floats) and hand focus back to it after.
    private func runModal(_ p: NSSavePanel) -> NSApplication.ModalResponse {
        p.level = .modalPanel
        let r = p.runModal()
        if mode == .peek, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(webView)
            js("Peek.focus()")
        }
        return r
    }

    /// How a document was reached, for the page's back / forward history: from outside Peek
    /// (a new history), by a link or the recent list (added to it), or by going back or
    /// forward to `top`, the scroll position it was left at.
    enum Nav { case fresh, link, history(top: Double) }

    private func load(_ url: URL, hash: String? = nil, nav: Nav) {
        fileURL = url
        remember(url)
        render(keepScroll: false, hash: hash, nav: nav)
        js("Peek.recent(\(jsonLiteral(recentList())))")
        watcher = FileWatcher(url: url) { [weak self] in self?.render(keepScroll: true) }
        fullWindow?.title = url.lastPathComponent
        fullWindow?.representedURL = url
    }

    private func render(keepScroll: Bool, hash: String? = nil, nav: Nav? = nil) {
        guard let url = fileURL else { return }
        let text: String
        if let data = try? Data(contentsOf: url) {
            text = String(decoding: data, as: UTF8.self)
        } else {
            text = "# Can't read this file\n\n`\(url.path)`\n"
        }
        let dir = url.deletingLastPathComponent()
        var info: [String: Any] = [
            "name": url.lastPathComponent,
            "dir": tildePath(dir.path),
            "base": SchemeHandler.localURL(forDirectory: dir),
            "keepScroll": keepScroll,
            "hash": hash ?? NSNull(),
            "editor": editorName,
            "smooth": config.smoothScroll,
            "path": url.path,
        ]
        switch nav {
        case .fresh: info["nav"] = "fresh"
        case .link: info["nav"] = "link"
        case .history(let top): info["nav"] = "history"; info["top"] = top
        case nil: break
        }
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
        let w = min(1200, (vf.width * 0.75).rounded())
        let h = min(1100, (vf.height * 0.9).rounded())
        let target = NSRect(x: vf.midX - w / 2, y: vf.midY - h / 2, width: w, height: h).integral

        // The panel gets its final size right away (the page lays out once); only its layer
        // scales in. Animating the window's frame instead makes the page re-lay itself out
        // every frame and jump about.
        scrim.setFrame(screen.frame, display: false)
        panel.setFrame(target, display: true)
        scrim.alphaValue = 0
        panel.alphaValue = 0
        NSApp.activate(ignoringOtherApps: true)
        scrim.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(webView)
        js("Peek.focus()")

        popIn(container, from: 0.97)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            scrim.animator().alphaValue = 1
        }
    }

    /// Scales a view's layer up to full size around its centre (no relayout).
    private func popIn(_ view: NSView, from s: CGFloat, duration: CFTimeInterval = 0.18) {
        guard let layer = view.layer else { return }
        let b = view.bounds
        let start = CATransform3DConcat(CATransform3DMakeScale(s, s, 1),
                                        CATransform3DMakeTranslation(b.width * (1 - s) / 2, b.height * (1 - s) / 2, 0))
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: start)
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "popIn")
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
        let content = NSView()
        content.wantsLayer = true
        w.contentView = content
        fullWindow = w
        apply(palette)
        return w
    }

    private func showFull() {
        guard let url = fileURL else { return }
        let w = fullWindow ?? makeFullWindow()
        let fromPeek = panel.isVisible
        mode = .full
        w.title = url.lastPathComponent
        w.representedURL = url

        // Fill the screen (the area between the menu bar and the Dock), not macOS full screen;
        // a window that's already up keeps its size and place.
        if fromPeek || (!w.isVisible && !w.isMiniaturized), !w.styleMask.contains(.fullScreen) {
            let mouse = NSEvent.mouseLocation
            let screen = fromPeek ? panel.screen : NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            w.setFrame((screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame, display: false)
        }

        webView.removeFromSuperview()
        if let content = w.contentView {
            webView.frame = content.bounds
            content.addSubview(webView)
        }
        js("Peek.mode('full')")

        panel.orderOut(nil)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if fromPeek { w.alphaValue = 0 }
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(webView)
        js("Peek.focus()")
        guard fromPeek else { scrim.orderOut(nil); return }
        // Already at its final size: fade and scale it in while the dimming fades out.
        if let content = w.contentView { popIn(content, from: 0.96, duration: 0.2) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            w.animator().alphaValue = 1
            scrim.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Back to a peek already (⌘↩ twice): that peek has the dimming again.
            guard let self, !self.panel.isVisible else { return }
            self.scrim.orderOut(nil)
            self.scrim.alphaValue = 1
        })
    }

    /// Full window back to a peek.
    private func shrink() {
        guard let w = fullWindow else { return }
        mode = .peek
        // Leaving the Dock (accessory policy) briefly takes focus from the app, which would
        // otherwise close the new peek as if you'd switched away.
        switching = true
        w.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
        showPeek()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.switching = false
            if self.mode == .peek, self.panel.isVisible, !self.panel.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKeyAndOrderFront(nil)
            }
        }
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
        guard (notification.object as? NSWindow) === panel, mode == .peek, !switching else { return }
        DispatchQueue.main.async { [weak self] in
            // Another of Peek's own windows (the Open dialog) taking focus isn't leaving.
            guard let self, self.mode == .peek, !self.switching, !self.panel.isKeyWindow,
                  !NSApp.isActive || NSApp.keyWindow == nil else { return }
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
    @objc func goBack(_ sender: Any?) { js("Peek.back()") }
    @objc func goForward(_ sender: Any?) { js("Peek.forward()") }
    @objc func toggleSettings(_ sender: Any?) { js("Peek.toggleSettings()") }

    // Zoom lives in the page (viewer.js), which eases between steps; it reports back to be
    // saved in config.toml.
    @objc func zoomIn(_ sender: Any?) { js("Peek.zoomStep(1)") }
    @objc func zoomOut(_ sender: Any?) { js("Peek.zoomStep(-1)") }
    @objc func zoomReset(_ sender: Any?) { js("Peek.zoomReset()") }

    // MARK: Printing and PDF
    // Both go through WebKit's print operation, so the PDF is paginated like paper and uses
    // the print styles in viewer.css (light, no header or footer). The page first draws a
    // light copy of any diagrams, which only print shows.

    private var printing = false

    @objc func printDocument(_ sender: Any?) { printPage(saveTo: nil) }

    @objc func exportPDF(_ sender: Any?) {
        guard let file = fileURL else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = file.deletingPathExtension().lastPathComponent + ".pdf"
        p.directoryURL = file.deletingLastPathComponent()
        p.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard runModal(p) == .OK, let url = p.url else { return }
        printPage(saveTo: url)
    }

    /// `url` nil: the print panel. Otherwise straight to a PDF there, with no panels.
    private func printPage(saveTo url: URL?) {
        guard let file = fileURL, !printing,
              let window = mode == .full ? fullWindow : panel, window.isVisible else { return }
        printing = true
        webView.callAsyncJavaScript("await Peek.preparePrint()", arguments: [:], in: nil, in: .page) { [weak self] _ in
            guard let self else { return }
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.topMargin = 48
            info.bottomMargin = 48
            info.leftMargin = 54
            info.rightMargin = 54
            info.isHorizontallyCentered = false
            info.isVerticallyCentered = false
            if let url {
                info.jobDisposition = .save
                info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
            }
            let op = self.webView.printOperation(with: info)
            op.jobTitle = file.deletingPathExtension().lastPathComponent
            op.showsPrintPanel = url == nil
            op.showsProgressPanel = url == nil
            op.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
            op.view?.frame = self.webView.bounds
            op.runModal(for: window, delegate: self,
                        didRun: #selector(self.printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        }
    }

    @objc private func printOperationDidRun(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        printing = false
        js("Peek.endPrint()")
        if mode == .peek, panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(webView)
            js("Peek.focus()")
        }
    }

    // MARK: Editor
    // The app ⌘E / `i` opens: `editor` in config.toml (Edit With sets it), else the system's
    // app for Markdown unless that's Peek, else TextEdit.

    private static let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")

    /// Worked out once (it's asked on every render and menu check); `editor` changing clears it.
    private var cachedEditor: URL?

    private var editorURL: URL {
        if let u = cachedEditor { return u }
        let ws = NSWorkspace.shared
        let u = ws.urlForApplication(withBundleIdentifier: config.editor)
            ?? ws.urlForApplication(toOpen: DefaultApp.markdown).flatMap { isPeek($0) ? nil : $0 }
            ?? Self.textEdit
        cachedEditor = u
        return u
    }

    private func isPeek(_ app: URL) -> Bool {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return false }
        return id == Bundle.main.bundleIdentifier || id == "com.andples.peek"
    }

    private var editorName: String { appName(editorURL) }

    private func appName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Apps that can open Markdown (and this file), Peek left out, by name.
    private func markdownApps() -> [URL] {
        let ws = NSWorkspace.shared
        var apps: [URL] = []
        if let t = UTType("net.daringfireball.markdown") { apps += ws.urlsForApplications(toOpen: t) }
        if let f = fileURL { apps += ws.urlsForApplications(toOpen: f) }
        apps += ws.urlsForApplications(toOpen: .plainText)
        var seen = Set<String>()
        return apps.filter { u in
            let id = Bundle(url: u)?.bundleIdentifier ?? u.path
            guard !isPeek(u), !seen.contains(id) else { return false }
            seen.insert(id)
            return true
        }.sorted { appName($0).localizedStandardCompare(appName($1)) == .orderedAscending }
    }

    @objc func editInEditor(_ sender: Any?) { openIn(editorURL) }

    private func openIn(_ app: URL) {
        guard let url = fileURL else { return }
        if mode == .peek { closePeek(returnFocus: false) }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Edit With ▸ app: makes it the editor and opens the file in it.
    @objc func chooseEditor(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        useEditor(app)
        openIn(app)
    }

    @objc func chooseOtherEditor(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.message = "Choose the app to edit Markdown in"
        p.prompt = "Use"
        NSApp.activate(ignoringOtherApps: true)
        guard runModal(p) == .OK, let app = p.url else { return }
        useEditor(app)
        openIn(app)
    }

    private func useEditor(_ app: URL) {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return }
        store.update { $0.editor = id }
        cachedEditor = nil
        js("Peek.editor(\(jsonLiteral(editorName)))")
    }

    /// Fills File ▸ Edit With, and the menu under the page's Edit button.
    func menuNeedsUpdate(_ menu: NSMenu) { fillEditorMenu(menu) }

    private func fillEditorMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = editorURL.standardizedFileURL
        for app in markdownApps() {
            let item = NSMenuItem(title: appName(app), action: #selector(chooseEditor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            item.state = app.standardizedFileURL == current ? .on : .off
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: "Other App…", action: #selector(chooseOtherEditor(_:)), keyEquivalent: "")
        other.target = self
        menu.addItem(other)
    }

    /// The page's own Edit With list (the ⌄ next to Edit, or `space i`), keyboard-driven.
    private var iconCache: [String: String] = [:]

    private func editorList() -> [[String: Any]] {
        let current = editorURL.standardizedFileURL
        return markdownApps().map { app in
            ["name": appName(app), "path": app.path, "icon": icon(app),
             "current": app.standardizedFileURL == current]
        }
    }

    /// The app's icon as a small PNG data URL.
    private func icon(_ app: URL) -> String {
        if let hit = iconCache[app.path] { return hit }
        let img = NSWorkspace.shared.icon(forFile: app.path)
        let px = 32
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let url = rep.representation(using: .png, properties: [:]).map { "data:image/png;base64," + $0.base64EncodedString() } ?? ""
        iconCache[app.path] = url
        return url
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleFull(_:)):
            item.title = mode == .full ? "Back to Peek" : "Full Window"
            return fileURL != nil
        case #selector(editInEditor(_:)):
            item.title = "Edit in \(editorName)"
            return fileURL != nil
        case #selector(chooseEditor(_:)), #selector(chooseOtherEditor(_:)):
            return fileURL != nil
        case #selector(closeView(_:)), #selector(find(_:)), #selector(toggleHeadings(_:)):
            return fileURL != nil && (panel.isVisible || fullWindow?.isVisible == true)
        case #selector(printDocument(_:)), #selector(exportPDF(_:)):
            return fileURL != nil && !printing && (panel.isVisible || fullWindow?.isVisible == true)
        case #selector(goBack(_:)), #selector(goForward(_:)):
            let can = item.action == #selector(goBack(_:)) ? canGoBack : canGoForward
            return can && fileURL != nil && (panel.isVisible || fullWindow?.isVisible == true)
        case #selector(toggleSettings(_:)):
            return panel.isVisible || fullWindow?.isVisible == true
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
        case "zoom":
            if let z = (body["value"] as? NSNumber)?.doubleValue { store.update { $0.zoom = min(3, max(0.5, z)) } }
        case "settings":
            if let v = body["value"] as? [String: Any] { saveReading(v) }
        case "rendered":
            snapshotForDebugging()
        case "close": closeView(nil)
        case "expand": toggleFull(nil)
        case "edit": editInEditor(nil)
        case "editors": js("Peek.editors(\(jsonLiteral(editorList())))")
        case "useEditor":
            if let path = body["path"] as? String {
                let app = URL(fileURLWithPath: path)
                useEditor(app)
                openIn(app)
            }
        case "otherEditor": chooseOtherEditor(nil)
        case "openPath":
            if let path = body["path"] as? String { load(URL(fileURLWithPath: path), nav: .link) }
        case "go":
            if let path = body["path"] as? String {
                load(URL(fileURLWithPath: path), nav: .history(top: (body["top"] as? NSNumber)?.doubleValue ?? 0))
            }
        case "history":
            canGoBack = body["back"] as? Bool ?? false
            canGoForward = body["forward"] as? Bool ?? false
        case "sidebar":
            if let open = body["open"] as? Bool { store.update { $0.sidebar = open } }
        case "openDialog": openDocument(nil)
        case "print": printDocument(nil)
        case "exportPDF": exportPDF(nil)
        case "open":
            if let s = body["url"] as? String, let u = URL(string: s) { follow(u) }
        default: break
        }
    }

    /// The ⌘, sheet changed: font, size, width, padding, spacing (viewer.js has checked them).
    private func saveReading(_ v: [String: Any]) {
        store.update { c in
            func pick(_ key: String, _ field: WritableKeyPath<Config, String>) {
                if let s = v[key] as? String, Config.choices[key]?.contains(s) == true { c[keyPath: field] = s }
            }
            pick("font", \.font)
            pick("width", \.width)
            pick("padding", \.padding)
            pick("spacing", \.spacing)
            if let n = (v["size"] as? NSNumber)?.intValue { c.size = min(24, max(12, n)) }
        }
    }

    /// A link in the document: other Markdown opens here, everything else in its own app.
    private func follow(_ url: URL) {
        if url.scheme == "peek", url.host == "local" {
            let file = URL(fileURLWithPath: url.path)
            if Self.markdownExtensions.contains(file.pathExtension.lowercased()) {
                load(file, hash: url.fragment, nav: .link)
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
        js("Peek.setZoom(\(config.zoom))")
        js("Peek.settings(\(jsonLiteral(config.reading)))")
        js("Peek.keys(\(jsonLiteral(keyMap.forPage)))")
        js("Peek.features(\(jsonLiteral(config.features)))")
        js("Peek.sidebar(\(config.sidebar))")
        js("Peek.mode('\(mode == .full ? "full" : "peek")')")
        render(keepScroll: false)
    }

    /// `PEEK_SNAPSHOT=/path/to.png`: save a picture of the page after it renders (for
    /// checking the look without screen-recording access).
    private func snapshotForDebugging() {
        guard let path = ProcessInfo.processInfo.environment["PEEK_SNAPSHOT"], !path.isEmpty else { return }
        if let script = ProcessInfo.processInfo.environment["PEEK_SNAPSHOT_JS"] {
            // What the script returns goes to the log (for checking values, not only pictures).
            webView.evaluateJavaScript(script) { result, _ in
                if let result, !(result is NSNull) { NSLog("PEEK_SNAPSHOT_JS: %@", String(describing: result)) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(ProcessInfo.processInfo.environment["PEEK_SNAPSHOT_DELAY"] ?? "") ?? 0.8)) { [weak self] in
            self?.webView.takeSnapshot(with: nil) { image, _ in
                guard let image, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: URL(fileURLWithPath: path))
            }
            // `PEEK_EXPORT_PDF=/path/to.pdf` as well: export the document there (no save panel).
            if let pdf = ProcessInfo.processInfo.environment["PEEK_EXPORT_PDF"], !pdf.isEmpty {
                self?.printPage(saveTo: URL(fileURLWithPath: pdf))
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
