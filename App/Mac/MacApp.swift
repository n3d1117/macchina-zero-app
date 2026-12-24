#if os(macOS)
import AppKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate {
    private static let shared = AppDelegate()
    private var window: NSWindow?
    private var navigation: Navigation? { (window?.contentViewController as? Shell)?.navigation }

    static func main() {
        NSApplication.shared.delegate = shared
        NSApplication.shared.run()
    }

    func applicationWillFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        Appearance.apply()
        NSApp.mainMenu = menu()
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        open()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            window?.makeKeyAndOrderFront(nil)
            returned()
        }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func open() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 820), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Macchina Zero"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.contentViewController = Shell(Navigation(rootViewController: HomeViewController()))
        window.contentMinSize = CGSize(width: 380, height: 480)
        window.setContentSize(CGSize(width: 1000, height: 820))
        window.center()
        window.setFrameAutosaveName("Main")
        window.delegate = self
        self.window = window
        window.makeFirstResponder((navigation?.topViewController as? CanvasViewController)?.scrollView.content)
        window.makeKeyAndOrderFront(nil)
    }

    /// The reader is in view again.
    private func returned() { NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil) }
    func applicationDidBecomeActive(_ note: Notification) { returned() }
    func windowDidDeminiaturize(_ note: Notification) { returned() }

    func windowDidBecomeKey(_ note: Notification) { redraw() }
    func windowDidResignKey(_ note: Notification) { redraw() }

    /// A selection turns gray in a window that isn't in front.
    private func redraw() { (navigation?.topViewController as? CanvasViewController)?.canvas.requestRender() }

    // MARK: Menu

    private func menu() -> NSMenu {
        let bar = NSMenu(), name = "Macchina Zero"
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            (item.tag, item.target) = (tag, target)
            return item
        }
        @discardableResult func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title), holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            items.forEach(menu.addItem)
            holder.submenu = menu
            bar.addItem(holder)
            return menu
        }
        let services = item("Services", nil)
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        add(name, [
            item("About " + name, #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(), services, .separator(),
            item("Hide " + name, #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(), item("Quit " + name, #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("File", [item("New Story", #selector(submit), "n", target: self), .separator(), item("Close", #selector(NSWindow.performClose(_:)), "w")])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"), .separator(), item("Search", #selector(search), "f", target: self),
        ])
        let looks = item("Appearance", nil)
        looks.submenu = NSMenu(title: "Appearance")
        for (n, look) in Appearance.allCases.enumerated() { looks.submenu?.addItem(item(look.title, #selector(changeLook), tag: n, target: self)) }
        add("View", Pen.tabTitles.enumerated().map { item($1, #selector(changeTab), String($0 + 1), tag: $0, target: self) } + [
            .separator(), item("Reload", #selector(reload), "r", target: self), .separator(),
            item("Actual Size", #selector(changeSize), "0", tag: 0, target: self), item("Zoom In", #selector(changeSize), "+", tag: 1, target: self), item("Zoom Out", #selector(changeSize), "-", tag: -1, target: self),
            .separator(), looks, .separator(), item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        add("History", [item("Back", #selector(back), "[", target: self), item("Home", #selector(home), "h", [.command, .shift], target: self)])
        NSApp.windowsMenu = add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        return bar
    }

    /// The page in front, unless a sheet or a dialog waits for an answer.
    private var page: CanvasViewController? {
        guard let window, window.isVisible, window.attachedSheet == nil, window.contentView?.subviews.contains(where: { $0 is ModalView }) == false else { return nil }
        return navigation?.topViewController as? CanvasViewController
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(changeSize): return TextSize.canStep(item.tag)
        case #selector(changeLook):
            item.state = Appearance.allCases[item.tag] == Appearance.current ? .on : .off
            return true
        case #selector(back), #selector(home): return page != nil && (navigation?.viewControllers.count ?? 0) > 1
        case #selector(reload): return page?.refreshes == true
        default: return page != nil
        }
    }

    @objc private func search() { page?.handleTap(id: "search", pointPt: .zero) }
    @objc private func submit() { page?.handleTap(id: "submit", pointPt: .zero) }
    @objc private func reload() { _ = page?.reload() }
    @objc private func back() { page?.navigationController?.popViewController(animated: true) }
    @objc private func home() { page?.navigationController?.popToRootViewController(animated: true) }
    @objc private func changeTab(_ item: NSMenuItem) { page?.handleTap(id: "nav.\(item.tag)", pointPt: .zero) }
    @objc private func changeSize(_ item: NSMenuItem) { TextSize.step(item.tag) }
    @objc private func changeLook(_ item: NSMenuItem) { Appearance.current = Appearance.allCases[item.tag] }
}
#endif
