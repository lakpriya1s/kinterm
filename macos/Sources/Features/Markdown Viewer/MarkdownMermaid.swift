import Foundation

/// Draws ```mermaid blocks as diagrams, with the Mermaid bundled in the app
/// (Mermaid/mermaid.min.js). It runs in the viewer's own script world: the
/// page's scripts stay off.
enum MarkdownMermaid {
    /// Mermaid itself, read when a page first needs it.
    static let source: String? = Bundle.main.url(forResource: "mermaid.min", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        // Evaluate to something the app can take back.
        .map { $0 + "\n;0" }

    /// Whether the page has blocks to draw.
    static func hasDiagrams(_ html: String) -> Bool {
        html.contains("<code class=\"language-mermaid\">")
    }

    /// Replaces each block with its diagram, keeping the block's line
    /// marks for comments and changes. A block that doesn't parse stays
    /// as code under a note saying why. Returns how many it drew.
    static let render = """
        const blocks = [...document.querySelectorAll('pre > code.language-mermaid')];
        if (!blocks.length || typeof mermaid === 'undefined') return 0;
        const style = getComputedStyle(document.body);
        const rgb = (style.backgroundColor.match(/[\\d.]+/g) || ['255', '255', '255']).map(Number);
        const dark = 0.299 * rgb[0] + 0.587 * rgb[1] + 0.114 * rgb[2] < 128;
        mermaid.initialize({
          startOnLoad: false,
          securityLevel: 'strict',
          theme: dark ? 'dark' : 'default',
          fontFamily: style.fontFamily,
          // Text as SVG, not HTML, so a diagram can be drawn into a picture
          // to zoom.
          htmlLabels: false,
          flowchart: { htmlLabels: false },
        });
        let drawn = 0;
        for (const [i, code] of blocks.entries()) {
          const pre = code.parentElement;
          const id = 'kt-mermaid-' + i;
          try {
            const { svg } = await mermaid.render(id, code.textContent);
            const div = document.createElement('div');
            for (const a of pre.attributes) div.setAttribute(a.name, a.value);
            div.classList.add('kt-mermaid');
            div.innerHTML = svg;
            pre.replaceWith(div);
            drawn++;
          } catch (e) {
            // Mermaid leaves its error drawing in the page.
            for (const stray of [document.getElementById(id), document.getElementById('d' + id)]) {
              if (stray) stray.remove();
            }
            const note = document.createElement('div');
            note.className = 'kt-mermaid-error';
            note.textContent = "This Mermaid diagram couldn't be drawn: " + String((e && e.message) || e).split('\\n')[0];
            pre.before(note);
          }
        }
        return drawn;
        """
}
