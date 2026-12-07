import AppKit

/// The menu bar (only visible in the full window). Its key equivalents also work while
/// peeking, which is how Cmd-W, Cmd-E, Cmd-Return, Cmd-C and Cmd-F reach the app.
/// The keys come from [keys] in config.toml (applyKeys), by action name.
enum MainMenu {
    /// Action name (as in [keys]) -> its menu item.
    private static var keyed: [String: NSMenuItem] = [:]

    static func applyKeys(_ keys: KeyMap) {
        for (action, item) in keyed {
            if let k = keys.menuKey(action), let (equiv, mods) = KeyMap.keyEquivalent(k) {
                item.keyEquivalent = equiv
                item.keyEquivalentModifierMask = mods
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
        }
    }

    static func build(_ peek: PeekController) -> NSMenu {
        let main = NSMenu()

        func menu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem()
            let sub = NSMenu(title: title)
            items.forEach(sub.addItem)
            item.submenu = sub
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector, _ id: String? = nil, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = target
            if let id { keyed[id] = i }
            return i
        }

        func editWith(_ peek: PeekController) -> NSMenuItem {
            let i = NSMenuItem(title: "Edit With", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Edit With")
            sub.delegate = peek   // filled when opened: the apps that edit Markdown
            i.submenu = sub
            return i
        }

        menu("Peek", [
            item("About Peek", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(PeekController.toggleSettings(_:)), "settings", target: peek),
            .separator(),
            item("Make Peek the Default for Markdown", #selector(DefaultApp.makeDefault(_:)), target: DefaultApp.shared),
            .separator(),
            item("Hide Peek", #selector(NSApplication.hide(_:)), "hide"),
            item("Quit Peek", #selector(NSApplication.terminate(_:)), "quit"),
        ])
        menu("File", [
            item("Open…", #selector(PeekController.openDocument(_:)), "open", target: peek),
            item("Edit in Zed", #selector(PeekController.editInEditor(_:)), "edit", target: peek),
            editWith(peek),
            .separator(),
            item("Export as PDF…", #selector(PeekController.exportPDF(_:)), "export_pdf", target: peek),
            item("Print…", #selector(PeekController.printDocument(_:)), "print", target: peek),
            .separator(),
            item("Close", #selector(PeekController.closeView(_:)), "close_window", target: peek),
        ])
        menu("Edit", [
            item("Copy", #selector(NSText.copy(_:)), "copy"),
            item("Select All", #selector(NSText.selectAll(_:)), "select_all"),
            .separator(),
            item("Find…", #selector(PeekController.find(_:)), "find", target: peek),
        ])
        menu("View", [
            item("Full Window", #selector(PeekController.toggleFull(_:)), "toggle_window", target: peek),
            item("Headings", #selector(PeekController.toggleHeadings(_:)), "headings", target: peek),
            .separator(),
            item("Zoom In", #selector(PeekController.zoomIn(_:)), "zoom_in", target: peek),
            item("Zoom Out", #selector(PeekController.zoomOut(_:)), "zoom_out", target: peek),
            item("Actual Size", #selector(PeekController.zoomReset(_:)), "zoom_reset", target: peek),
        ])
        menu("Go", [
            item("Back", #selector(PeekController.goBack(_:)), "back", target: peek),
            item("Forward", #selector(PeekController.goForward(_:)), "forward", target: peek),
        ])
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "minimize"),
        ])
        return main
    }
}
