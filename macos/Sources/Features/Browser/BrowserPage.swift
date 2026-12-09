import AppKit
import Combine

/// One browser tab: a Chromium view and what it's showing. Chromium only
/// starts when the first page is put on screen.
@MainActor
final class BrowserPage: ObservableObject, Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

    /// The browser this is a tab of.
    weak var tabs: BrowserTabs?

    /// The tab whose link opened this one, while that tab stays in front:
    /// more tabs it opens go after this one, as in Chrome.
    weak var opener: BrowserPage?

    @Published private(set) var url: String
    @Published private(set) var title = ""
    @Published private(set) var isLoading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    /// Console errors since the last navigation, newest last.
    @Published private(set) var consoleErrors: [String] = []

    /// Why the page or the browser didn't load, if it didn't.
    @Published private(set) var problem: String?

    /// The view Chromium draws into. The same one for the life of the page,
    /// so moving between panel and tile keeps the page as it is.
    let container = BrowserContainerView()

    enum DevToolsPlacement { case docked, window }

    /// Where the page's DevTools are, if open: docked (under the page in
    /// the panel, a tile of its own in a grid) or in a window.
    @Published private(set) var devTools: DevToolsPlacement? {
        didSet { if devTools != oldValue { BrowserCenter.shared.devToolsChanged(self) } }
    }

    /// The view docked DevTools draw into.
    let devToolsContainer = BrowserContainerView()

    /// The docked DevTools: Chromium's DevTools front end, served by its
    /// own debug server on 127.0.0.1, as an ordinary page in
    /// devToolsContainer. (Chromium can't put its DevTools browser in a
    /// view.)
    private var devToolsHandle: UnsafeMutableRawPointer?
    private var devToolsURL: String?

    /// Whether an agent is driving the page right now (MCP tool calls).
    /// The page shows its cursor and clicks while it is.
    @Published private(set) var agentActive = false
    private var agentIdle: DispatchWorkItem?

    /// The page's Chrome DevTools Protocol target id: what an agent's
    /// connection is limited to (see kinterm-browser-mcp.mjs). Changes when
    /// the page reopens after a move.
    private(set) var targetID: String?

    /// Whether the toolbar's address field has the keyboard.
    var addressFocused = false

    /// Whether you're picking elements to send to the agent.
    @Published private(set) var picking = false
    private var pickNonce: String?

    /// Whether you're dragging out an area to screenshot for the agent.
    @Published private(set) var capturingArea = false
    private var areaNonce: String?

    /// The phone, tablet or screen size the page is shown as, or nil to
    /// fill the browser. See BrowserDevice.
    @Published private(set) var device: BrowserDevice?

    /// How much the device is scaled down to fit the browser (1: not at
    /// all). See BrowserContainerView.device.
    @Published private(set) var deviceFit: CGFloat = 1

    /// Whether the device is on the current Chromium browser. It isn't until
    /// DevTools answers, just after the browser is made.
    private var deviceApplied = false

    /// Where a new browser goes once the device is on it. With a device of
    /// its own user agent a new browser starts blank, so the page's first
    /// request doesn't go out with Chromium's.
    private var urlAfterDevice: String?

    private var handle: UnsafeMutableRawPointer?
    private var closed = false

    init(url: String) {
        self.url = url
        container.page = self
        devToolsContainer.page = self
    }

    var displayTitle: String {
        if !title.isEmpty, title != url { return title }
        return URL(string: url)?.host ?? "Browser"
    }

    /// Start Chromium if needed and make the browser, once the view is in a
    /// window.
    fileprivate func containerMovedToWindow(_ view: BrowserContainerView) {
        if view === devToolsContainer {
            openDockedDevTools()
            return
        }
        guard handle == nil, !closed, container.window != nil else { return }
        switch BrowserEngine.start() {
        case .failure(let failure):
            problem = failure.localizedDescription
        case .success:
            let context = Unmanaged.passUnretained(self).toOpaque()
            let blank = device?.userAgent != nil && BrowserEngine.canRunDevToolsMethods
            urlAfterDevice = blank ? url : nil
            handle = BrowserEngine.create(
                in: container, url: blank ? "about:blank" : url, events: browserPageEvent, context: context)
            if handle == nil { problem = "The browser couldn't open a page." }
        }
    }

    // MARK: Actions

    func load(_ input: String) {
        guard let target = Self.normalize(input) else { return }
        url = target
        problem = nil
        consoleErrors = []
        BrowserCenter.shared.remember(url: target)
        if let handle {
            if urlAfterDevice != nil {
                // Still waiting for the device: go there once it's on.
                urlAfterDevice = target
            } else {
                BrowserEngine.navigate(handle, to: target)
            }
        } else {
            containerMovedToWindow(container)
        }
    }

    func run(_ command: BrowserEngine.Command) {
        if command == .reload || command == .hardReload { problem = nil; consoleErrors = [] }
        guard let handle else {
            if command == .reload { containerMovedToWindow(container) }
            return
        }
        BrowserEngine.run(command, on: handle)
    }

    /// Open DevTools, docked or in their own window, or move them there.
    func showDevTools(docked: Bool = true) {
        guard let handle else { return }
        closeDevTools()
        if docked {
            devTools = .docked
            findDevToolsTarget()
        } else {
            devTools = .window
            BrowserEngine.showDevToolsWindow(handle)
        }
    }

    func closeDevTools() {
        devTools = nil
        devToolsURL = nil
        if let devToolsHandle { BrowserEngine.close(devToolsHandle) }
        devToolsHandle = nil
        if let handle { BrowserEngine.closeDevTools(handle) }
    }

    /// Find this page in the debug server's list, for the DevTools front
    /// end's address.
    private func findDevToolsTarget() {
        let port = BrowserEngine.debugPort
        let pageURL = url
        guard let list = URL(string: "http://127.0.0.1:\(port)/json/list") else { return }
        URLSession.shared.dataTask(with: list) { [weak self] data, _, _ in
            let targets = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
            let pages = targets.filter {
                $0["type"] as? String == "page"
                    && !(($0["url"] as? String ?? "").hasPrefix("devtools:"))
                    && !(($0["url"] as? String ?? "").hasPrefix("http://127.0.0.1:\(port)/devtools/"))
            }
            let trimmed = { (url: String) in url.hasSuffix("/") ? String(url.dropLast()) : url }
            let match = pages.first { trimmed($0["url"] as? String ?? "") == trimmed(pageURL) }
                ?? (pages.count == 1 ? pages.first : nil)
            guard let id = match?["id"] as? String else { return }
            let frontEnd = "http://127.0.0.1:\(port)/devtools/devtools_app.html?ws=127.0.0.1:\(port)/devtools/page/\(id)"
            Task { @MainActor in
                guard let self, self.devTools == .docked else { return }
                self.devToolsURL = frontEnd
                self.openDockedDevTools()
            }
        }.resume()
    }

    private func openDockedDevTools() {
        guard devTools == .docked, devToolsHandle == nil, let devToolsURL, devToolsContainer.window != nil else { return }
        devToolsHandle = BrowserEngine.create(
            in: devToolsContainer, url: devToolsURL, events: ignoreBrowserEvent, context: nil)
    }

    // MARK: Agents

    /// An agent started or finished a tool call. Shows its cursor on the
    /// page while it works, and for a moment after.
    func agentActivity(_ active: Bool) {
        agentIdle?.cancel()
        if active {
            setAgentActive(true)
        } else {
            let idle = DispatchWorkItem { [weak self] in self?.setAgentActive(false) }
            agentIdle = idle
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: idle)
        }
    }

    private func setAgentActive(_ active: Bool) {
        agentActive = active
        installAgentCursor()
    }

    /// The cursor script, put in each page as it loads. It draws only while
    /// an agent is active, so your own clicks don't get a second cursor.
    private func installAgentCursor() {
        guard let handle else { return }
        BrowserEngine.execute(handle, AgentCursor.script + "window.__kintermAgent(\(agentActive));")
    }

    /// Before the page moves to another window (panel ↔ own window): close
    /// its browser, so a new one opens at the same address where it lands.
    /// Chromium doesn't draw a view that moved to another window, so the
    /// page reloads on the move. Docked DevTools come back with it.
    func prepareToMove() {
        let docked = devTools == .docked
        closeDevTools()
        if let handle { BrowserEngine.close(handle) }
        handle = nil
        targetID = nil
        deviceApplied = false
        stopPicking()
        if docked { devTools = .docked }
    }

    // MARK: Picking elements

    /// Start picking elements on the page for the tab's agent, or stop.
    func togglePicker() {
        guard let handle else { return }
        if picking {
            BrowserEngine.execute(handle, ElementPicker.cancelScript)
            stopPicking()
            return
        }
        stopPicking()
        let nonce = UUID().uuidString
        pickNonce = nonce
        picking = true
        BrowserEngine.execute(handle, ElementPicker.startScript(nonce: nonce))
        focus()
    }

    /// Start dragging out an area of the page to screenshot for the tab's
    /// agent, or stop.
    func toggleAreaCapture() {
        guard let handle else { return }
        if capturingArea {
            BrowserEngine.execute(handle, AreaCapture.cancelScript)
            stopPicking()
            return
        }
        stopPicking()
        let nonce = UUID().uuidString
        areaNonce = nonce
        capturingArea = true
        BrowserEngine.execute(handle, AreaCapture.startScript(nonce: nonce))
        focus()
    }

    /// Stop picking elements and capturing an area. (The page's scripts
    /// for both cancel each other.)
    private func stopPicking() {
        picking = false
        pickNonce = nil
        capturingArea = false
        areaNonce = nil
    }

    private func areaSelected(_ value: String, nonce: String) {
        let json = Data(value.dropFirst(nonce.count + 1).utf8)
        stopPicking()
        guard let message = try? JSONDecoder().decode(AreaCapture.Message.self, from: json),
              message.type == "area", let rect = message.rect, let targetID else { return }
        Task { @MainActor [weak self] in
            do {
                let png = try await AreaCapture.screenshot(targetID: targetID, rect: rect)
                let path = try AreaCapture.save(png)
                guard let self else { return }
                // Just the path, so the agent sees a pasted image file and
                // attaches it; the trailing space is for what you type next.
                BrowserCenter.shared.sendToAgent(path + " ", from: self)
            } catch {
                NSSound.beep()
                Ghostty.logger.warning("browser area screenshot failed: \(error.localizedDescription)")
            }
        }
    }

    private func picked(_ value: String) {
        if let nonce = areaNonce, value.hasPrefix(nonce + ":") {
            areaSelected(value, nonce: nonce)
            return
        }
        guard let nonce = pickNonce, value.hasPrefix(nonce + ":") else { return }
        let json = Data(value.dropFirst(nonce.count + 1).utf8)
        stopPicking()
        guard let message = try? JSONDecoder().decode(ElementPicker.Message.self, from: json),
              message.type == "pick", let elements = message.elements, !elements.isEmpty else { return }
        BrowserCenter.shared.sendToAgent(
            ElementPicker.prompt(for: elements, url: message.url ?? url), from: self)
    }

    /// ⌘C, ⌘V and the like, in the page.
    func edit(_ command: BrowserEngine.Edit) {
        guard let handle else { return }
        BrowserEngine.edit(handle, command)
    }

    // MARK: Devices

    /// Show the page as a phone, tablet or screen size, or (nil) fill the
    /// browser again. A different user agent reaches the server only with
    /// the next request, so the page reloads for one unless `reload` is
    /// false.
    /// Returns whether it reloaded.
    @discardableResult
    func setDevice(_ newDevice: BrowserDevice?, reload: Bool = true) -> Bool {
        let oldAgent = device?.userAgent
        device = newDevice
        container.device = newDevice.map { CGSize(width: $0.viewWidth, height: $0.viewHeight) }
        deviceFit = container.deviceFit
        applyDevice()
        guard reload, handle != nil, newDevice?.userAgent != oldAgent else { return false }
        reloadAfterDevice()
        return true
    }

    /// Reload for a new user agent. Through the same DevTools session as
    /// the device, so it reaches the page after the device does: a reload of
    /// Chromium's own can overtake it, and the page then starts with the old
    /// navigator.userAgent. A new browser waiting for its device loads its
    /// page instead.
    private func reloadAfterDevice() {
        guard let handle else { return }
        problem = nil
        consoleErrors = []
        if let pending = urlAfterDevice {
            urlAfterDevice = nil
            if !BrowserEngine.devTools(handle, "Page.navigate", ["url": pending]) { BrowserEngine.navigate(handle, to: pending) }
            return
        }
        if !BrowserEngine.devTools(handle, "Page.reload") { run(.reload) }
    }

    /// Turn the device between portrait and landscape.
    func rotateDevice() {
        guard let device else { return }
        setDevice(device.rotated, reload: false)
    }

    private func applyDevice() {
        guard let handle else {
            deviceApplied = false
            return
        }
        deviceApplied = BrowserDevice.apply(device, fit: Double(container.deviceFit), to: handle)
    }

    /// The browser was resized: the device scaled to fit it anew.
    fileprivate func containerFitChanged(_ fit: CGFloat) {
        deviceFit = fit
        guard let device, let handle, deviceApplied else { return }
        BrowserDevice.applyMetrics(device, fit: Double(fit), to: handle)
    }

    func toggleDevTools() {
        if devTools != nil { closeDevTools() } else { showDevTools() }
    }

    func focus() {
        guard let handle else { return }
        container.window?.makeFirstResponder(container)
        BrowserEngine.setFocus(handle, true)
    }

    /// Close the browser, which ends its page's process.
    func close() {
        closeDevTools()
        closed = true
        if let handle { BrowserEngine.close(handle) }
        handle = nil
        targetID = nil
        stopPicking()
        devTools = nil
        container.page = nil
        devToolsContainer.page = nil
    }

    // MARK: Events

    fileprivate func handle(kind: Int32, value: String?, a: Int32, b: Int32) {
        switch kind {
        case 0:
            // A new Chromium browser (also after a move): the device again.
            // DevTools may not take it yet; then it's tried as the page loads.
            container.refit()
            if device != nil { applyDevice() }
            // Made in a tab not in front: Chromium learns its view is
            // hidden only when that changes, and would run it as shown.
            if container.isHidden {
                container.isHidden = false
                container.isHidden = true
            }
        case 1:
            // The blank page a new browser starts on while its device goes on.
            if urlAfterDevice != nil, value == "about:blank" { break }
            if let value, value != url {
                url = value
                BrowserCenter.shared.remember(url: value)
            }
        case 2:
            title = value ?? ""
        case 3:
            isLoading = a != 0
            canGoBack = b & 1 != 0
            canGoForward = b & 2 != 0
            if !isLoading, let pending = urlAfterDevice, let handle {
                // A new browser's blank page is up. The device again: put on
                // as the browser was made, it can miss the page's renderer
                // (navigator.userAgent stays Chromium's). Then the page; or,
                // if DevTools won't take the device, the page without it.
                applyDevice()
                if deviceApplied {
                    reloadAfterDevice()
                } else {
                    urlAfterDevice = nil
                    BrowserEngine.navigate(handle, to: pending)
                }
            } else if device != nil, !deviceApplied, urlAfterDevice == nil {
                applyDevice()
                // The first request went out with Chromium's user agent.
                if deviceApplied, device?.userAgent != nil { reloadAfterDevice() }
            }
            if isLoading {
                problem = nil
                // A new document: the picker went with the old one.
                if picking || capturingArea { stopPicking() }
            } else {
                if agentActive { installAgentCursor() }
                // DevTools docked before a move: back, on the new page.
                if devTools == .docked, devToolsHandle == nil, devToolsURL == nil { findDevToolsTarget() }
            }
        case 4:
            // The page closed itself (window.close()). One of several tabs
            // goes; a browser's only tab stays, for Reload.
            handle = nil
            targetID = nil
            deviceApplied = false
            stopPicking()
            devTools = nil
            if let tabs, tabs.pages.count > 1 { tabs.close(self) }
        case 7:
            // The DevTools window was closed.
            if a == 0, devTools == .window { devTools = nil }
        case 5:
            if let value {
                consoleErrors.append(value)
                if consoleErrors.count > 50 { consoleErrors.removeFirst() }
            }
        case 6:
            problem = value.map { Self.describe(loadError: $0) }
        case 8:
            targetID = value
        case 9:
            if let value { picked(value) }
        case 10:
            if let value, let download = BrowserDownload(json: value) {
                BrowserCenter.shared.downloadChanged(download, from: self)
            }
        case 11:
            // A link for a new tab: target=_blank, window.open, ⌘-click.
            if let value, !closed, let tabs {
                tabs.open(value, from: self, select: a != 0)
            }
        default:
            break
        }
    }

    // MARK: Downloads

    /// Stop a download this page started. The list is the session's, in
    /// BrowserCenter.
    func cancelDownload(id: UInt32) {
        guard let handle else { return }
        BrowserEngine.cancelDownload(handle, id: id)
    }

    // MARK: Addresses

    /// What was typed, as a URL: `3000` and `localhost:3000` are local dev
    /// servers, a bare domain gets https, and anything else is a search.
    nonisolated static func normalize(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil
            || text.hasPrefix("about:") || text.hasPrefix("data:") {
            return text
        }
        if let port = Int(text), (1...65535).contains(port) { return "http://localhost:\(port)" }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            return URL(fileURLWithPath: (text as NSString).expandingTildeInPath).absoluteString
        }
        let host = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        if !text.contains(" "), isLocal(host: host.split(separator: ":").first.map(String.init) ?? host)
            || host.range(of: "^[^:]+:[0-9]+$", options: .regularExpression) != nil {
            return "http://\(text)"
        }
        if !text.contains(" "), host.contains(".") { return "https://\(text)" }
        var query = URLComponents(string: "https://duckduckgo.com/")!
        query.queryItems = [URLQueryItem(name: "q", value: text)]
        return query.url?.absoluteString
    }

    /// localhost and loopback addresses, where dev servers run.
    nonisolated static func isLocal(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "localhost" || host.hasSuffix(".localhost") || host == "0.0.0.0"
            || host == "::1" || host.hasPrefix("127.")
    }

    private static func describe(loadError: String) -> String {
        switch loadError {
        case "net::ERR_CONNECTION_REFUSED":
            return "Nothing is running there. Is the dev server started?"
        case "net::ERR_NAME_NOT_RESOLVED":
            return "That address couldn't be found."
        case "net::ERR_INTERNET_DISCONNECTED":
            return "You're offline."
        default:
            return "The page didn't load (\(loadError))."
        }
    }
}

