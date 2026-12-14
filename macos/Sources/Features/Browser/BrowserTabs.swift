import AppKit
import Combine
import SwiftUI

/// One browser's tabs: the browser beside a terminal, a grid tile, or a
/// browser window of its own each has its own. Each tab is a page with a
/// Chromium browser of its own; the tabs not in front stay open, hidden.
@MainActor
final class BrowserTabs: ObservableObject {
    @Published private(set) var pages: [BrowserPage]

    /// The tab in front.
    @Published private(set) var selected: BrowserPage

    /// The tab agents and `kinterm-browser` use. See agentTab.
    @Published private(set) var agentPage: BrowserPage?

    /// Whether you chose the agents' tab (Let Agents Use This Tab): it
    /// stays theirs until it closes or you choose another.
    @Published private(set) var agentPinned = false

    /// When agents last used the browser.
    private var agentUsed: Date?

    /// How long agents stay on their tab after using it while you look at
    /// another: about an agent's turn, with time to think between calls.
    private static let agentHold: TimeInterval = 180

    init(url: String) {
        let page = BrowserPage(url: url)
        pages = [page]
        selected = page
        page.tabs = self
    }

    /// The tab agents use: the one in front, so "look at this page" means
    /// the page you see. But while they work (or one was chosen for them)
    /// they stay on their tab when you switch to another, so the page
    /// doesn't change under them mid-task.
    var agentTab: BrowserPage {
        guard let agentPage, pages.contains(where: { $0 === agentPage }) else { return selected }
        return holdsAgentTab ? agentPage : selected
    }

    /// Whether agents stay on their tab rather than follow the one in front.
    private var holdsAgentTab: Bool {
        guard agentPage != nil else { return false }
        if agentPinned || agentPage?.agentActive == true { return true }
        return agentUsed.map { Date().timeIntervalSince($0) < Self.agentHold } ?? false
    }

    /// The tab for an agent's (or `kinterm-browser`'s) call, which holds it
    /// for them a while.
    func claimForAgents() -> BrowserPage {
        let page = agentTab
        if agentPage !== page { agentPage = page }
        agentUsed = Date()
        return page
    }

    /// Agents use this tab from their next tool call, until it closes or
    /// you choose another.
    func useForAgents(_ page: BrowserPage) {
        guard pages.contains(where: { $0 === page }) else { return }
        agentPage = page
        agentPinned = true
    }

    /// Agents use this tab now (they opened it), as if they'd been using it.
    func handOver(_ page: BrowserPage) {
        guard pages.contains(where: { $0 === page }) else { return }
        agentPage = page
        agentUsed = Date()
        if agentPinned { agentPinned = false }
    }

    /// Let agents follow the tab in front again.
    func unpinAgents() {
        agentPinned = false
        agentUsed = nil
    }

    /// Whether the tab strip marks the agents' tab: when it may not be the
    /// one in front.
    var showsAgentTab: Bool { pages.count > 1 && holdsAgentTab }

    // MARK: Opening

    /// A new tab at the address. From a link, it goes after the tab it came
    /// from (and the tabs that tab already opened), as in Chrome; otherwise
    /// at the end.
    @discardableResult
    func open(_ url: String, from opener: BrowserPage? = nil, select: Bool = true, focus: Bool = true) -> BrowserPage {
        let page = BrowserPage(url: url)
        page.tabs = self
        var index = pages.count
        if let opener, let at = pages.firstIndex(where: { $0 === opener }) {
            index = at + 1
            while index < pages.count, pages[index].opener === opener { index += 1 }
            page.opener = opener
        }
        pages.insert(page, at: index)
        if select { self.select(page, focus: focus) } else { changed() }
        return page
    }

