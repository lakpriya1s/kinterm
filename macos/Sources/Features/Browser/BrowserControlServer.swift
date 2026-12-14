import AppKit
import Darwin
import GhosttyKit

/// A Unix socket `kinterm-browser` (the CLI, and the MCP server agents use)
/// talks to: one JSON request per connection, one JSON reply. The socket is
/// readable only by you. It waits without using any CPU, and loads nothing
/// of the browser until a request needs a browser.
///
/// Commands for terminals rather than the browser (`spawn`, `send`,
/// `notify`…) go to `KinTermControl`.
///
/// Requests: `{"cmd": "status" | "open" | "start" | "close" | "reload" |
/// "back" | "forward" | "devtools" | "window" | "tab", "url": "…"}`, and `{"cmd": "agent",
/// "active": true | false}` around an agent's tool calls, which shows its
/// cursor on the page.
///
/// `{"cmd": "device", …}` shows the page as a phone, tablet or screen size
/// (see BrowserDevice): `"device": "iphone-16"` or a size like
/// `"390x844x3,mobile,touch"`, or `"off"`; any of `"width"`, `"height"`,
/// `"scale"`, `"mobile"`, `"touch"`, `"landscape"`, `"userAgent"` on top;
/// `"rotate": true`; `"list": true` for the presets; `"reload": false` to
/// keep the page from reloading for a new user agent. With none of these,
/// it says which device is on. Replies with `"device"` (null for none) and
/// `"text"`, a line for people.
///
/// Each may say which terminal it's from, `"surface": "<KINTERM_SURFACE_ID>"`:
/// then it acts on that terminal's tab's browser and no other, so an agent
/// in one tab never gets another tab's page. Without it (a shell outside
/// KinTerm, an agent that doesn't pass its environment on), the tab you're
/// looking at. `open`/`start` reply with the page's DevTools target id
/// (`"target"`), which the MCP server limits the agent to.
final class BrowserControlServer {
    static let shared = BrowserControlServer()

    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "com.kinterm.browser-control")

    /// Where the socket is. Terminals get it as KINTERM_SOCKET and
    /// KINTERM_BROWSER_SOCKET.
    static var socketPath: String {
        let preferred = BrowserEngine.profileURL.deletingLastPathComponent().appendingPathComponent("browser.sock").path
        // Unix socket paths are limited to 104 bytes.
        if preferred.utf8.count < 100 { return preferred }
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("kinterm-browser.sock")
    }

    func start() {
        guard listener < 0 else { return }
        let path = Self.socketPath
        setenv("KINTERM_BROWSER_SOCKET", path, 1)
        // The same, under a name agent configs never set: tools prefer it,
        // so an agent always reaches the KinTerm it runs in, even when its
        // MCP config names another (a release build's, from setup).
        setenv("KINTERM_SOCKET", path, 1)
        // Adding variables can move the environment's list; libghostty keeps
        // a view of it, which would then point at freed memory.
        ghostty_sync_environ()

        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8.prefix(buffer.count - 1))
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard bound, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        // Terminals fork and exec without closing what they inherit: keep
        // the socket out of every shell and agent KinTerm starts.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        listener = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        self.source = source

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in unlink(path) }
    }

    private func accept() {
        while true {
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { return }
            // Before anything else: `spawn` opens a terminal while this
            // connection is open, and a shell that inherited it would hold
            // it open after we close it, so the caller never sees the end
            // of the reply (agent_spawn timed out though the tab opened).
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            queue.async { self.serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        // Blocking from here: the listener is non-blocking, its clients
        // aren't.
        _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65536, !data.contains(UInt8(ascii: "\n")) {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }

        let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        // Who connected, to check the terminal the request names.
        let peer = ControlPeer.pid(of: client)
        DispatchQueue.main.async {
            let command = request["cmd"] as? String ?? "status"
            let reply = KinTermControl.commands.contains(command)
                ? KinTermControl.handle(request, peer: peer)
                : Self.handle(request, peer: peer)
            self.queue.async {
                var out = (try? JSONSerialization.data(withJSONObject: reply, options: [.withoutEscapingSlashes])) ?? Data()
                out.append(UInt8(ascii: "\n"))
                out.withUnsafeBytes { _ = write(client, $0.baseAddress, $0.count) }
                // Ends the reply for the caller even if a child process got a
                // copy of the connection (one forked between accept and the
                // fcntl above); close() alone wouldn't. SHUT_WR, not
                // SHUT_RDWR: macOS refuses that with ENOTCONN once the caller
                // has closed its side, as `nc` does, and then sends nothing.
                shutdown(client, SHUT_WR)
                close(client)
            }
        }
    }

    // MARK: Requests

    @MainActor
    private static func handle(_ request: [String: Any], peer: pid_t?) -> [String: Any] {
        let center = BrowserCenter.shared
        let url = (request["url"] as? String).flatMap(BrowserPage.normalize)
        var reply: [String: Any] = [
            "installed": BrowserEngine.isInstalled,
            "port": Int(BrowserEngine.debugPort),
        ]

        // The caller's tab: the terminal it runs in, else the one in front.
        let surfaceID = request["surface"] as? String
        let fromSurface = surfaceID.flatMap { center.controller(forSurface: $0) }
        if surfaceID != nil, fromSurface == nil, request["cmd"] as? String != "status" {
            reply["ok"] = false
            reply["error"] = "The terminal this came from is closed."
            return reply
        }
        // A process that names another terminal than its own gets nothing.
        // (When it can't be told, as before: the browser only shows pages.)
        if let surfaceID, let (_, surface) = KinTermControl.surface(id: surfaceID),
           ControlPeer.isFrom(peer, surface: surface) == false {
            reply["ok"] = false
            reply["error"] = "This didn't come from the terminal it names."
            return reply
        }
        let tab = fromSurface ?? center.frontController

        /// The caller's page: the tab of the browser that agents use (it
        /// stays theirs while you look at other tabs).
        func page(opening: Bool) -> BrowserPage? {
            guard let controller = tab else { return nil }
            // Without a terminal to go by, a browser in its own window will do.
            let browser = center.browser(for: controller) ?? (fromSurface == nil ? center.windowedBrowser : nil)
            if let browser {
                let page = browser.claimForAgents()
                if let url { page.load(url) }
                return page
            }
            // Agents open the browser without taking the keyboard from you.
            return opening ? center.show(for: controller, url: url, focus: false).claimForAgents() : nil
        }

        func fail(_ message: String) -> [String: Any] {
            reply["ok"] = false
            reply["error"] = message
            return reply
        }

        /// The caller's browser, opened (and Chromium started) if need be.
        func openingPage() -> Result<BrowserPage, ControlError> {
            guard BrowserEngine.isInstalled else {
                return .failure(ControlError(BrowserEngine.Failure.notInstalled.localizedDescription))
            }
            if case .failure(let failure) = BrowserEngine.start() {
                return .failure(ControlError(failure.localizedDescription))
            }
            BrowserEngine.recover()
            guard let page = page(opening: true) else { return .failure(ControlError("Open a KinTerm window first.")) }
            return .success(page)
        }

        let command = request["cmd"] as? String ?? "status"
        switch command {
        case "status":
            reply["running"] = BrowserEngine.isRunning
            if let responding = BrowserEngine.isResponding { reply["responding"] = responding }
            // Each browser's tabs in order: which is in front, which agents use.
            reply["pages"] = center.allPages.map { page -> [String: Any] in
                [
                    "url": page.url, "title": page.title, "device": page.device?.json ?? NSNull(),
                    "front": page.tabs?.selected === page, "agents": page.tabs?.agentTab === page,
                ]
            }

        case "device":
            return device(request, reply: reply, page: page, opening: openingPage)

        case "open", "start":
            let page: BrowserPage
            switch openingPage() {
            case .success(let opened): page = opened
            case .failure(let error): return fail(error.message)
            }
            reply["url"] = page.url
            // Null while the page is still opening; ask again.
            reply["target"] = page.targetID ?? NSNull()

        case "close":
            guard let controller = tab else { return fail("No KinTerm window is open.") }
            BrowserEngine.recover()
            if let window = controller.gridWindow ?? controller.window,
               let browser = center.gridBrowser(of: controller, in: window) {
                center.closeGridTile(browser, byUser: false)
            } else {
                center.hidePanel(for: controller, byUser: false)
            }

        case "agent":
            let active = request["active"] as? Bool ?? false
            // Only the agent's own page shows it working.
            if let target = request["target"] as? String,
               let page = center.allPages.first(where: { $0.targetID == target }) {
                page.agentActivity(active)
            } else if let controller = tab, let page = center.page(for: controller) {
                page.agentActivity(active)
            }

        case "tab":
            return Self.tab(request, reply: reply, url: url, controller: tab, fromSurface: fromSurface != nil,
                            opening: openingPage)

        case "window":
            guard let page = page(opening: false), let browser = page.tabs else {
                return fail("No browser is open. Run: kinterm-browser open")
            }
            if center.isWindowed(browser) { center.putBack(browser) } else { center.popOut(browser) }
            reply["url"] = page.url

        case "reload", "back", "forward", "devtools":
            guard let page = page(opening: false) else { return fail("No browser is open. Run: kinterm-browser open") }
            switch command {
            case "reload": page.run(.reload)
            case "back": page.run(.back)
            case "forward": page.run(.forward)
            default: page.showDevTools(docked: true)
            }
            reply["url"] = page.url

        default:
            return fail("Unknown command \(command).")
        }

        reply["ok"] = true
        return reply
    }

    /// `{"cmd": "tab"}`: a new tab in front, at `url` or blank, which
    /// agents then use; or `"action"`: `next`, `prev`, `close` (the tab in
    /// front), `select` (`"index"`, from 1) or `list`. Replies with the
    /// browser's `tabs`.
    @MainActor
    private static func tab(
        _ request: [String: Any], reply: [String: Any], url: String?, controller: BaseTerminalController?,
        fromSurface: Bool, opening: () -> Result<BrowserPage, ControlError>
    ) -> [String: Any] {
        var reply = reply
        func fail(_ message: String) -> [String: Any] {
            reply["ok"] = false
            reply["error"] = message
            return reply
        }
        let center = BrowserCenter.shared
        let action = request["action"] as? String ?? "new"
        var browser = controller.flatMap { center.browser(for: $0) } ?? (fromSurface ? nil : center.windowedBrowser)

        switch action {
        case "new":
            if let open = browser {
                open.handOver(open.open(url ?? "about:blank", focus: false))
            } else {
                // No browser yet: its first tab (at the address).
                switch opening() {
                case .success(let page):
                    browser = page.tabs
                case .failure(let error):
                    return fail(error.message)
                }
            }
        case "next", "prev", "close", "select", "list":
            guard let open = browser else { return fail("No browser is open. Run: kinterm-browser open") }
            switch action {
            case "next": open.selectNext(1, focus: false)
            case "prev": open.selectNext(-1, focus: false)
            case "close": center.closeTab(open.selected)
            case "select":
                let index = (request["index"] as? NSNumber)?.intValue ?? 0
                guard open.pages.indices.contains(index - 1) else {
                    return fail("There's no tab \(index): the browser has \(open.pages.count).")
                }
                open.select(open.pages[index - 1], focus: false)
            default: break
            }
        default:
            return fail("Unknown tab action \(action).")
        }

        if let browser, !browser.pages.isEmpty {
            reply["url"] = browser.selected.url
            reply["tabs"] = browser.pages.map { page -> [String: Any] in
                ["url": page.url, "title": page.title, "front": page === browser.selected,
                 "agents": page === browser.agentTab]
            }
        } else {
            reply["tabs"] = [[String: Any]]()
        }
        reply["ok"] = true
        return reply
    }

    struct ControlError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// `{"cmd": "device", …}`: see the type's comment.
    @MainActor
    private static func device(
        _ request: [String: Any], reply: [String: Any],
        page: (Bool) -> BrowserPage?, opening: () -> Result<BrowserPage, ControlError>
    ) -> [String: Any] {
        var reply = reply
        func fail(_ message: String) -> [String: Any] {
            reply["ok"] = false
            reply["error"] = message
            return reply
        }
        func describe(_ device: BrowserDevice?) {
            reply["device"] = device?.json ?? NSNull()
            reply["text"] = device.map { "Device: \($0.summary)" } ?? "No device: the page fills the browser."
        }

        if request["list"] as? Bool == true {
            reply["presets"] = BrowserDevice.presets.map(\.json)
            var text = BrowserDevice.presetTable
            if let current = page(false) {
                text += "\n\n" + (current.device.map { "Now: \($0.summary)" } ?? "Now: no device (the page fills the browser).")
            }
            reply["text"] = text
            reply["ok"] = true
            return reply
        }

        let spec = (request["device"] as? String) ?? (request["spec"] as? String)
        let fields = ["width", "height", "scale", "mobile", "touch", "landscape", "userAgent"]
        let rotate = request["rotate"] as? Bool == true
        let changing = spec != nil || rotate || fields.contains { request[$0] != nil }

        guard changing else {
            guard let current = page(false) else { return fail("No browser is open. Run: kinterm-browser open") }
            describe(current.device)
            reply["url"] = current.url
            reply["ok"] = true
            return reply
        }

        let target: BrowserPage
        switch opening() {
        case .success(let opened): target = opened
        case .failure(let error): return fail(error.message)
        }
        if !BrowserEngine.canRunDevToolsMethods {
            return fail("This KinTerm's browser module is too old for devices. Run macos/Browser/build.sh and rebuild.")
        }

        // Sizes without a pixel ratio get the screen's, as the page has now.
        let screenScale = Double(target.container.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        var device: BrowserDevice?
        if let spec {
            do {
                device = try BrowserDevice.parse(spec, defaultScale: screenScale)
            } catch {
                return fail(error.localizedDescription)
            }
        } else {
            device = target.device
        }

        // Fields on top: a size of your own, starting from the device named
        // or the one on now.
        if fields.contains(where: { request[$0] != nil }) {
            var custom = device ?? BrowserDevice(
                id: nil, name: "Custom", width: target.container.bounds.width > 0 ? Int(target.container.bounds.width) : 1280,
                height: target.container.bounds.height > 0 ? Int(target.container.bounds.height) : 800,
                scale: screenScale, mobile: false, touch: false)
            func number(_ key: String) -> Double? {
                (request[key] as? NSNumber)?.doubleValue ?? (request[key] as? String).flatMap(Double.init)
            }
            let width = number("width").map { Int($0.rounded()) }
            let height = number("height").map { Int($0.rounded()) }
            if let value = width, !(1...10000).contains(value) { return fail("width must be 1 to 10000.") }
            if let value = height, !(1...10000).contains(value) { return fail("height must be 1 to 10000.") }
            if let scale = number("scale"), !(scale > 0 && scale <= 10) { return fail("scale must be over 0, at most 10.") }
            if width != nil || height != nil {
                // Sizes are as the page sees them.
                let viewWidth = width ?? custom.viewWidth
                let viewHeight = height ?? custom.viewHeight
                custom.width = custom.landscape ? viewHeight : viewWidth
                custom.height = custom.landscape ? viewWidth : viewHeight
                if custom.id != nil {
                    custom.id = nil
                    custom.name = "Custom"
                }
            }
            if let scale = number("scale") { custom.scale = scale }
            if let mobile = request["mobile"] as? Bool { custom.mobile = mobile }
            if let touch = request["touch"] as? Bool { custom.touch = touch }
            if let landscape = request["landscape"] as? Bool, landscape != custom.landscape { custom = custom.rotated }
            if let agent = request["userAgent"] as? String { custom.customUserAgent = agent.isEmpty ? nil : agent }
            device = custom
        }

        if rotate {
            guard let current = device else { return fail("No device to rotate. Pick one first.") }
            device = current.rotated
        }

        reply["reloaded"] = target.setDevice(device, reload: request["reload"] as? Bool ?? true)
        describe(device)
        reply["url"] = target.url
        reply["ok"] = true
        return reply
    }
}
