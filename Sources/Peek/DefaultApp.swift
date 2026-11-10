import AppKit
import UniformTypeIdentifiers

/// Peek as the app that opens Markdown files (Finder double-click, `open notes.md`).
/// It claims that once, on its first launch as an installed app; if you later pick another
/// app in Finder's Get Info, it leaves that alone. Peek ▸ Make Peek the Default does it again.
final class DefaultApp: NSObject {
    static let shared = DefaultApp()
    private static let claimedKey = "claimedMarkdown"
    static let markdown = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md")!

    /// Called at launch. Skipped for `swift run` builds, so a development copy never takes over.
    func claimOnFirstLaunch() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: Self.claimedKey), Self.isInstalledCopy else { return }
        d.set(true, forKey: Self.claimedKey)
        claim(report: false)
    }

    /// An installed Peek.app, not `swift run` or the repo's build/Peek.app.
    private static var isInstalledCopy: Bool {
        let path = Bundle.main.bundlePath
        return path.hasSuffix(".app") && !path.hasSuffix("/build/Peek.app")
    }

    @objc func makeDefault(_ sender: Any?) { claim(report: true) }

    private func claim(report: Bool) {
        let app = Bundle.main.bundleURL
        Task { @MainActor in
            var failure: Error?
            do { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: Self.markdown) }
            catch { failure = error }
            guard report else { return }
            let alert = NSAlert()
            alert.messageText = failure == nil ? "Peek now opens Markdown files." : "Couldn't make Peek the default."
            alert.informativeText = failure?.localizedDescription ?? "Zed still shows them as text when you open them from Zed."
            alert.runModal()
        }
    }
}
