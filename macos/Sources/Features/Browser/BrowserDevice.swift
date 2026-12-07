import Foundation

/// A phone, tablet or screen size the browser shows its page as: the page
/// gets that viewport, pixel ratio, user agent and touch, and KinTerm draws
/// it at that size (scaled down to fit when the browser is smaller). Nil
/// where one is expected means none: the page fills the browser.
///
/// The toolbar, `kinterm-browser device` and the agents' `set_device` tool
/// all set the same one, per browser, so you always see what an agent is
/// looking at.
struct BrowserDevice: Equatable {
    /// A preset's id (`iphone-16`); nil for a size of your own.
    var id: String?
    var name: String
    /// Portrait, in CSS pixels.
    var width: Int
    var height: Int
    /// devicePixelRatio.
    var scale: Double
    var mobile: Bool
    var touch: Bool
    var landscape = false
    /// Whose phone or tablet it is, for its user agent. Nil keeps
    /// Chromium's own.
    var platform: Platform?
    /// A user agent of your own, over the platform's.
    var customUserAgent: String?

    enum Platform: String {
        case iPhone, iPad, android
    }

    enum Group: String, CaseIterable {
        case phones = "Phones", tablets = "Tablets", desktop = "Desktop"
    }

    // MARK: Sizes

    /// The viewport as the page sees it now (landscape swaps the sides).
    var viewWidth: Int { landscape ? height : width }
    var viewHeight: Int { landscape ? width : height }

    /// Wider than tall, as the page sees it: a phone turned, or a laptop.
    var isWide: Bool { viewWidth > viewHeight }

    var group: Group {
        if !mobile { return .desktop }
        return min(width, height) >= 600 ? .tablets : .phones
    }

    var rotated: BrowserDevice {
        var device = self
        device.landscape.toggle()
        return device
    }

    // MARK: User agent

    /// The Chromium major version the module is built on, for Android's
    /// user agent. Keep in step with CEF_VERSION in macos/Browser/build.sh.
    private static let chromeMajor = "156"

    var userAgent: String? {
        if let customUserAgent, !customUserAgent.isEmpty { return customUserAgent }
        switch platform {
        case .iPhone:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"
        case .iPad:
            // iPadOS Safari says it's a Mac; touch is what gives it away.
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/18.5 Safari/605.1.15"
        case .android:
            return "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) "
                + "Chrome/\(Self.chromeMajor).0.0.0 Mobile Safari/537.36"
        case nil:
            return nil
        }
    }

    /// navigator.platform.
    private var navigatorPlatform: String? {
        if customUserAgent?.isEmpty == false { return nil }
        switch platform {
        case .iPhone: return "iPhone"
        case .iPad: return "MacIntel"
        case .android: return "Linux armv81"
        case nil: return nil
        }
    }

    /// User-Agent Client Hints. Only Chrome on Android sends them; with a
    /// user agent and none of these, Chromium sends none, as Safari does.
    private var userAgentMetadata: [String: Any]? {
        guard platform == .android, customUserAgent?.isEmpty != false else { return nil }
        let brands: [[String: String]] = [
            ["brand": "Chromium", "version": Self.chromeMajor],
            ["brand": "Google Chrome", "version": Self.chromeMajor],
            ["brand": "Not)A;Brand", "version": "99"],
        ]
        return [
            "brands": brands,
            "fullVersionList": brands.map { ["brand": $0["brand"]!, "version": $0["version"]! + ".0.0.0"] },
            "platform": "Android",
            "platformVersion": "15.0.0",
            "architecture": "",
            "model": name,
            "mobile": true,
        ]
    }

    // MARK: Describing it

    /// `iPhone 16 · 393×852 @3x · mobile, touch · portrait`
    var summary: String {
        var parts = ["\(name) · \(viewWidth)×\(viewHeight) @\(Self.format(scale))x"]
        let traits = [mobile ? "mobile" : nil, touch ? "touch" : nil].compactMap { $0 }
        if !traits.isEmpty { parts.append(traits.joined(separator: ", ")) }
        parts.append(isWide ? "landscape" : "portrait")
        return parts.joined(separator: " · ")
    }

    /// For replies to the CLI and agents.
    var json: [String: Any] {
        var json: [String: Any] = [
            "name": name,
            "width": viewWidth,
            "height": viewHeight,
            "scale": scale,
            "mobile": mobile,
            "touch": touch,
            "landscape": isWide,
            "summary": summary,
        ]
        if let id { json["id"] = id }
        if let userAgent { json["userAgent"] = userAgent }
        return json
    }

