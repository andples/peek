import AppKit
import UniformTypeIdentifiers
import WebKit

/// Where viewer.html and friends live: inside the .app, or the repo's Resources/ under `swift run`.
enum Resources {
    static let dir: URL = {
        if let r = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: r.appendingPathComponent("viewer.html").path) {
            return r
        }
        return URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
    }()
}

/// `peek://app/<path>` serves the viewer's own files; `peek://local/<absolute path>` serves files
/// next to the Markdown (images), so relative links resolve against the document's folder.
final class SchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = Self.fileURL(for: url) else {
            task.didFailWithError(URLError(.badURL)); return
        }
        do {
            let data = try Data(contentsOf: file)
            let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": mime, "Cache-Control": "no-store"])!
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } catch {
            task.didFailWithError(URLError(.fileDoesNotExist))
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func fileURL(for url: URL) -> URL? {
        guard url.scheme == "peek" else { return nil }
        switch url.host {
        case "app":
            let f = Resources.dir.appendingPathComponent(url.path).standardizedFileURL
            return f.path.hasPrefix(Resources.dir.standardizedFileURL.path) ? f : nil
        case "local":
            return URL(fileURLWithPath: url.path)
        default:
            return nil
        }
    }

    static func localURL(forDirectory dir: URL) -> String {
        let path = dir.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dir.path
        return "peek://local" + path + (path.hasSuffix("/") ? "" : "/")
    }
}

/// Calls `onChange` when a file changes on disk, including editors that save by replacing
/// the file (write a temp file, rename it over).
final class FileWatcher {
    private let url: URL
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var debounce: DispatchWorkItem?

    init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
        _ = arm()
    }

    deinit { source?.cancel() }

    private func arm() -> Bool {
        source?.cancel()
        source = nil
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return false }
        let s = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: .main)
        s.setEventHandler { [weak self, weak s] in
            guard let self, let s else { return }
            if !s.data.intersection([.delete, .rename]).isEmpty {
                self.rearm(tries: 20)
            } else {
                self.fire()
            }
        }
        s.setCancelHandler { Darwin.close(fd) }
        s.resume()
        source = s
        return true
    }

    /// The old file is gone; wait for the replacement to appear, then watch that.
    private func rearm(tries: Int) {
        source?.cancel()
        source = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            if self.arm() { self.fire() } else if tries > 0 { self.rearm(tries: tries - 1) }
        }
    }

    private func fire() {
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.onChange() }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
    }
}

/// A WKScriptMessageHandler that doesn't keep its target alive.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

/// Peek's own settings: `~/.config/peek/config.toml`, read once at launch.
///   theme = "utheme"   follow utheme live (default)
///   theme = "system"   GitHub-style light/dark following macOS
///   editor = "dev.zed.Zed"   bundle id of the app Cmd-E opens
///   scroll = "instant"       jump instead of gliding on vim keys (default "smooth")
struct Config {
    var theme = "utheme"
    var editor = "dev.zed.Zed"
    var smoothScroll = true

    static func load() -> Config {
        var c = Config()
        let env = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        let base = (env?.isEmpty == false) ? URL(fileURLWithPath: env!)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        guard let text = try? String(contentsOf: base.appendingPathComponent("peek/config.toml"), encoding: .utf8)
        else { return c }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[0].hasPrefix("#") else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            switch parts[0] {
            case "theme": c.theme = value
            case "editor": c.editor = value
            case "scroll": c.smoothScroll = value != "instant"
            default: break
            }
        }
        return c
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    func mixed(with other: NSColor, _ t: CGFloat) -> NSColor {
        blended(withFraction: t, of: other) ?? self
    }
}

func tildePath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}

func jsonLiteral(_ value: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) else { return "null" }
    return String(decoding: data, as: UTF8.self)
}
