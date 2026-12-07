import AppKit
import Testing
import WebKit
@testable import Ghostty

/// Mermaid blocks in the Markdown Viewer: drawn with the bundled Mermaid in
/// the viewer's own script world (the page's scripts are off), and a click
/// on a diagram sends the app a picture of it to zoom.
@MainActor
struct MarkdownMermaidTests {
    private final class Messages: NSObject, WKScriptMessageHandler {
        var received: [[String: Any]] = []

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any] { received.append(body) }
        }
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        var done = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done = true }
    }

    private static func wait(_ seconds: Double = 10, until: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !until(), Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// A page like the viewer's: the same settings and script.
    private func page(_ markdown: String) async -> (WKWebView, Messages, NSWindow) {
        let messages = Messages()
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let content = WKUserContentController()
        content.addUserScript(WKUserScript(
            source: MarkdownPageScript.source, injectionTime: .atDocumentEnd,
            forMainFrameOnly: true, in: .defaultClient))
        content.add(messages, contentWorld: .defaultClient, name: MarkdownPageScript.handler)
        config.userContentController = content
        let frame = NSRect(x: 0, y: 0, width: 900, height: 900)
        let web = WKWebView(frame: frame, configuration: config)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        let loaded = Loaded()
        web.navigationDelegate = loaded
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mermaid-test.md")
        web.loadHTMLString(MarkdownRenderer.page(markdown, file: file), baseURL: file)
        await Self.wait { loaded.done }
        return (web, messages, window)
    }

    private let markdown = """
        # Diagrams

        ```mermaid
        flowchart LR
          A[Pane] --> B{Close?}
          B -- yes --> C[Closed]
        ```

        ```mermaid
        this is not a diagram
        ```
        """

    @Test func drawsDiagramsAndZoomsThem() async throws {
        #expect(MarkdownMermaid.hasDiagrams(MarkdownRenderer.page(markdown, file: URL(fileURLWithPath: "/tmp/a.md"))))
        let mermaid = try #require(MarkdownMermaid.source, "mermaid.min.js isn't in the app")
        let (web, messages, window) = await page(markdown)
        defer { window.close() }

        _ = try await web.evaluateJavaScript(mermaid, in: nil, contentWorld: .defaultClient)
        let drawn = try await web.callAsyncJavaScript(
            MarkdownMermaid.render, arguments: [:], in: nil, contentWorld: .defaultClient) as? Int
        #expect(drawn == 1)

        let shape = try await web.callAsyncJavaScript("""
            const d = document.querySelector('.kt-mermaid');
            return [
              document.querySelectorAll('.kt-mermaid svg').length,
              d ? d.getAttribute('data-kt-line') : '',
              document.querySelectorAll('.kt-mermaid-error').length,
              document.querySelectorAll('pre > code.language-mermaid').length,
              document.body.innerText.includes('Syntax error') ? 1 : 0,
            ].join(',');
            """, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
        // One diagram keeping its block's lines, one note, the bad block
        // still shown as code, and no Mermaid error drawing left behind.
        #expect(shape == "1,3-7,1,1,0")

        _ = try await web.callAsyncJavaScript("""
            document.querySelector('.kt-mermaid svg g')
              .dispatchEvent(new MouseEvent('click', { bubbles: true, button: 0 }));
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        await Self.wait { messages.received.contains { $0["type"] as? String == "image" } }
        let image = try #require(messages.received.first { $0["type"] as? String == "image" })
        let src = try #require(image["src"] as? String)
        #expect(src.hasPrefix("data:image/png;base64,"))
        let data = try #require(Data(base64Encoded: String(src.dropFirst("data:image/png;base64,".count))))
        let picture = try #require(NSImage(data: data))
        #expect(picture.size.width > 600)

        if let out = ProcessInfo.processInfo.environment["KINTERM_MERMAID_TEST_OUT"] {
            try? data.write(to: URL(fileURLWithPath: out).appendingPathComponent("zoomed.png"))
            let shot = try await web.takeSnapshot(configuration: nil)
            if let tiff = shot.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: out).appendingPathComponent("page.png"))
            }
        }
    }
}
