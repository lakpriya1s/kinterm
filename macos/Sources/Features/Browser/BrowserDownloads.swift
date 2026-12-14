import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A file a page downloaded. Chromium saves it in the Downloads folder (see
/// OnBeforeDownload in kinterm_browser.mm) and reports how it's going.
struct BrowserDownload: Identifiable, Equatable {
    enum State: String {
        case downloading = "progress"
        case complete, canceled, failed
    }

    let id: UInt32
    let path: String
    let url: String
    let received: Int64
    /// Nil when the server didn't say.
    let total: Int64?
    let state: State

    var name: String { (path as NSString).lastPathComponent }

    /// How much is done, 0 to 1, if the size is known.
    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }

    /// The module's KT_EVENT_DOWNLOAD value.
    init?(json: String) {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? Int,
              let path = object["path"] as? String, !path.isEmpty,
              let state = (object["state"] as? String).flatMap(State.init(rawValue:)) else { return nil }
        self.id = UInt32(truncatingIfNeeded: id)
        self.path = path
        self.url = object["url"] as? String ?? ""
        self.received = Int64((object["received"] as? Double) ?? 0)
        let total = Int64((object["total"] as? Double) ?? -1)
        self.total = total > 0 ? total : nil
        self.state = state
    }

    /// What the list says about it: `3.2 MB of 10 MB`, `Done · 10 MB`…
    var status: String {
        let bytes = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        switch state {
        case .downloading:
            if let total { return "\(bytes(received)) of \(bytes(total))" }
            return bytes(received)
        case .complete:
            return FileManager.default.fileExists(atPath: path) ? bytes(received) : "Moved or deleted"
        case .canceled:
            return "Canceled"
        case .failed:
            return "Failed"
        }
    }

    /// Done: the Downloads stack in the Dock bounces, as it does for
    /// Safari's and Chrome's downloads.
    func finished() {
        DistributedNotificationCenter.default().post(
            name: Notification.Name("com.apple.DownloadFileFinished"), object: path)
    }
}

/// The toolbar's downloads button: a ring shows progress, and it opens the
/// session's list. BrowserView shows it once something was downloaded, or
/// when the list is asked for.
struct BrowserDownloadsControl: View {
    /// Whether the list is open.
    @Binding var showing: Bool

    @ObservedObject private var center = BrowserCenter.shared
    @State private var hovering = false

    private var active: [BrowserDownload] { center.downloads.filter { $0.state == .downloading } }

    /// Of everything under way, how much is done, if every size is known.
    private var progress: Double? {
        let active = active
        guard !active.isEmpty else { return nil }
        let totals = active.compactMap(\.total)
        guard totals.count == active.count else { return nil }
        let total = totals.reduce(0, +)
        return total > 0 ? Double(active.map(\.received).reduce(0, +)) / Double(total) : nil
    }

    var body: some View {
        Button { showing.toggle() } label: {
            ZStack {
                if !active.isEmpty {
                    Circle().stroke(ReviewColors.accent.opacity(0.25), lineWidth: 2)
                    if let progress {
                        Circle()
                            .trim(from: 0, to: max(0.03, progress))
                            .stroke(ReviewColors.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
                Image(systemName: active.isEmpty ? "arrow.down.circle" : "arrow.down")
                    .font(.system(size: active.isEmpty ? 11 : 9, weight: .semibold))
                    .foregroundColor(
                        !active.isEmpty ? ReviewColors.accent : hovering ? ReviewColors.text : ReviewColors.secondary)
            }
            .frame(width: 16, height: 16)
            .frame(width: 24, height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(
                showing ? ReviewColors.accent.opacity(0.18) : hovering ? ReviewColors.hovered : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            BrowserDownloadsList()
        }
    }

    private var help: String {
        let active = active
        if active.count == 1 { return "Downloading \(active[0].name)" }
        if active.count > 1 { return "Downloading \(active.count) files" }
        return "Downloads"
    }
}

private struct BrowserDownloadsList: View {
    @ObservedObject private var center = BrowserCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Downloads")
                .font(.headline)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            if center.downloads.isEmpty {
                Text("Nothing downloaded since KinTerm started.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(center.downloads) { download in
                            BrowserDownloadRow(download: download) { center.cancel(download) }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .frame(maxHeight: 320)
            }
            Divider().padding(.top, 6)
            HStack {
                Button("Open Downloads Folder") {
                    if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                        NSWorkspace.shared.open(folder)
                    }
                }
                Spacer()
                Button("Clear") { center.clearDownloads() }
                    .disabled(!center.downloads.contains { $0.state != .downloading })
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 320)
    }
}

private struct BrowserDownloadRow: View {
    let download: BrowserDownload
    let cancel: () -> Void

    @State private var hovering = false

    private var exists: Bool { FileManager.default.fileExists(atPath: download.path) }

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 28, height: 28)
                .opacity(download.state == .complete ? 1 : 0.5)
            VStack(alignment: .leading, spacing: 3) {
                Text(download.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if download.state == .downloading {
                    if let fraction = download.fraction {
                        ProgressView(value: fraction).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                }
                Text(download.status)
                    .font(.system(size: 10))
                    .foregroundColor(download.state == .failed ? ReviewColors.removedText : .secondary)
            }
            Spacer(minLength: 4)
            // System colours: the popover follows the system's appearance,
            // not the toolbar's dark one.
            switch download.state {
            case .downloading:
                rowButton(symbol: "xmark.circle.fill", help: "Cancel Download", action: cancel)
            case .complete where exists:
                rowButton(symbol: "magnifyingglass", help: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: download.path)])
                }
            default:
                EmptyView()
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Color.primary.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { open() }
        .help(download.state == .complete ? "Double-click to open · \(download.url)" : download.url)
        .contextMenu {
            Button("Open") { open() }.disabled(download.state != .complete || !exists)
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: download.path)])
            }
            .disabled(!exists)
            Button("Copy Download Address") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(download.url, forType: .string)
            }
            .disabled(download.url.isEmpty)
            if download.state == .downloading {
                Divider()
                Button("Cancel Download", action: cancel)
            }
        }
    }

    private func rowButton(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }

    private var icon: NSImage {
        if download.state == .complete, exists { return NSWorkspace.shared.icon(forFile: download.path) }
        let ext = (download.name as NSString).pathExtension
        if let type = UTType(filenameExtension: ext) { return NSWorkspace.shared.icon(for: type) }
        return NSWorkspace.shared.icon(for: .data)
    }

    private func open() {
        guard download.state == .complete, exists else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: download.path))
    }
}
