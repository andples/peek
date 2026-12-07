import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var peek: PeekController!
    private var openedFile = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        peek = PeekController()
        NSApp.mainMenu = MainMenu.build(peek)
        MainMenu.applyKeys(peek.keyMap)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DefaultApp.shared.claimOnFirstLaunch()
        // `swift run Peek [--full] file.md` (development); `open -a Peek file.md` comes in
        // through application(_:open:) instead.
        var full = false
        var file: URL?
        for arg in CommandLine.arguments.dropFirst() {
            if arg == "--full" { full = true } else if !arg.hasPrefix("-") { file = URL(fileURLWithPath: arg) }
        }
        if let file {
            openedFile = true
            peek.open(file, full: full ? true : nil)
        }
        // Launched with nothing to show: the recent files (open events can arrive just after launch).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.openedFile else { return }
            self.peek.reopen()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last else { return }
        openedFile = true
        peek.open(url)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { peek.reopen() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        peek.shutdown()
    }
}
