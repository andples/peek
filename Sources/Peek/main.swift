import AppKit

enum Peek {
    static let version = "0.1.0"
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// No Dock icon or Cmd-Tab entry while only peeking; the full window switches to .regular.
app.setActivationPolicy(.accessory)
app.run()
