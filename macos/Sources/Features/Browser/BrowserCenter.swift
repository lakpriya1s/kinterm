import AppKit
import Combine
import SwiftUI

// Where browsers are shown: beside a tab's terminal, one per tab, or as more
// tiles in Grid View, one per tab, opened for the tile you're in. ⌘⇧B (View › Browser) toggles it.
// Agents drive the same browsers through `kinterm-browser` and its MCP
// server (BrowserControlServer). See scope/designs/09-browser.md.

// Not main-actor isolated as a whole, like ReviewCenter, so views and menus
// can ask about it. Everything here runs on the main thread.
final class BrowserCenter: NSObject, ObservableObject, NSMenuItemValidation {
    static let shared = BrowserCenter()

    /// Browsers beside a tab's terminal, by tab. Each browser has tabs of
    /// its own (BrowserTabs).
    @Published private(set) var panels: [ObjectIdentifier: BrowserTabs] = [:]

    /// Browser tiles, by grid (tab group), in the order they were opened.
    @Published private(set) var gridBrowsers: [ObjectIdentifier: [BrowserTabs]] = [:]

    /// The tab each browser tile was opened for, by browser.
    private var gridOwners: [ObjectIdentifier: Weak<BaseTerminalController>] = [:]

    /// Browsers popped out into windows of their own, with the tab they
    /// came from (where they go back to).
    private var windows: [ObjectIdentifier: (browser: BrowserTabs, window: NSWindow, from: Weak<BaseTerminalController>)] = [:]
    private var titleWatchers: [ObjectIdentifier: AnyCancellable] = [:]

