import AppKit

/// The menu bar (only visible in the full window). Its key equivalents also work while
/// peeking, which is how Cmd-W, Cmd-E, Cmd-Return, Cmd-C and Cmd-F reach the app.
enum MainMenu {
    static func build(_ peek: PeekController) -> NSMenu {
        let main = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem()
            let sub = NSMenu(title: title)
            items.forEach(sub.addItem)
            item.submenu = sub
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }

        menu("Peek", [
            item("About Peek", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Make Peek the Default for Markdown", #selector(DefaultApp.makeDefault(_:)), "", target: DefaultApp.shared),
            .separator(),
            item("Hide Peek", #selector(NSApplication.hide(_:)), "h"),
            item("Quit Peek", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("File", [
            item("Open…", #selector(PeekController.openDocument(_:)), "o", target: peek),
            item("Edit in Zed", #selector(PeekController.editInEditor(_:)), "e", target: peek),
            .separator(),
            item("Close", #selector(PeekController.closeView(_:)), "w", target: peek),
        ])
        menu("Edit", [
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", #selector(PeekController.find(_:)), "f", target: peek),
        ])
        menu("View", [
            item("Full Window", #selector(PeekController.toggleFull(_:)), "\r", target: peek),
            item("Headings", #selector(PeekController.toggleHeadings(_:)), "t", [.command, .shift], target: peek),
            .separator(),
            item("Zoom In", #selector(PeekController.zoomIn(_:)), "+", target: peek),
            item("Zoom Out", #selector(PeekController.zoomOut(_:)), "-", target: peek),
            item("Actual Size", #selector(PeekController.zoomReset(_:)), "0", target: peek),
        ])
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }
}
