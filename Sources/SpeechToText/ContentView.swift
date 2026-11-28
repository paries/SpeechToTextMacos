import AppKit
import SwiftUI

struct ContentView: View {
    let transcriber: Transcriber
    let remote: RemoteServer
    @State private var deviceMonitor = AudioDeviceMonitor()
    @AppStorage("textStyle") private var style = TextStyle()
    /// When off, the transcript fills the whole window: no settings panel, toolbar or status bar.
    @AppStorage("showSettings") private var showSettings = true

    var body: some View {
        TranscriptView(
            finalized: transcriber.finalizedText,
            volatile: transcriber.volatileText,
            style: style
        )
        .overlay(alignment: .topTrailing) {
            if !showSettings { ShowSettingsButton { showSettings = true } }
        }
        .safeAreaInset(edge: .bottom) {
            if showSettings { statusBar }
        }
        .inspector(isPresented: $showSettings) {
            SettingsPanel(
                style: $style,
                microphone: microphoneSelection,
                devices: deviceMonitor.devices,
                level: transcriber.level,
                isListening: transcriber.state == .listening,
                filterCount: transcriber.wordFilter.entryCount,
                reloadFilter: transcriber.reloadWordFilter,
                remote: remote,
                collapse: { showSettings = false }
            )
            .inspectorColumnWidth(min: 240, ideal: 260, max: 320)
        }
        .toolbar { toolbarContent }
        .toolbar(showSettings ? .visible : .hidden, for: .windowToolbar)
        .frame(minWidth: 600, minHeight: 360)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                transcriber.toggle()
            } label: {
                Label(
                    transcriber.isRunning ? "Stop" : "Start",
                    systemImage: transcriber.isRunning ? "stop.circle.fill" : "mic.circle.fill"
                )
            }
            .help(transcriber.isRunning ? "Stop listening (⌘R)" : "Start listening (⌘R)")
            .disabled(transcriber.state == .stopping)

