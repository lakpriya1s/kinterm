import SwiftUI

/// The toolbar's device control: a menu of phones, tablets and screen
/// sizes, and while one is on, its name, size and a rotate button.
struct BrowserDeviceControl: View {
    @ObservedObject var page: BrowserPage

    @State private var editing = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 1) {
            menu
            if page.device != nil {
                BrowserButton(symbol: "rotate.right", help: "Rotate the Device") { page.rotateDevice() }
            }
        }
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            BrowserDeviceEditor(page: page) { editing = false }
        }
    }

    private var menu: some View {
        Menu {
            Toggle("Fill the Browser", isOn: binding(for: nil))
            ForEach(BrowserDevice.Group.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(BrowserDevice.presets.filter { $0.group == group }, id: \.id) { preset in
                        Toggle(
                            "\(preset.name)  \(preset.width)×\(preset.height)",
                            isOn: binding(for: preset))
                    }
                }
            }
            Divider()
            Button("Rotate") { page.rotateDevice() }
                .disabled(page.device == nil)
            Button("Custom Size…") { editing = true }
        } label: {
            label
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(page.device.map { "Device: \($0.summary)" } ?? "Device")
    }

    @ViewBuilder
    private var label: some View {
        if let device = page.device {
            HStack(spacing: 4) {
                Image(systemName: symbol(for: device))
                Text(readout(device))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(ReviewColors.accent)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5).fill(ReviewColors.accent.opacity(0.18)))
        } else {
            Image(systemName: "iphone")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(hovering ? ReviewColors.text : ReviewColors.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? ReviewColors.hovered : .clear))
        }
    }

    /// `iPhone 16 · 72%`, `390×844`: short, so the address keeps its room.
    /// The rest is in the help.
    private func readout(_ device: BrowserDevice) -> String {
        var text = device.id != nil ? device.name : "\(device.viewWidth)×\(device.viewHeight)"
        if page.deviceFit < 0.995 { text += " · \(Int((page.deviceFit * 100).rounded()))%" }
        return text
    }

    private var help: String {
        guard let device = page.device else { return "Show the Page as a Phone, Tablet or Screen Size" }
        var help = "Device: \(device.summary)"
        if page.deviceFit < 0.995 {
            help += "\nShown smaller to fit the browser; the page is the device's full size."
        }
        return help
    }

    private func symbol(for device: BrowserDevice) -> String {
        switch device.group {
        case .phones: return device.isWide ? "iphone.landscape" : "iphone"
        case .tablets: return device.isWide ? "ipad.landscape" : "ipad"
        case .desktop: return "laptopcomputer"
        }
    }

    /// On for the device that's on (by preset), and picking it turns it on.
    private func binding(for preset: BrowserDevice?) -> Binding<Bool> {
        Binding(
            get: {
                guard let preset else { return page.device == nil }
                return page.device?.id != nil && page.device?.id == preset.id
            },
            set: { on in
                guard on else { return }
                // Keep the orientation when switching between presets.
                var device = preset
                if let current = page.device, current.landscape, device?.mobile == true { device?.landscape = true }
                page.setDevice(device)
            })
    }
}

/// A size of your own: width, height, pixel ratio, mobile and touch.
private struct BrowserDeviceEditor: View {
    @ObservedObject var page: BrowserPage
    let done: () -> Void

    @State private var width = 390
    @State private var height = 844
    @State private var scale = 3.0
    @State private var mobile = true
    @State private var touch = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Custom Size").font(.headline)
            HStack(spacing: 6) {
                field(value: $width, label: "Width")
                Text("×").foregroundColor(.secondary)
                field(value: $height, label: "Height")
                Text("@").foregroundColor(.secondary)
                TextField("Pixel ratio", value: $scale, format: .number)
                    .frame(width: 44)
                    .help("Pixel ratio (devicePixelRatio)")
                Text("x").foregroundColor(.secondary)
            }
            .textFieldStyle(.roundedBorder)
            Toggle("Mobile (viewport meta tag, overlay scrollbars)", isOn: $mobile)
            Toggle("Touch (taps instead of clicks)", isOn: $touch)
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            guard let device = page.device else { return }
            width = device.viewWidth
            height = device.viewHeight
            scale = device.scale
            mobile = device.mobile
            touch = device.touch
        }
    }

    private func field(value: Binding<Int>, label: String) -> some View {
        TextField(label, value: value, format: .number)
            .frame(width: 58)
            .help(label + " in CSS pixels")
    }

    private func apply() {
        let width = min(10000, max(1, width))
        let height = min(10000, max(1, height))
        let device = BrowserDevice(
            id: nil, name: "Custom", width: width, height: height,
            scale: min(10, max(0.25, scale)), mobile: mobile, touch: touch)
        page.setDevice(device)
        done()
    }
}
