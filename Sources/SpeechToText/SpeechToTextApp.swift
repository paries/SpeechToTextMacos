import AppKit
import SwiftUI

@main
struct SpeechToTextApp: App {
    @State private var transcriber: Transcriber
    @State private var remote: RemoteServer
    @AppStorage("showSettings") private var showSettings = true

    init() {
        let transcriber = Transcriber()
        _transcriber = State(initialValue: transcriber)
        _remote = State(initialValue: RemoteServer(transcriber: transcriber))
    }

    var body: some Scene {
        Window("Speech to Text", id: "main") {
            ContentView(transcriber: transcriber, remote: remote)
        }
        .defaultSize(width: 900, height: 560)
        // Shortcuts live in the menu bar so they keep working while the toolbar is hidden.
        .commands {
            CommandMenu("Transcript") {
                Button(transcriber.isRunning ? "Stop Listening" : "Start Listening") {
                    transcriber.toggle()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(transcriber.state == .stopping)

                Button("Copy Transcript") { transcriber.copyToPasteboard() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])

                Button("Clear Transcript") { transcriber.clear() }
                    .keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Button(showSettings ? "Hide Settings" : "Show Settings") {
                    showSettings.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)
            }
        }
    }
}