    /// A blank tab in front, with the keyboard in its address field.
    func newTab() {
        let page = open("about:blank")
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .browserFocusAddress, object: page)
        }
    }

    /// The tab already showing the address, put in front, or a new one.
    func show(_ url: String) {
        let trimmed = { (url: String) in url.hasSuffix("/") ? String(url.dropLast()) : url }
        if let page = pages.first(where: { trimmed($0.url) == trimmed(url) }) {
            select(page)
        } else if selected.url == "about:blank" {
            selected.load(url)
        } else {
            open(url)
        }
    }

    /// A second tab at the same address.
    func duplicate(_ page: BrowserPage) {
        open(page.url, from: page)
    }

    // MARK: Switching

    func select(_ page: BrowserPage, focus: Bool = true) {
        guard pages.contains(where: { $0 === page }) else { return }
        if selected !== page {
            // Links opened from the old tab no longer go after it (but a
            // tab it just opened in front goes back to it when closed).
            for other in pages where other.opener === selected && other !== page { other.opener = nil }
            selected = page
            changed()
        }
        guard focus else { return }
        // After the view shows it.
        DispatchQueue.main.async { [weak page] in
            guard let page else { return }
            if page.url == "about:blank" {
                NotificationCenter.default.post(name: .browserFocusAddress, object: page)
            } else {
                page.focus()
            }
        }
    }

    /// The next tab (1) or the one before (-1), round the end.
    func selectNext(_ step: Int, focus: Bool = true) {
        guard pages.count > 1, let index = pages.firstIndex(where: { $0 === selected }) else { return }
        let count = pages.count
        select(pages[((index + step) % count + count) % count], focus: focus)
    }

    func move(_ page: BrowserPage, to index: Int) {
        guard let from = pages.firstIndex(where: { $0 === page }) else { return }
        let to = max(0, min(pages.count - 1, index))
        guard from != to else { return }
        pages.remove(at: from)
        pages.insert(page, at: to)
    }

    // MARK: Closing

    /// Close a tab, ending its page's process. The last tab isn't closed
    /// here: the browser goes with it (BrowserCenter.closeTab).
    func close(_ page: BrowserPage) {
        guard pages.count > 1, let index = pages.firstIndex(where: { $0 === page }) else { return }
        pages.remove(at: index)
        if agentPage === page {
            agentPage = nil
            agentPinned = false
        }
        if selected === page {
            // The tab it was opened from, if still there; else the next.
            let next = page.opener.flatMap { opener in pages.first { $0 === opener } }
                ?? pages[min(index, pages.count - 1)]
            selected = next
            select(next)
        }
        changed()
        page.close()
    }

    func closeOthers(than page: BrowserPage) {
        for other in pages where other !== page { close(other) }
        select(page)
    }

    /// Close every tab, as the browser goes.
    func closeAll() {
        for page in pages { page.close() }
        agentPage = nil
        agentPinned = false
    }

    /// Before the browser moves to another window: each tab reopens there
    /// at its address (see BrowserPage.prepareToMove).
    func prepareToMove() {
        for page in pages { page.prepareToMove() }
    }

    private func changed() {
        BrowserCenter.shared.tabsChanged(self)
    }
}

// MARK: - Tab strip

/// The tabs over a browser's toolbar, once it has more than one: click to
/// switch, × or ⌘W to close, drag to reorder, + or ⌘T for a new tab.
struct BrowserTabStrip: View {
    @ObservedObject var tabs: BrowserTabs

    private static let minWidth: CGFloat = 84
    private static let maxWidth: CGFloat = 220
    private static let height: CGFloat = 30