    static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%g", value)
    }

    // MARK: Presets

    static let presets: [BrowserDevice] = [
        .init(id: "iphone-se", name: "iPhone SE", width: 375, height: 667, scale: 2,
              mobile: true, touch: true, platform: .iPhone),
        .init(id: "iphone-16", name: "iPhone 16", width: 393, height: 852, scale: 3,
              mobile: true, touch: true, platform: .iPhone),
        .init(id: "iphone-16-pro-max", name: "iPhone 16 Pro Max", width: 440, height: 956, scale: 3,
              mobile: true, touch: true, platform: .iPhone),
        .init(id: "pixel-8", name: "Pixel 8", width: 412, height: 915, scale: 2.625,
              mobile: true, touch: true, platform: .android),
        .init(id: "galaxy-s24", name: "Galaxy S24", width: 360, height: 780, scale: 3,
              mobile: true, touch: true, platform: .android),
        .init(id: "ipad-mini", name: "iPad mini", width: 744, height: 1133, scale: 2,
              mobile: true, touch: true, platform: .iPad),
        .init(id: "ipad-pro-13", name: "iPad Pro 13\"", width: 1032, height: 1376, scale: 2,
              mobile: true, touch: true, platform: .iPad),
        .init(id: "galaxy-tab-s9", name: "Galaxy Tab S9", width: 800, height: 1280, scale: 2,
              mobile: true, touch: true, platform: .android),
        .init(id: "laptop", name: "Laptop", width: 1280, height: 800, scale: 2,
              mobile: false, touch: false),
        .init(id: "desktop", name: "Desktop", width: 1920, height: 1080, scale: 1,
              mobile: false, touch: false),
    ]

    /// The presets as a table, for `kinterm-browser device list` and agents.
    static var presetTable: String {
        let rows = presets.map { device in
            [device.id ?? "", device.name, "\(device.width)×\(device.height) @\(format(device.scale))x",
             [device.mobile ? "mobile" : nil, device.touch ? "touch" : nil].compactMap { $0 }.joined(separator: ", ")]
        }
        let widths = (0..<4).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            row.enumerated().map { column, text in
                column == row.count - 1 ? text : text.padding(toLength: widths[column] + 2, withPad: " ", startingAt: 0)
            }.joined()
        }.joined(separator: "\n")
    }

    /// Words that mean no device: the page fills the browser.
    private static let offWords: Set<String> = ["off", "none", "responsive", "fill", "reset", "clear", "no"]

    enum ParseError: LocalizedError {
        case unknown(String)
        case ambiguous(String, [String])

        var errorDescription: String? {
            switch self {
            case .unknown(let text):
                return "No device \"\(text)\". Use a preset (\(BrowserDevice.presets.compactMap(\.id).joined(separator: ", "))), "
                    + "a size like 390x844x3,mobile,touch, or off."
            case .ambiguous(let text, let names):
                return "\"\(text)\" could be \(names.joined(separator: " or ")). Say which."
            }
        }
    }

    /// A device from what was typed or sent: a preset's id or name (`iphone-16`,
    /// `iPhone 16`, `pixel`), a size as Chrome DevTools MCP's emulate takes it
    /// (`<width>x<height>[x<pixel ratio>][,mobile][,touch][,landscape]`), or
    /// `off` (nil). A preset may be followed by `,landscape`. A size without
    /// a pixel ratio gets `defaultScale`, the screen's.
    static func parse(_ text: String, defaultScale: Double = 2) throws -> BrowserDevice? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var tokens = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let first = tokens.first, !first.isEmpty else { return nil }
        tokens.removeFirst()
        let flags = Set(tokens)
        if offWords.contains(first) { return nil }

        var device: BrowserDevice
        if let size = parseSize(first) {
            device = BrowserDevice(
                id: nil, name: "Custom", width: size.width, height: size.height, scale: size.scale ?? defaultScale,
                mobile: flags.contains("mobile"), touch: flags.contains("touch"))
            // Given as the page should see it; stored portrait.
            if flags.contains("landscape") {
                device.landscape = true
                swap(&device.width, &device.height)
            }
            return device
        }

        device = try preset(named: String(trimmed.split(separator: ",").first ?? ""))
        if flags.contains("landscape") { device.landscape = true }
        if flags.contains("portrait") { device.landscape = false }
        return device
    }

    /// `390x844`, `390x844x3`, `390×844@3`.
    private static func parseSize(_ text: String) -> (width: Int, height: Int, scale: Double?)? {
        let parts = text.replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "@", with: "x")
            .split(separator: "x", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3,
              let width = Int(parts[0]), let height = Int(parts[1]),
              (1...10000).contains(width), (1...10000).contains(height) else { return nil }
        if parts.count == 3 {
            guard let scale = Double(parts[2]), scale > 0, scale <= 10 else { return nil }
            return (width, height, scale)
        }
        return (width, height, nil)
    }

    static func preset(named text: String) throws -> BrowserDevice {
        let key = normalize(text)
        if let exact = presets.first(where: { normalize($0.id ?? "") == key || normalize($0.name) == key }) {
            return exact
        }
        let partial = presets.filter { normalize($0.name).contains(key) || normalize($0.id ?? "").contains(key) }
        if partial.count == 1, !key.isEmpty { return partial[0] }
        if partial.count > 1 { throw ParseError.ambiguous(text, partial.map(\.name)) }
        throw ParseError.unknown(text)
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Applying it

    /// Put the device on a page, or take it off (nil), through the page's
    /// own DevTools session. KinTerm sizes Chromium's view for the device
    /// (see BrowserContainerView.device); `fit` is how much a screen size is
    /// scaled down in it. False if the page wasn't ready; try again once it
    /// loads.
    @discardableResult
    static func apply(_ device: BrowserDevice?, fit: Double, to handle: UnsafeMutableRawPointer) -> Bool {
        guard let device else {
            let cleared = BrowserEngine.devTools(handle, "Emulation.clearDeviceMetricsOverride")
            BrowserEngine.devTools(handle, "Emulation.setTouchEmulationEnabled", ["enabled": false])
            BrowserEngine.devTools(handle, "Emulation.setEmitTouchEventsForMouse", ["enabled": false])
            BrowserEngine.devTools(handle, "Emulation.setUserAgentOverride", ["userAgent": ""])
            return cleared
        }
        guard applyMetrics(device, fit: fit, to: handle) else { return false }
        if device.touch {
            BrowserEngine.devTools(handle, "Emulation.setTouchEmulationEnabled", ["enabled": true, "maxTouchPoints": 5])
            BrowserEngine.devTools(handle, "Emulation.setEmitTouchEventsForMouse", [
                "enabled": true, "configuration": device.mobile ? "mobile" : "desktop",
            ])
        } else {
            BrowserEngine.devTools(handle, "Emulation.setTouchEmulationEnabled", ["enabled": false])
            BrowserEngine.devTools(handle, "Emulation.setEmitTouchEventsForMouse", ["enabled": false])
        }
        var agent: [String: Any] = ["userAgent": device.userAgent ?? ""]
        if let platform = device.navigatorPlatform { agent["platform"] = platform }
        if let metadata = device.userAgentMetadata { agent["userAgentMetadata"] = metadata }
        BrowserEngine.devTools(handle, "Emulation.setUserAgentOverride", agent)
        return true
    }

    /// The viewport, pixel ratio, screen and orientation, and the scale
    /// it's drawn at. Again after the browser is resized.
    @discardableResult
    static func applyMetrics(_ device: BrowserDevice, fit: Double, to handle: UnsafeMutableRawPointer) -> Bool {
        var metrics: [String: Any] = [
            "width": device.viewWidth,
            "height": device.viewHeight,
            "deviceScaleFactor": device.scale,
            "mobile": device.mobile,
            "screenWidth": device.viewWidth,
            "screenHeight": device.viewHeight,
            // A turned phone is at 90°; a laptop is landscape as it stands.
            "screenOrientation": [
                "type": device.isWide ? "landscapePrimary" : "portraitPrimary",
                "angle": device.landscape ? 90 : 0,
            ],
        ]
        // Drawn smaller in the view KinTerm made smaller; the page still gets
        // the full size. Without dontSetVisibleSize Chromium would resize its
        // view to the device's full size itself.
        metrics["scale"] = fit
        metrics["dontSetVisibleSize"] = true
        return BrowserEngine.devTools(handle, "Emulation.setDeviceMetricsOverride", metrics)
    }
}
