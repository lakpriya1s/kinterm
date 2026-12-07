//
//  BrowserDeviceTests.swift
//  GhosttyTests
//
//  Tests for the browser's devices: what `kinterm-browser device`, the
//  toolbar and agents' set_device / emulate viewports turn into.
//

import Foundation
import Testing
@testable import Ghostty

struct BrowserDeviceTests {
    @Test func presetsByIdNameOrPart() throws {
        #expect(try BrowserDevice.parse("iphone-16")?.id == "iphone-16")
        #expect(try BrowserDevice.parse("iPhone 16")?.id == "iphone-16")
        #expect(try BrowserDevice.parse("  Pixel  ")?.id == "pixel-8")
        #expect(try BrowserDevice.parse("galaxy tab")?.id == "galaxy-tab-s9")
    }

    @Test func offWords() throws {
        for word in ["off", "none", "Responsive", "fill", "reset", ""] {
            #expect(try BrowserDevice.parse(word) == nil)
        }
    }

    @Test func ambiguousAndUnknown() {
        #expect(throws: BrowserDevice.ParseError.self) { try BrowserDevice.parse("ipad") }
        #expect(throws: BrowserDevice.ParseError.self) { try BrowserDevice.parse("nokia") }
        #expect(throws: BrowserDevice.ParseError.self) { try BrowserDevice.parse("0x844") }
    }

    @Test func sizesAsEmulateTakesThem() throws {
        let phone = try #require(try BrowserDevice.parse("390x844x3,mobile,touch"))
        #expect(phone.id == nil)
        #expect(phone.viewWidth == 390 && phone.viewHeight == 844)
        #expect(phone.scale == 3 && phone.mobile && phone.touch)
        #expect(phone.userAgent == nil)

        // Without a pixel ratio, the one given for the screen.
        let plain = try #require(try BrowserDevice.parse("1024×768", defaultScale: 2))
        #expect(plain.scale == 2 && !plain.mobile && !plain.touch)
        #expect(try BrowserDevice.parse("390x844@2.5")?.scale == 2.5)
    }

    @Test func landscapeKeepsTheSizeAsGiven() throws {
        // As the page should see it, either way round.
        let wide = try #require(try BrowserDevice.parse("844x390x3,mobile,touch,landscape"))
        #expect(wide.viewWidth == 844 && wide.viewHeight == 390)
        #expect(wide.isWide)
        let turned = try #require(try BrowserDevice.parse("pixel-8,landscape"))
        #expect(turned.viewWidth == 915 && turned.viewHeight == 412)
        #expect(turned.rotated.viewWidth == 412)
    }

    @Test func userAgentsByPlatform() throws {
        #expect(try BrowserDevice.parse("iphone-se")?.userAgent?.contains("iPhone OS") == true)
        #expect(try BrowserDevice.parse("ipad-mini")?.userAgent?.contains("Macintosh") == true)
        #expect(try BrowserDevice.parse("pixel-8")?.userAgent?.contains("Android") == true)
        #expect(try BrowserDevice.parse("laptop")?.userAgent == nil)
        var custom = try #require(try BrowserDevice.parse("iphone-16"))
        custom.customUserAgent = "Test/1.0"
        #expect(custom.userAgent == "Test/1.0")
    }

    @Test func groups() {
        let groups = Dictionary(grouping: BrowserDevice.presets, by: \.group)
        #expect(groups[.phones]?.allSatisfy { $0.mobile && min($0.width, $0.height) < 600 } == true)
        #expect(groups[.tablets]?.count == 3)
        #expect(groups[.desktop]?.map(\.id) == ["laptop", "desktop"])
        // Every preset has an id the CLI can take.
        #expect(Set(BrowserDevice.presets.compactMap(\.id)).count == BrowserDevice.presets.count)
    }
}