/// Events from the browser module, on the main thread.
private func browserPageEvent(
    context: UnsafeMutableRawPointer?, kind: Int32, value: UnsafePointer<CChar>?, a: Int32, b: Int32
) {
    guard let context else { return }
    let page = Unmanaged<BrowserPage>.fromOpaque(context).takeUnretainedValue()
    let text = value.map { String(cString: $0) }
    // Already on the main thread; this just gets back onto the main actor.
    // The task keeps the page alive until it runs.
    Task { @MainActor in page.handle(kind: kind, value: text, a: a, b: b) }
}

/// Events from the docked DevTools front end: none needed.
private func ignoreBrowserEvent(
    context: UnsafeMutableRawPointer?, kind: Int32, value: UnsafePointer<CChar>?, a: Int32, b: Int32
) {}

/// The view a page's Chromium view lives in.
final class BrowserContainerView: NSView {
    fileprivate(set) weak var page: BrowserPage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.11, alpha: 1).cgColor
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        fitChromium()
        page?.containerMovedToWindow(self)
    }

    // Chromium's view always fills this one, also after moving between
    // the panel, a tile and a window, and never draws outside it.
    override func layout() {
        super.layout()
        fitChromium()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        fitChromium()
    }

    /// Lay Chromium's view out again, as for a new browser.
    func refit() {
        fitChromium()
    }

    // MARK: Devices

    /// The viewport of the device the page is shown as, in CSS pixels; nil
    /// to fill this view. Chromium's view is then the device's size, centred
    /// at the top, and scaled down when that doesn't fit: Chromium draws the
    /// page smaller (setDeviceMetricsOverride's scale) while the page, its
    /// layout and screenshots keep the device's full size.
    var device: CGSize? {
        didSet {
            guard device != oldValue else { return }
            fitChromium()
        }
    }

    /// How much the device is scaled down to fit (1: not at all).
    private(set) var deviceFit: CGFloat = 1

    /// Room around a device, so it reads as one.
    private static let deviceMargin: CGFloat = 12

    /// The outline around a device's view, under Chromium's.
    private lazy var bezel: CALayer = {
        let bezel = CALayer()
        bezel.borderWidth = 1
        bezel.borderColor = NSColor(calibratedWhite: 1, alpha: 0.16).cgColor
        bezel.cornerRadius = 4
        bezel.shadowColor = NSColor.black.cgColor
        bezel.shadowOpacity = 0.45
        bezel.shadowRadius = 10
        bezel.shadowOffset = CGSize(width: 0, height: -2)
        bezel.isHidden = true
        layer?.insertSublayer(bezel, at: 0)
        return bezel
    }()

    /// Where Chromium's view goes, and how much it's scaled down.
    private func chromiumLayout() -> (frame: NSRect, fit: CGFloat) {
        guard let device, device.width > 0, device.height > 0 else { return (bounds, 1) }
        let margin = Self.deviceMargin
        let room = NSSize(width: max(1, bounds.width - margin * 2), height: max(1, bounds.height - margin * 2))
        let fit = max(0.05, min(1, room.width / device.width, room.height / device.height))
        let width = (device.width * fit).rounded(.down)
        let height = (device.height * fit).rounded(.down)
        let x = ((bounds.width - width) / 2).rounded(.down)
        let y = isFlipped ? margin : bounds.height - margin - height
        return (NSRect(x: x, y: y, width: width, height: height), fit)
    }

    private func fitChromium() {
        let (frame, fit) = chromiumLayout()
        for view in subviews where view.frame != frame { view.frame = frame }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bezel.isHidden = device == nil
        bezel.frame = frame.insetBy(dx: -1, dy: -1)
        CATransaction.commit()

        if abs(fit - deviceFit) > 0.0005 {
            deviceFit = fit
            if let page, page.container === self { page.containerFitChanged(fit) }
        }
    }
}
