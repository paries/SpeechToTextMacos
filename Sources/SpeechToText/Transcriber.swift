import AppKit
import AVFoundation
import Foundation
import Observation
import Speech

/// Streams microphone audio into Apple's SpeechAnalyzer and publishes the transcript.
@MainActor
@Observable
final class Transcriber {
    enum State: Equatable {
        case idle
        case preparing(String)
        case listening
        case stopping
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Text the analyzer has committed to.
    private(set) var finalizedText = ""
    /// In-progress guess for the current phrase; replaced as more audio arrives.
    private(set) var volatileText = ""
    /// Microphone input level, 0…1, for the meter.
    private(set) var level: Float = 0
    /// Words masked out of everything the transcript shows; read from disk at launch.
    private(set) var wordFilter = WordFilter.load()

    /// Core Audio UID of the chosen microphone; nil means the system default input.
    var inputDeviceUID: String? = UserDefaults.standard.string(forKey: "inputDeviceUID") {
        didSet {
            guard inputDeviceUID != oldValue else { return }
            UserDefaults.standard.set(inputDeviceUID, forKey: "inputDeviceUID")
            if state == .listening { restartCapture() }
        }
    }

    var isRunning: Bool {
        switch state {
        case .preparing, .listening, .stopping: true
        default: false
        }
    }

    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzerFormat: AVAudioFormat?
    private let audio = AudioCapture()
    /// Fires after a stretch of silence to add a blank line, so separate bursts of speech read as paragraphs.
    private var pauseBreakTask: Task<Void, Never>?
    /// True right after a pause break, so the next phrase doesn't start with a stray leading space.
    private var atParagraphStart = false
    /// Line breaks asked for while a phrase was still being recognized; added once that phrase is committed.
    private var pendingLineBreaks = 0
    private static let pauseBreakDelay: Duration = .seconds(120)

    func toggle() {
        if isRunning {
            Task { await stop() }
        } else {
            Task { await start() }
        }
    }

    /// Re-reads the filter list, e.g. after the user edits it. Already-shown text is left as is.
    func reloadWordFilter() {
        wordFilter = WordFilter.load()
    }

    func copyToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(finalizedText + volatileText, forType: .string)
    }

    func clear() {
        finalizedText = ""
        volatileText = ""
        atParagraphStart = false
        pendingLineBreaks = 0
        pauseBreakTask?.cancel()
    }

    func start() async {
        guard !isRunning else { return }
        do {
            state = .preparing("Requesting microphone access…")
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                state = .failed("Microphone access denied. Enable it in System Settings › Privacy & Security › Microphone.")
                return
            }

            guard SpeechTranscriber.isAvailable else {
                state = .failed("Speech transcription is not available on this Mac.")
                return
            }

            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
                ?? Locale(identifier: "en-US")
            let transcriber = SpeechTranscriber(
                locale: locale,
                transcriptionOptions: [],
                // fastResults trades a little accuracy for low-latency volatile updates while speaking.
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )

            state = .preparing("Checking speech model for \(locale.identifier)…")
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                state = .preparing("Downloading speech model for \(locale.identifier)…")
                try await request.downloadAndInstall()
            }