    @State private var dragging: BrowserPage?
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geometry in
                let count = CGFloat(tabs.pages.count)
                let width = min(Self.maxWidth, max(Self.minWidth, geometry.size.width / max(1, count)))
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(tabs.pages, id: \.id) { page in
                                BrowserTabItem(
                                    page: page,
                                    tabs: tabs,
                                    isSelected: page === tabs.selected,
                                    isAgents: tabs.showsAgentTab && page === tabs.agentTab)
                                .frame(width: width)
                                .offset(x: dragging === page ? dragOffset : 0)
                                .zIndex(dragging === page ? 1 : 0)
                                .gesture(reorder(page, width: width))
                                .id(page.id)
                            }
                        }
                    }
                    .onChange(of: tabs.selected.id) { id in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                    }
                }
            }
            BrowserButton(symbol: "plus", help: "New Tab (⌘T)") { tabs.newTab() }
                .padding(.horizontal, 4)
        }
        .frame(height: Self.height)
        .background(ReviewColors.background)
    }

    /// Drag a tab sideways to move it among the others.
    private func reorder(_ page: BrowserPage, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                if dragging !== page {
                    dragging = page
                    tabs.select(page, focus: false)
                }
                dragOffset = value.translation.width
                // Past half a neighbour: swap with it.
                guard let index = tabs.pages.firstIndex(where: { $0 === page }) else { return }
                if dragOffset > width / 2, index < tabs.pages.count - 1 {
                    tabs.move(page, to: index + 1)
                    dragOffset -= width
                } else if dragOffset < -width / 2, index > 0 {
                    tabs.move(page, to: index - 1)
                    dragOffset += width
                }
            }
            .onEnded { _ in
                withAnimation(.easeOut(duration: 0.12)) { dragOffset = 0 }
                dragging = nil
                tabs.select(page)
            }
    }
}

private struct BrowserTabItem: View {
    @ObservedObject var page: BrowserPage
    let tabs: BrowserTabs
    let isSelected: Bool

    /// The tab agents use (marked once there's a choice).
    let isAgents: Bool

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            icon.frame(width: 12, height: 12)
            Text(page.displayTitle)
                .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                .foregroundColor(isSelected ? ReviewColors.text : ReviewColors.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                BrowserCenter.shared.closeTab(page)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(ReviewColors.secondary)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hovering ? ReviewColors.hovered : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isSelected || hovering ? 1 : 0)
            .help("Close Tab (⌘W)")
            .accessibilityLabel("Close Tab")
        }
        .padding(.leading, 9)
        .padding(.trailing, 5)
        .frame(maxHeight: .infinity)
        .background(isSelected ? ReviewColors.surface : hovering ? ReviewColors.hovered : .clear)
        .overlay(alignment: .trailing) {
            if !isSelected { Rectangle().fill(ReviewColors.border).frame(width: 1).padding(.vertical, 8) }
        }
        .overlay(alignment: .top) {
            if isSelected { Rectangle().fill(ReviewColors.accent).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { tabs.select(page) }
        .help(helpText)
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(page.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var icon: some View {
        if page.agentActive {
            Image(systemName: "cursorarrow.motionlines")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(KinTermBrand.blue)
        } else if page.isLoading {
            ProgressView().controlSize(.mini).scaleEffect(0.7)
        } else if isAgents {
            Image(systemName: "cursorarrow.motionlines")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(ReviewColors.secondary)
        } else if !page.consoleErrors.isEmpty {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 8))
                .foregroundColor(ReviewColors.removedText)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 9))
                .foregroundColor(ReviewColors.secondary)
        }
    }

    private var helpText: String {
        let address = page.url == "about:blank" ? "" : "\n\(page.url)"
        return page.displayTitle + address + (isAgents ? "\nAgents are using this tab" : "")
    }

    @ViewBuilder
    private var menu: some View {
        Button("New Tab") { tabs.newTab() }
        Button("Duplicate Tab") { tabs.duplicate(page) }
        Button("Reload Tab") { page.run(.reload) }
        Divider()
        if tabs.agentPinned, tabs.agentPage === page {
            Button("Let Agents Use the Tab in Front") { tabs.unpinAgents() }
        } else {
            Button("Let Agents Use This Tab") { tabs.useForAgents(page) }
        }
        if let url = URL(string: page.url), page.url != "about:blank" {
            Button("Copy Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(page.url, forType: .string)
            }
            Button("Open in Your Default Browser") { NSWorkspace.shared.open(url) }
        }
        Divider()
        Button("Close Tab") { BrowserCenter.shared.closeTab(page) }
        Button("Close Other Tabs") { tabs.closeOthers(than: page) }
            .disabled(tabs.pages.count < 2)
    }
}