    @Published var panelWidth: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: "BrowserPanelWidth")
        return saved > 0 ? saved : 560
    }() {
        didSet { UserDefaults.standard.set(Double(panelWidth), forKey: "BrowserPanelWidth") }
    }

    /// Docked DevTools' height under the page in a panel.
    @Published var devToolsHeight: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: "BrowserDevToolsHeight")
        return saved > 0 ? saved : 320
    }() {
        didSet { UserDefaults.standard.set(Double(devToolsHeight), forKey: "BrowserDevToolsHeight") }
    }

    /// Whether ⌘-clicked localhost links open here instead of in your
    /// default browser.
    var opensLocalLinks: Bool {
        get { UserDefaults.standard.object(forKey: "BrowserOpensLocalLinks") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "BrowserOpensLocalLinks") }
    }

    private var lastURL: String {
        UserDefaults.standard.string(forKey: "BrowserLastURL") ?? "about:blank"
    }

    /// What the browsers downloaded since KinTerm started, newest first,
    /// from every browser. Not kept across launches: the files are in the
    /// Downloads folder.
    @Published private(set) var downloads: [BrowserDownload] = []

    /// The browser each download came from, to cancel it.
    private var downloadPages: [UInt32: Weak<BrowserPage>] = [:]

    private var menuItem: NSMenuItem?

    private override init() {
        super.init()
        // A tab's browser goes when the tab does.
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            Task { @MainActor in self?.windowWillClose(window) }
        }
    }

    /// At launch: listen for `kinterm-browser`. Cheap; nothing of the
    /// browser loads until one is opened.
    @MainActor
    func start() {
        BrowserControlServer.shared.start()
        BrowserAgentInstaller.updateInstalledCLI()
        installEditKeys()
    }

    // MARK: Edit keys

    private var editKeyMonitor: Any?

    /// ⌘C, ⌘V, ⌘X, ⌘A (and ⌘Z, ⌘⇧Z in a page) in the browser: in the page,
    /// and in text fields such as the address field. They're handled here,
    /// before anything else sees the key: KinTerm's Edit menu shortcuts
    /// follow the terminal's keybindings, and a terminal in the same window
    /// can take them first.
    @MainActor
    private func installEditKeys() {
        guard editKeyMonitor == nil else { return }
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            BrowserCenter.handleEditKey(event) ? nil : event
        }
    }

    @MainActor
    private static func handleEditKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if handleTabKey(event, mods: mods) { return true }
        guard mods == [.command] || mods == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased(),
              let window = event.window, window.isKeyWindow,
              let responder = window.firstResponder as? NSView else { return false }

        // ⌘R reloads the page, ⌘⇧R reloads it bypassing the cache, as in
        // a browser. Only when the page or its address field has the
        // keyboard: elsewhere ⌘⇧R stays Review Changes.
        if key == "r", let page = focusedPage(responder) {
            page.run(mods == [.command, .shift] ? .hardReload : .reload)
            return true
        }

        // A page (or its docked DevTools) has the keyboard.
        var view: NSView? = responder
        while let current = view {
            if let container = current as? BrowserContainerView {
                let command: BrowserEngine.Edit?
                switch (key, mods == [.command, .shift]) {
                case ("z", false): command = .undo
                case ("z", true): command = .redo
                case ("x", false): command = .cut
                case ("c", false): command = .copy
                case ("v", false): command = .paste
                case ("a", false): command = .selectAll
                default: command = nil
                }
                guard let command, let page = container.page else { return false }
                if container === page.container {
                    page.edit(command)
                    return true
                }
                // Docked DevTools: Chromium handles it (kinterm_browser.mm).
                return false
            }
            view = current.superview
        }

        // A text field in a browser window or panel, such as the address.
        guard mods == [.command], let text = responder as? NSTextView, text.isFieldEditor,
              isInBrowser(text) else { return false }
        let action: Selector
        switch key {
        case "x": action = #selector(NSText.cut(_:))
        case "c": action = #selector(NSText.copy(_:))
        case "v": action = #selector(NSText.paste(_:))
        case "a": action = #selector(NSText.selectAll(_:))
        default: return false
        }
        return NSApp.sendAction(action, to: text, from: nil)
    }

    /// Tab keys, while a page or its address field has the keyboard, as in
    /// Safari and Chrome: ⌘T a new tab, ⌘W closes the tab (the last one
    /// closes the browser), ⌘⇧] and ⌃Tab the next tab, ⌘⇧[ and ⌃⇧Tab the
    /// one before. Elsewhere these keys stay the terminal's.
    @MainActor
    private static func handleTabKey(_ event: NSEvent, mods: NSEvent.ModifierFlags) -> Bool {
        guard let window = event.window, window.isKeyWindow,
              let responder = window.firstResponder as? NSView else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        let isTab = event.keyCode == 48
        let action: ((BrowserPage) -> Void)?
        switch (mods, key) {
        case ([.command], "t"): action = { $0.tabs?.newTab() }
        case ([.command], "w"): action = { shared.closeTab($0) }
        case ([.command, .shift], "}"), ([.command, .shift], "]"): action = { $0.tabs?.selectNext(1) }
        case ([.command, .shift], "{"), ([.command, .shift], "["): action = { $0.tabs?.selectNext(-1) }
        case ([.control], _) where isTab: action = { $0.tabs?.selectNext(1) }
        case ([.control, .shift], _) where isTab: action = { $0.tabs?.selectNext(-1) }
        default: action = nil
        }
        guard let action, let page = focusedPage(responder) else { return false }
        action(page)
        return true
    }

    /// The page whose content or address field has the keyboard. Not
    /// docked DevTools: Chromium handles keys there.
    @MainActor
    private static func focusedPage(_ responder: NSView) -> BrowserPage? {
        var view: NSView? = responder
        while let current = view {
            if let container = current as? BrowserContainerView {
                guard let page = container.page, container === page.container else { return nil }
                return page
            }
            view = current.superview
        }
        guard let text = responder as? NSTextView, text.isFieldEditor, let window = text.window else { return nil }
        return shared.allPages.first { $0.addressFocused && $0.container.window === window }
    }

    /// Whether a field editor is editing a browser's address field.
    @MainActor
    private static func isInBrowser(_ text: NSTextView) -> Bool {
        guard let window = text.window else { return false }
        return shared.allPages.contains { $0.addressFocused && $0.container.window === window }
    }

    // MARK: Agents

    /// The tab a browser belongs to: the one it's beside, the one it popped
    /// out of, or the one a grid tile was opened for.
    @MainActor
    func owner(of browser: BrowserTabs) -> BaseTerminalController? {
        let controllers = NSApp.windows.compactMap { $0.windowController as? BaseTerminalController }
        if let key = panels.first(where: { $0.value === browser })?.key {
            return controllers.first { ObjectIdentifier($0) == key }
        }
        if let entry = windows[ObjectIdentifier(browser)] { return entry.from.value }
        if let owner = gridOwners[ObjectIdentifier(browser)]?.value { return owner }
        if let key = gridKey(of: browser) {
            for window in NSApp.windows where Self.gridKey(window) == key && TerminalGridModel.shared.isActive(for: window) {
                if let focused = TerminalGridModel.shared.focusedController(in: window) { return focused }
            }
        }
        return nil
    }

    @MainActor
    func owner(of page: BrowserPage) -> BaseTerminalController? {
        page.tabs.flatMap { owner(of: $0) }
    }

    /// The tab a terminal is in, from its KINTERM_SURFACE_ID.
    @MainActor
    func controller(forSurface id: String) -> BaseTerminalController? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        for window in NSApp.windows {
            guard let controller = window.windowController as? BaseTerminalController else { continue }
            if controller.surfaceTree.contains(where: { $0.id == uuid }) { return controller }
        }
        return nil
    }

    /// A terminal tab's browser: its tile in Grid View, the panel beside
    /// it, or the one that popped out of it. Never another tab's.
    @MainActor
    func browser(for controller: BaseTerminalController) -> BrowserTabs? {
        if let window = controller.gridWindow ?? controller.window,
           let browser = gridBrowser(of: controller, in: window) { return browser }
        if let browser = panel(for: controller) { return browser }
        return windows.values.first { $0.from.value === controller }?.browser
    }

    /// The page a terminal tab's agents use: the browser tab they're on (see
    /// BrowserTabs.agentPage).
    @MainActor
    func page(for controller: BaseTerminalController) -> BrowserPage? {
        browser(for: controller)?.agentTab
    }

    /// Type text into the prompt of the agent in the page's tab, without
    /// pressing Return, and give that terminal the keyboard so you can add
    /// to it and send it.
    @MainActor
    func sendToAgent(_ text: String, from page: BrowserPage) {
        guard let controller = owner(of: page) ?? frontController else { return }
        let surface = controller.surfaceTree.first { $0.programStatus != nil } ?? controller.focusedSurface
        guard let surface, let model = surface.surfaceModel else { return }
        model.sendText(text)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.focusSurface(surface)
    }

    func remember(url: String) {
        guard url.hasPrefix("http") || url.hasPrefix("file:") else { return }
        UserDefaults.standard.set(url, forKey: "BrowserLastURL")
    }

    // MARK: Tabs

    /// A browser's tabs changed: which is in front, or how many. In a grid
    /// the selected tab's DevTools are a tile, so the grid lays out again.
    @MainActor
    func tabsChanged(_ browser: BrowserTabs) {
        objectWillChange.send()
        if gridKey(of: browser) != nil { gridChanged() }
    }

    /// Close a tab; the last one closes its browser, wherever it is.
    @MainActor
    func closeTab(_ page: BrowserPage) {
        guard let browser = page.tabs else { return }
        if browser.pages.count > 1 {
            browser.close(page)
            return
        }
        if let entry = windows[ObjectIdentifier(browser)] {
            entry.window.close()
        } else if gridKey(of: browser) != nil {
            closeGridTile(browser)
        } else if let controller = owner(of: browser) {
            hidePanel(for: controller)
        }
    }

    /// The browser whose page or address field has the keyboard.
    @MainActor
    static func focusedBrowser(in window: NSWindow) -> BrowserTabs? {
        guard let responder = window.firstResponder as? NSView else { return nil }
        return focusedPage(responder)?.tabs
    }

    // MARK: Panels

    func panel(for controller: BaseTerminalController?) -> BrowserTabs? {
        guard let controller else { return nil }
        return panels[ObjectIdentifier(controller)]
    }

    @MainActor
    @discardableResult
    func showPanel(for controller: BaseTerminalController, url: String? = nil, focus: Bool = true) -> BrowserTabs {
        let browser = panels[ObjectIdentifier(controller)] ?? {
            let browser = BrowserTabs(url: url ?? lastURL)
            panels[ObjectIdentifier(controller)] = browser
            return browser
        }()
        if let url, url != browser.agentTab.url { browser.agentTab.load(url) }
        if focus { focusLater(browser.selected, addressIfBlank: true) }
        return browser
    }

    @MainActor
    func hidePanel(for controller: BaseTerminalController, byUser: Bool = true) {
        guard let browser = panels.removeValue(forKey: ObjectIdentifier(controller)) else { return }
        if byUser { AgentAutoOpen.shared.dismissed(.browser, for: controller) }
        browser.closeAll()
        // Give the keyboard back to the terminal.
        if let surface = controller.focusedSurface { controller.focusSurface(surface) }
    }

    // MARK: In a grid

    private static func gridKey(_ window: NSWindow) -> ObjectIdentifier {
        ObjectIdentifier(TerminalGridModel.groupObject(for: window))
    }

    /// The grid a tile is in.
    private func gridKey(of browser: BrowserTabs) -> ObjectIdentifier? {
        gridBrowsers.first { $0.value.contains { $0 === browser } }?.key
    }

    /// The window's grid browser tiles, in tile order.
    func gridBrowsers(for window: NSWindow?) -> [BrowserTabs] {
        guard let window, TerminalGridModel.shared.isActive(for: window) else { return [] }
        return gridBrowsers[Self.gridKey(window)] ?? []
    }

    /// The tab's browser tile in the window's grid, if it has one.
    func gridBrowser(of controller: BaseTerminalController, in window: NSWindow?) -> BrowserTabs? {
        gridBrowsers(for: window).first { gridOwners[ObjectIdentifier($0)]?.value === controller }
    }

    private func gridChanged() {
        TerminalGridModel.shared.changed()
        // Tiles move when one comes or goes; the grid re-syncs its
        // terminals on tab bar changes.
        AgentTabBarModel.setNeedsRefresh()
    }

    private func addGridTile(_ browser: BrowserTabs, for controller: BaseTerminalController, in window: NSWindow) {
        gridBrowsers[Self.gridKey(window), default: []].append(browser)
        gridOwners[ObjectIdentifier(browser)] = Weak(controller)
        gridChanged()
    }

    /// Take a tile out of its grid, without closing its pages.
    private func removeGridTile(_ browser: BrowserTabs) {
        guard let key = gridKey(of: browser) else { return }
        let rest = gridBrowsers[key]?.filter { $0 !== browser } ?? []
        gridBrowsers[key] = rest.isEmpty ? nil : rest
        gridOwners[ObjectIdentifier(browser)] = nil
        gridChanged()
    }

    /// The tab's browser tile, opening one beside the grid's others if it
    /// has none.
    @MainActor
    @discardableResult
    func openGridTile(for controller: BaseTerminalController, in window: NSWindow,
                      url: String? = nil, focus: Bool = true) -> BrowserTabs {
        let browser = gridBrowser(of: controller, in: window) ?? {
            let browser = BrowserTabs(url: url ?? lastURL)
            addGridTile(browser, for: controller, in: window)
            return browser
        }()
        if let url, url != browser.agentTab.url { browser.agentTab.load(url) }
        if focus { focusLater(browser.selected, addressIfBlank: true) }
        return browser
    }

    /// Close a grid tile and give the keyboard back to the tab it was for.
    /// Closed by the user, it stops the browser opening by itself for the
    /// tab's agent session; an agent closing it (`byUser: false`) doesn't.
    @MainActor
    func closeGridTile(_ browser: BrowserTabs, byUser: Bool = true) {
        let owner = gridOwners[ObjectIdentifier(browser)]?.value
        if byUser { AgentAutoOpen.shared.dismissed(.browser, for: owner ?? self.owner(of: browser)) }
        removeGridTile(browser)
        browser.closeAll()
        if let owner { TerminalGridModel.shared.focus(owner) }
    }

    /// The grid's tile left the screen: if that's because the grid closed,
    /// close its browser too, so it doesn't run unseen.
    @MainActor
    func gridTileDisappeared(_ browser: BrowserTabs) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let key = self.gridKey(of: browser) else { return }
            let stillShown = NSApp.windows.contains {
                Self.gridKey($0) == key && TerminalGridModel.shared.isActive(for: $0)
            }
            if !stillShown {
                self.removeGridTile(browser)
                browser.closeAll()
            }
        }
    }

    /// A page's DevTools opened, closed or moved. In a grid they're a tile
    /// of their own, so the grid lays out again.
    @MainActor
    func devToolsChanged(_ page: BrowserPage) {
        guard let browser = page.tabs, gridKey(of: browser) != nil else { return }
        objectWillChange.send()
        gridChanged()
    }

    // MARK: Opening

    private func inGrid(_ controller: BaseTerminalController) -> Bool {
        TerminalGridModel.shared.isActive(for: controller.gridWindow ?? controller.window)
    }

    /// The browser for a tab: its tile in Grid View, else its panel. Opens
    /// one if it isn't there. An address goes to the agents' tab, or with
    /// `newTab`, to the tab showing it or a new one.
    @MainActor
    @discardableResult
    func show(for controller: BaseTerminalController, url: String? = nil, focus: Bool = true,
              newTab: Bool = false) -> BrowserTabs {
        let existing = browser(for: controller)
        if newTab, let existing, let url {
            existing.show(url)
            return show(for: controller, focus: focus)
        }
        if existing != nil, let window = windows.values.first(where: { $0.from.value === controller }) {
            if let url { window.browser.agentTab.load(url) }
            return window.browser
        }
        if inGrid(controller), let window = controller.gridWindow ?? controller.window {
            return openGridTile(for: controller, in: window, url: url, focus: focus)
        }
        return showPanel(for: controller, url: url, focus: focus)
    }

    @MainActor
    func toggle(for controller: BaseTerminalController) {
        BrowserEngine.recover()
        if inGrid(controller), let window = controller.gridWindow ?? controller.window {
            if let browser = gridBrowser(of: controller, in: window) {
                closeGridTile(browser)
            } else {
                openGridTile(for: controller, in: window)
            }
        } else if panel(for: controller) != nil {
            hidePanel(for: controller)
        } else {
            showPanel(for: controller)
        }
        if browser(for: controller) != nil { AgentAutoOpen.shared.reopened(.browser, for: controller) }
    }

    /// The tab browsers open for when nothing says which: the key window's,
    /// or the frontmost terminal window's.
    @MainActor
    var frontController: BaseTerminalController? {
        let windows = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
            + NSApp.orderedWindows.filter { $0.windowController is BaseTerminalController }
        for window in windows {
            guard let controller = window.windowController as? BaseTerminalController else { continue }
            if TerminalGridModel.shared.isActive(for: window),
               let focused = TerminalGridModel.shared.focusedController(in: window) {
                return focused
            }
            return controller
        }
        return nil
    }

    /// Open a ⌘-clicked link here if it's a local dev server and that's on:
    /// in the tab already showing it, or a new tab. Returns whether it did.
    func openLink(_ url: URL) -> Bool {
        guard opensLocalLinks, BrowserEngine.isInstalled,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, BrowserPage.isLocal(host: host) else { return false }
        Task { @MainActor in
            guard let controller = self.frontController else {
                NSWorkspace.shared.open(url)
                return
            }
            self.show(for: controller, url: url.absoluteString, focus: false, newTab: true)
        }
        return true
    }

    /// Every open browser: panels, tiles and windows.
    var allBrowsers: [BrowserTabs] {
        Array(panels.values) + gridBrowsers.values.flatMap { $0 } + windows.values.map(\.browser)
    }

    /// Every open page: each browser's tabs.
    @MainActor
    var allPages: [BrowserPage] {
        allBrowsers.flatMap(\.pages)
    }

    /// A browser in a window of its own, if there is one: agents use it
    /// when the tab has none beside it.
    var windowedBrowser: BrowserTabs? {
        windows.values.max { $0.window.orderedIndex > $1.window.orderedIndex }?.browser
    }

    // MARK: Own window

    func isWindowed(_ browser: BrowserTabs) -> Bool {
        windows[ObjectIdentifier(browser)] != nil
    }

    /// Move a panel's or tile's browser into a window of its own. Its tabs
    /// reopen there at the same addresses.
    @MainActor
    func popOut(_ browser: BrowserTabs) {
        browser.prepareToMove()
        var from: BaseTerminalController?
        if let entry = panels.first(where: { $0.value === browser }) {
            panels[entry.key] = nil
            from = NSApp.windows.compactMap { $0.windowController as? BaseTerminalController }
                .first { ObjectIdentifier($0) == entry.key }
        }
        if gridKey(of: browser) != nil {
            from = gridOwners[ObjectIdentifier(browser)]?.value ?? frontController
            removeGridTile(browser)
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 420, height: 320)
        window.tabbingMode = .disallowed
        window.title = browser.selected.displayTitle
        window.contentView = NSHostingView(rootView: BrowserView(
            tabs: browser,
            placement: .window,
            close: { [weak window] in window?.close() },
            popOut: { [weak self, weak browser] in
                guard let self, let browser else { return }
                self.putBack(browser)
            }))
        window.setFrameAutosaveName("KinTermBrowserWindow")
        if !window.setFrameUsingName("KinTermBrowserWindow") {
            if let anchor = from?.window {
                window.setFrameTopLeftPoint(NSPoint(x: anchor.frame.minX + 60, y: anchor.frame.maxY - 60))
            } else {
                window.center()
            }
        }

        let id = ObjectIdentifier(browser)
        windows[id] = (browser, window, Weak(from))
        // The window's title is the tab in front's.
        titleWatchers[id] = browser.$selected
            .map { page in page.$title.map { _ in page } }
            .switchToLatest()
            .sink { [weak window] page in
                DispatchQueue.main.async { window?.title = page.displayTitle }
            }
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { browser.selected.focus() }
    }

    /// Back beside the terminal it came from (or the front one), as a
    /// panel, or as the grid's tile in Grid View.
    @MainActor
    func putBack(_ browser: BrowserTabs) {
        let id = ObjectIdentifier(browser)
        guard let entry = windows.removeValue(forKey: id) else { return }
        titleWatchers[id] = nil
        guard let controller = entry.from.value ?? frontController else {
            entry.window.close()
            browser.closeAll()
            return
        }
        // Detach the pages' views before the window goes, so they aren't
        // closed with it.
        browser.prepareToMove()
        entry.window.contentView = nil
        entry.window.close()
        if inGrid(controller), let window = controller.gridWindow ?? controller.window {
            if let old = gridBrowser(of: controller, in: window) {
                removeGridTile(old)
                old.closeAll()
            }
            addGridTile(browser, for: controller, in: window)
        } else {
            panels[ObjectIdentifier(controller)]?.closeAll()
            panels[ObjectIdentifier(controller)] = browser
        }
        controller.window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { browser.selected.focus() }
    }

    @MainActor
    private func focusLater(_ page: BrowserPage, addressIfBlank: Bool) {
        // After SwiftUI has put the view in its window.
        DispatchQueue.main.async {
            if addressIfBlank, page.url == "about:blank" {
                NotificationCenter.default.post(name: .browserFocusAddress, object: page)
            } else {
                page.focus()
            }
        }
    }

    @MainActor
    private func windowWillClose(_ window: NSWindow) {
        // A popped-out browser closes with its window.
        if let (id, entry) = windows.first(where: { $0.value.window === window }) {
            AgentAutoOpen.shared.dismissed(.browser, for: entry.from.value)
            windows[id] = nil
            titleWatchers[id] = nil
            entry.browser.closeAll()
            return
        }
        if let controller = window.windowController as? BaseTerminalController {
            if let browser = panels.removeValue(forKey: ObjectIdentifier(controller)) { browser.closeAll() }
            // A tab's grid tile goes with the tab.
            for browser in gridBrowsers.values.flatMap({ $0 }) where gridOwners[ObjectIdentifier(browser)]?.value === controller {
                removeGridTile(browser)
                browser.closeAll()
            }
        }
        // The grid's tiles go with the last window of the grid.
        let key = Self.gridKey(window)
        let others = NSApp.windows.filter { $0 !== window && $0.isVisible && Self.gridKey($0) == key }
        if others.isEmpty, let browsers = gridBrowsers.removeValue(forKey: key) {
            for browser in browsers {
                gridOwners[ObjectIdentifier(browser)] = nil
                browser.closeAll()
            }
        }
    }

    // MARK: Downloads

    @MainActor
    func downloadChanged(_ download: BrowserDownload, from page: BrowserPage) {
        if let index = downloads.firstIndex(where: { $0.id == download.id }) {
            let finished = downloads[index].state == .downloading && download.state == .complete
            downloads[index] = download
            if finished { download.finished() }
        } else {
            downloads.insert(download, at: 0)
            downloadPages[download.id] = Weak(page)
            if download.state == .complete { download.finished() }
            // The browser it started in shows its list.
            NotificationCenter.default.post(name: .browserShowDownloads, object: page)
        }
        if download.state != .downloading { downloadPages[download.id] = nil }
    }

    @MainActor
    func cancel(_ download: BrowserDownload) {
        guard download.state == .downloading else { return }
        downloadPages[download.id]?.value?.cancelDownload(id: download.id)
    }

    /// Take the finished downloads off the list (the files stay).
    func clearDownloads() {
        downloads.removeAll { $0.state != .downloading }
    }

    // MARK: Menu

    func installMenuItem() {
        guard menuItem == nil,
              let view = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "View" })?.submenu else { return }
        let item = NSMenuItem(title: "Browser", action: #selector(toggleFromMenu(_:)), keyEquivalent: "b")
        item.keyEquivalentModifierMask = [.command, .shift]
        item.target = self
        item.setImageIfDesired(systemSymbolName: "globe")

        let options = NSMenuItem(title: "Browser Options", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Browser Options")
        let address = NSMenuItem(title: "Go to Address…", action: #selector(focusAddress(_:)), keyEquivalent: "")
        address.target = self
        let reload = NSMenuItem(title: "Reload Page", action: #selector(reloadPage(_:)), keyEquivalent: "")
        reload.target = self
        let hardReload = NSMenuItem(title: "Reload Ignoring Cache", action: #selector(hardReloadPage(_:)), keyEquivalent: "")
        hardReload.target = self
        let devTools = NSMenuItem(title: "DevTools", action: #selector(openDevTools(_:)), keyEquivalent: "i")
        devTools.keyEquivalentModifierMask = [.command, .option]
        devTools.target = self
        let links = NSMenuItem(title: "Open Localhost Links Here", action: #selector(toggleLocalLinks(_:)), keyEquivalent: "")
        links.target = self
        let agents = NSMenuItem(title: "Let Agents Use the Browser…", action: #selector(connectAgents(_:)), keyEquivalent: "")
        agents.target = self
        let downloads = NSMenuItem(title: "Downloads", action: #selector(showDownloads(_:)), keyEquivalent: "l")
        downloads.keyEquivalentModifierMask = [.command, .option]
        downloads.target = self
        let profile = NSMenuItem(title: "Show Browser Profile in Finder", action: #selector(showProfile(_:)), keyEquivalent: "")
        profile.target = self
        [address, reload, hardReload, devTools, downloads, .separator(), links, agents, .separator(), profile]
            .forEach(submenu.addItem)
        options.submenu = submenu

        // After Review Changes (⌘⇧R), if it's there.
        let index = view.items.firstIndex { $0.keyEquivalent == "r" && $0.keyEquivalentModifierMask == [.command, .shift] }
        let at = index.map { $0 + 1 } ?? 0
        view.insertItem(item, at: at)
        view.insertItem(options, at: at + 1)
        menuItem = item
    }

    /// The tab the menu acts on.
    @MainActor
    private var menuController: BaseTerminalController? {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let controller = window.windowController as? BaseTerminalController else { return nil }
        if TerminalGridModel.shared.isActive(for: window),
           let focused = TerminalGridModel.shared.focusedController(in: window) {
            return focused
        }
        return controller
    }

    /// The browser the menu acts on.
    @MainActor
    private var menuBrowser: BrowserTabs? {
        if let key = NSApp.keyWindow, let entry = windows.values.first(where: { $0.window === key }) {
            return entry.browser
        }
        guard let controller = menuController else { return nil }
        if let window = controller.gridWindow ?? controller.window,
           let browser = gridBrowser(of: controller, in: window) { return browser }
        return panel(for: controller)
    }

    /// The page the menu acts on: its browser's tab in front.
    @MainActor
    private var menuPage: BrowserPage? { menuBrowser?.selected }

    @MainActor
    @objc private func toggleFromMenu(_ sender: Any?) {
        guard let controller = menuController else { return }
        toggle(for: controller)
    }

    @MainActor
    @objc private func focusAddress(_ sender: Any?) {
        guard let controller = menuController else { return }
        let page = menuPage ?? show(for: controller).selected
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .browserFocusAddress, object: page)
        }
    }

    @MainActor
    @objc private func reloadPage(_ sender: Any?) {
        menuPage?.run(.reload)
    }

    @MainActor
    @objc private func hardReloadPage(_ sender: Any?) {
        menuPage?.run(.hardReload)
    }

    @MainActor
    @objc private func openDevTools(_ sender: Any?) {
        menuPage?.toggleDevTools()
    }

    /// The downloads list in the browser in front, or without one, the
    /// Downloads folder.
    @MainActor
    @objc private func showDownloads(_ sender: Any?) {
        if let page = menuPage {
            NotificationCenter.default.post(name: .browserShowDownloads, object: page)
        } else if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            NSWorkspace.shared.open(folder)
        }
    }

    @objc private func toggleLocalLinks(_ sender: Any?) {
        opensLocalLinks.toggle()
    }

    @MainActor
    @objc private func connectAgents(_ sender: Any?) {
        BrowserAgentInstaller.presentConnect()
    }

    @objc private func showProfile(_ sender: Any?) {
        try? FileManager.default.createDirectory(at: BrowserEngine.profileURL, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([BrowserEngine.profileURL])
    }

    @MainActor
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleFromMenu(_:)):
            let shown = self.menuPage != nil
            menuItem.title = shown ? "Hide Browser" : "Browser"
            return self.menuController != nil
        case #selector(toggleLocalLinks(_:)):
            menuItem.state = opensLocalLinks ? .on : .off
            return BrowserEngine.isInstalled
        case #selector(openDevTools(_:)), #selector(reloadPage(_:)), #selector(hardReloadPage(_:)):
            return self.menuPage != nil
        case #selector(focusAddress(_:)):
            return BrowserEngine.isInstalled && self.menuController != nil
        case #selector(connectAgents(_:)):
            return BrowserEngine.isInstalled
        default:
            return true
        }
    }
}

/// A tab's terminal with its side panels: the browser, the Markdown Viewer,
/// then the review.
struct TerminalSidePanels<Content: View>: View {
    weak var controller: BaseTerminalController?
    @ViewBuilder let content: () -> Content

    @ObservedObject private var browsers = BrowserCenter.shared

    var body: some View {
        // Always an HStack, so showing a panel doesn't rebuild the
        // terminals.
        HStack(spacing: 0) {
            ReviewPanelHost(controller: controller) {
                MarkdownPanelHost(controller: controller) {
                    GeometryReader { geometry in
                        HStack(spacing: 0) {
                            content()
                                .frame(minWidth: 0, maxWidth: .infinity)
                            if let controller, let browser = browsers.panel(for: controller) {
                                PanelResizeHandle(width: $browsers.panelWidth, defaultWidth: 560)
                                    .zIndex(1)
                                BrowserView(
                                    tabs: browser,
                                    close: { [weak controller] in
                                        guard let controller else { return }
                                        Task { @MainActor in BrowserCenter.shared.hidePanel(for: controller) }
                                    },
                                    popOut: { [weak browser] in
                                        guard let browser else { return }
                                        Task { @MainActor in BrowserCenter.shared.popOut(browser) }
                                    })
                                .frame(width: PanelResizeHandle.fit(browsers.panelWidth, in: geometry.size.width))
                                .clipped()
                                .id(ObjectIdentifier(browser))
                            }
                        }
                    }
                }
            }
        }
    }
}