            let analyzer = SpeechAnalyzer(modules: [transcriber])
            guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                state = .failed("No compatible audio format for speech analysis.")
                return
            }
            try await analyzer.prepareToAnalyze(in: analyzerFormat)

            let (inputStream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            self.analyzer = analyzer
            self.inputContinuation = continuation
            self.analyzerFormat = analyzerFormat

            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self else { return }
                        var text = self.wordFilter.apply(to: String(result.text.characters))
                        if self.atParagraphStart {
                            text = String(text.drop(while: \.isWhitespace))
                        }
                        if result.isFinal {
                            self.finalizedText += text
                            self.volatileText = ""
                            if !text.isEmpty { self.atParagraphStart = false }
                            self.flushPendingLineBreaks()
                        } else {
                            self.volatileText = text
                        }
                        self.schedulePauseBreak()
                    }
                } catch {
                    self?.state = .failed("Transcription error: \(error.localizedDescription)")
                }
            }

            try await analyzer.start(inputSequence: inputStream)
            try startCapture()
            state = .listening
        } catch {
            await teardown()
            state = .failed(error.localizedDescription)
        }
    }

    func stop() async {
        guard isRunning else { return }
        state = .stopping
        pauseBreakTask?.cancel()
        audio.stop()
        level = 0
        inputContinuation?.finish()
        inputContinuation = nil
        do {
            try await analyzer?.finalizeAndFinishThroughEndOfInput()
        } catch {
            await analyzer?.cancelAndFinishNow()
        }
        // The results sequence ends once the analyzer finishes.
        await resultsTask?.value
        resultsTask = nil
        analyzer = nil
        if !volatileText.isEmpty {
            finalizedText += volatileText
            volatileText = ""
        }
        flushPendingLineBreaks()
        state = .idle
    }

    /// Restarts the silence countdown; called whenever new text arrives.
    private func schedulePauseBreak() {
        pauseBreakTask?.cancel()
        pauseBreakTask = Task { [weak self] in
            try? await Task.sleep(for: Self.pauseBreakDelay)
            guard !Task.isCancelled else { return }
            self?.insertPauseBreak()
        }
    }

    private func insertPauseBreak() {
        guard state == .listening, volatileText.isEmpty else { return }
        startNewParagraph()
    }

    /// Ends the current text with a blank line so whatever comes next starts a new paragraph.
    /// Does nothing on an empty transcript or one that already ends with a blank line.
    func startNewParagraph() {
        guard !finalizedText.isEmpty, !finalizedText.hasSuffix("\n\n") else { return }
        while finalizedText.last?.isWhitespace == true { finalizedText.removeLast() }
        finalizedText += "\n\n"
        atParagraphStart = true
    }

    /// Adds `count` line breaks for visual separation; each call adds more. If a phrase is still
    /// being recognized, the breaks wait until that phrase is committed so they land after it.
    func insertLineBreak(count: Int = 1) {
        pendingLineBreaks += count
        if volatileText.isEmpty { flushPendingLineBreaks() }
    }

    private func flushPendingLineBreaks() {
        guard pendingLineBreaks > 0 else { return }
        while finalizedText.last == " " { finalizedText.removeLast() }
        finalizedText += String(repeating: "\n", count: pendingLineBreaks)
        pendingLineBreaks = 0
        atParagraphStart = true
    }

    private func startCapture() throws {
        guard let analyzerFormat, let inputContinuation else { return }
        let deviceID = inputDeviceUID.flatMap(AudioDevices.deviceID(forUID:))
        try audio.start(deviceID: deviceID, targetFormat: analyzerFormat, continuation: inputContinuation) { [weak self] level in
            Task { @MainActor in self?.level = level }
        }
    }

    /// Switches microphones mid-session; the analyzer keeps running on the same input stream.
    private func restartCapture() {
        audio.stop()
        do {
            try startCapture()
        } catch {
            state = .failed("Couldn't switch microphone: \(error.localizedDescription)")
            Task { await teardown() }
        }
    }

    private func teardown() async {
        pauseBreakTask?.cancel()
        audio.stop()
        level = 0
        analyzerFormat = nil
        inputContinuation?.finish()
        inputContinuation = nil
        await analyzer?.cancelAndFinishNow()
        analyzer = nil
        resultsTask?.cancel()
        resultsTask = nil
    }
}

/// Owns the AVAudioEngine. The tap runs on a realtime audio thread, so this lives outside the main actor.
private final class AudioCapture: @unchecked Sendable {
    private var engine: AVAudioEngine?

    func start(
        deviceID: AudioDeviceID?,
        targetFormat: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        // A fresh engine per session so the input format matches the selected device.
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let deviceID {
            try input.auAudioUnit.setDeviceID(deviceID)
        }
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw CaptureError.noInputDevice
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw CaptureError.unsupportedFormat
        }

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
            onLevel(Self.level(of: buffer))
            guard let converted = Self.convert(buffer, with: converter, to: targetFormat) else { return }
            continuation.yield(AnalyzerInput(buffer: converted))
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
    }

    func stop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }

    /// RMS of the first channel mapped from -60…0 dBFS onto 0…1.
    private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let rms = (sum / Float(count)).squareRoot()
        let db = 20 * log10(max(rms, 1e-7))
        return min(max((db + 60) / 60, 0), 1)
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    enum CaptureError: LocalizedError {
        case noInputDevice
        case unsupportedFormat

        var errorDescription: String? {
            switch self {
            case .noInputDevice: "No microphone input device was found."
            case .unsupportedFormat: "The microphone's audio format can't be converted for speech analysis."
            }
        }
    }
}