            Button {
                transcriber.copyToPasteboard()
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .help("Copy transcript (⇧⌘C)")

            Button {
                transcriber.clear()
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .help("Clear transcript (⌘K)")

            Button {
                showSettings = false
            } label: {
                Label("Hide Settings", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help("Hide settings so the text fills the window (⌘\\)")
        }
    }

    /// Falls back to "System Default" when the saved microphone is unplugged.
    private var microphoneSelection: Binding<String?> {
        Binding {
            let uid = transcriber.inputDeviceUID
            return deviceMonitor.devices.contains { $0.uid == uid } ? uid : nil
        } set: {
            transcriber.inputDeviceUID = $0
        }
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            switch transcriber.state {
            case .idle:
                Image(systemName: "mic.slash")
                Text("Not listening — press Start or ⌘R")
            case .preparing(let message):
                ProgressView().controlSize(.small)
                Text(message)
            case .listening:
                Image(systemName: "mic.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating)
                Text("Listening on \(deviceMonitor.name(forUID: microphoneSelection.wrappedValue))")
            case .stopping:
                ProgressView().controlSize(.small)
                Text("Finishing…")
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text(message).lineLimit(2)
            }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// A faint button in the corner of the full-window transcript that brings the settings back.
private struct ShowSettingsButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.trailing")
                .font(.title3)
                .padding(8)
                .background(.regularMaterial, in: .circle)
        }
        .buttonStyle(.plain)
        .opacity(isHovering ? 1 : 0.15)
        .onHover { isHovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: isHovering)
        .padding(12)
        .help("Show settings (⌘\\)")
    }
}

private struct TranscriptView: View {
    let finalized: String
    let volatile: String
    let style: TextStyle

    var body: some View {
        ScrollView {
            Text(attributedTranscript)
                .font(style.font)
                .underline(style.isUnderlined)
                .foregroundStyle(style.textColor.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(20)
        }
        .defaultScrollAnchor(.bottom)
        .padding(style.margin)
        .background(style.backgroundColor.color)
    }

    private var attributedTranscript: AttributedString {
        var text = AttributedString(finalized)
        var pending = AttributedString(volatile)
        // Show not-yet-final words in their own color so it's clear they may still change.
        pending.foregroundColor = style.liveTextColor.color
        text.append(pending)
        return text
    }
}

private struct SettingsPanel: View {
    @Binding var style: TextStyle
    @Binding var microphone: String?
    let devices: [AudioInputDevice]
    let level: Float
    let isListening: Bool
    let filterCount: Int
    let reloadFilter: () -> Void
    @Bindable var remote: RemoteServer
    let collapse: () -> Void

    private static let fontFamilies = [TextStyle.systemFamily] + NSFontManager.shared.availableFontFamilies

    var body: some View {
        Form {
            Section("Input") {
                Picker("Microphone", selection: $microphone) {
                    Text("System Default").tag(String?.none)
                    Divider()
                    ForEach(devices) { device in
                        Text(device.name).tag(Optional(device.uid))
                    }
                }
                .help("Choose the microphone to listen to")

                LabeledContent("Level") {
                    LevelMeter(level: isListening ? level : 0)
                }
            }

            Section("Font") {
                Picker("Family", selection: $style.fontFamily) {
                    ForEach(Self.fontFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }

                LabeledContent("Size") {
                    HStack {
                        Slider(value: $style.fontSize, in: 10...160, step: 1)
                        Text("\(Int(style.fontSize))")
                            .monospacedDigit()
                            .frame(width: 32, alignment: .trailing)
                    }
                }

                Toggle("Bold", isOn: $style.isBold)
                Toggle("Italic", isOn: $style.isItalic)
                Toggle("Underline", isOn: $style.isUnderlined)
            }

            Section("Colors") {
                ColorPicker("Text", selection: $style.textColor.color, supportsOpacity: false)
                ColorPicker("Live Text", selection: $style.liveTextColor.color, supportsOpacity: false)
                    .help("Color of words while they're still being recognized, before the sentence is finished")
                ColorPicker("Background", selection: $style.backgroundColor.color, supportsOpacity: false)
            }

            Section {
                Picker("Margin", selection: $style.margin) {
                    ForEach(Array(stride(from: 0, through: 300, by: 10)), id: \.self) { value in
                        Text("\(value) pt").tag(Double(value))
                    }
                }
            } header: {
                Text("Layout")
            } footer: {
                Text("Adds space around the text, for TVs that cut off the edges of the picture.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Button("Reset to Defaults") { style = TextStyle() }
            }

            Section {
                LabeledContent("Filtered words", value: "\(filterCount)")
                HStack {
                    Button("Edit List…") { NSWorkspace.shared.open(WordFilter.fileURL) }
                    Button("Reload", action: reloadFilter)
                }
            } header: {
                Text("Word Filter")
            } footer: {
                Text("Words in this list are shown as ***. After editing, click Reload.")
                    .foregroundStyle(.secondary)
            }

            RemoteSection(remote: remote)
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0) { header }
    }

    private var header: some View {
        HStack {
            Text("Settings").font(.headline)
            Spacer()
            Button(action: collapse) {
                Image(systemName: "sidebar.trailing")
            }
            .buttonStyle(.borderless)
            .help("Collapse settings so the text fills the window (⌘\\)")
            .accessibilityLabel("Collapse Settings")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// Settings for the phone remote. The PIN and QR code stay hidden until asked for,
/// because this panel may be on the big screen in front of the audience.
private struct RemoteSection: View {
    @Bindable var remote: RemoteServer
    @State private var isPINVisible = false
    @State private var isShowingQR = false

    var body: some View {
        Section {
            Toggle("Enable Remote", isOn: $remote.isEnabled)

            if remote.isEnabled {
                LabeledContent("Status") {
                    switch remote.status {
                    case .off: Text("Off")
                    case .starting: Text("Starting…")
                    case .running: Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    case .failed(let message): Text(message).foregroundStyle(.red)
                    }
                }

                LabeledContent("Address") {
                    VStack(alignment: .trailing) {
                        ForEach(addresses, id: \.self) { Text($0) }
                    }
                    .textSelection(.enabled)
                }

                LabeledContent("PIN") {
                    HStack {
                        Text(isPINVisible ? remote.pin : "••••")
                            .monospacedDigit()
                            .textSelection(.enabled)
                        Button {
                            isPINVisible.toggle()
                        } label: {
                            Image(systemName: isPINVisible ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .help(isPINVisible ? "Hide PIN" : "Show PIN")
                    }
                }

                HStack {
                    Button("Show QR Code…") { isShowingQR = true }
                        .popover(isPresented: $isShowingQR) { qrPopover }
                    Button("New PIN") { remote.regeneratePIN() }
                        .help("Make a new PIN. Phones using the old one will be asked for it.")
                }
            }
        } header: {
            Text("Remote Control")
        } footer: {
            Text("Control Start, Stop and Clear from your iPhone. Open the address in Safari while on the same Wi-Fi (or join the Mac to your iPhone's hotspot), then Share › Add to Home Screen.")
                .foregroundStyle(.secondary)
        }
    }

    private var addresses: [String] {
        let port = RemoteServer.port
        var result = remote.addresses.map { "http://\($0):\(port)" }
        if let name = remote.localHostName { result.append("http://\(name):\(port)") }
        return result
    }

    private var qrPopover: some View {
        VStack(spacing: 12) {
            if let image = remote.qrCode() {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
            }
            Text("Scan with the iPhone camera.\nThe PIN is filled in for you.")
                .multilineTextAlignment(.center)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}

/// Segmented input level meter: green, then yellow, then red near clipping.
private struct LevelMeter: View {
    let level: Float
    private let segments = 24

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<segments, id: \.self) { index in
                let threshold = Float(index) / Float(segments)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(color(for: index))
                    .opacity(level > threshold ? 1 : 0.18)
            }
        }
        .frame(maxWidth: 160)
        .frame(height: 10)
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }

    private func color(for index: Int) -> Color {
        switch Double(index) / Double(segments) {
        case ..<0.65: .green
        case ..<0.85: .yellow
        default: .red
        }
    }
}

