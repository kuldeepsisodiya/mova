import Foundation
@preconcurrency import AVFoundation
import Speech
import Translation

/// What the iPhone is saying, as it says it.
nonisolated struct SpeechLine: Sendable, Equatable {
    var id: UUID
    var original: String
    var translated: String?
    var isFinal: Bool
}

nonisolated enum LiveSpeechError: LocalizedError {
    case unsupported(String)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unsupported(let name): "Speech recognition isn't available for \(name) on this Mac."
        case .unavailable: "Speech recognition isn't available right now."
        }
    }
}

/// Listens to the iPhone's sound and translates speech in it.
///
/// Audio comes from wherever the iPhone's sound already arrives (Mova's AirPlay receiver, or the
/// cable). Apple's on-device SpeechAnalyzer turns it into text, with quick partial results; the
/// partial line is translated about once a second so captions keep up with the speaker, and
/// the finished sentence is translated once more and kept. Nothing leaves the Mac.
nonisolated final class LiveSpeech: @unchecked Sendable {
    private let lock = NSLock()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var task: Task<Void, Never>?
    /// Bumped on every start, so a stopped run finishing late can't clear the new one's state.
    private var generation = 0
    private let translator = MacTranslator()
    /// Partial lines are translated at most this often.
    static let partialInterval: TimeInterval = 1.0

    var isRunning: Bool { lock.withLock { task != nil } }

    /// Starts listening in `language` and translating into `target`. Lines arrive on `onLine`;
    /// a problem (no model, unsupported language) on `onProblem`.
    func start(language: Locale.Language, target: Locale.Language,
               onLine: @escaping @Sendable (SpeechLine) async -> Void,
               onProblem: @escaping @Sendable (String) async -> Void,
               onEnded: @escaping @Sendable () async -> Void = {}) {
        stop()
        let ticket = lock.withLock { generation += 1; return generation }
        let task = Task { [self] in
            do {
                try await run(language: language, target: target, generation: ticket, onLine: onLine)
                // Recognition stopped by itself (not by stop()): let the owner start it again.
                if !Task.isCancelled, lock.withLock({ generation == ticket }) { await onEnded() }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { await onProblem(error.localizedDescription) }
            }
            lock.withLock {
                guard generation == ticket else { return }
                input = nil
                self.task = nil
            }
        }
        lock.withLock { self.task = task }
    }

    func stop() {
        let (task, input) = lock.withLock { () -> (Task<Void, Never>?, AsyncStream<AnalyzerInput>.Continuation?) in
            defer { self.task = nil; self.input = nil; converter = nil }
            return (self.task, self.input)
        }
        input?.finish()
        task?.cancel()
    }

    /// The iPhone's sound, in any PCM format. Called from audio threads.
    func feed(_ buffer: AVAudioPCMBuffer) {
        let (input, format) = lock.withLock { (self.input, self.format) }
        guard let input, let format else { return }
        if buffer.format == format {
            input.yield(AnalyzerInput(buffer: buffer))
            return
        }
        let converter: AVAudioConverter? = lock.withLock {
            if self.converter == nil || self.converter?.inputFormat != buffer.format {
                self.converter = AVAudioConverter(from: buffer.format, to: format)
            }
            return self.converter
        }
        guard let converter, let converted = Self.convert(buffer, with: converter, to: format) else { return }
        input.yield(AnalyzerInput(buffer: converted))
    }

    private func run(language: Locale.Language, target: Locale.Language, generation run: Int,
                     onLine: @escaping @Sendable (SpeechLine) async -> Void) async throws {
        let locale = Locale(identifier: language.maximalIdentifier)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw LiveSpeechError.unsupported(Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier)
        }
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw LiveSpeechError.unavailable
        }
        // A short buffer: if recognition falls behind, old sound is dropped, not queued.
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(48))
        let current = lock.withLock { () -> Bool in
            guard generation == run else { return false }
            self.format = format
            self.input = continuation
            self.converter = nil
            return true
        }
        guard current else { throw CancellationError() }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.start(inputSequence: inputs)

        let source = Locale.Language(identifier: supported.identifier)
        var line = UUID()
        var lastPartial = Date.distantPast
        var partialTask: Task<Void, Never>?
        var finalTask: Task<Void, Never>?
        let partialBusy = Flag()
        for try await result in transcriber.results {
            try Task.checkCancellation()
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let id = line
            // Speech in another language than the one listened for (English words heard while
            // listening for Chinese) isn't translated.
            guard LanguageFilter.matches(text, source: source, target: target) else {
                if result.isFinal {
                    partialTask?.cancel()
                    await onLine(SpeechLine(id: id, original: text, translated: nil, isFinal: true))
                    line = UUID()
                    lastPartial = .distantPast
                }
                continue
            }
            if result.isFinal {
                partialTask?.cancel()
                // Translated off this loop, so listening never waits for translation.
                let previous = finalTask
                let translator = translator
                finalTask = Task {
                    await previous?.value // keep sentences in order
                    let translated = try? await translator.translate(text, from: source, to: target)
                    await onLine(SpeechLine(id: id, original: text, translated: translated, isFinal: true))
                }
                line = UUID()
                lastPartial = .distantPast
            } else {
                await onLine(SpeechLine(id: id, original: text, translated: nil, isFinal: false))
                // Latest wins: one partial translation at a time, of the newest text.
                if Date().timeIntervalSince(lastPartial) >= Self.partialInterval, !partialBusy.value {
                    lastPartial = Date()
                    partialBusy.value = true
                    let translator = translator, busy = partialBusy
                    partialTask = Task {
                        defer { busy.value = false }
                        if let translated = try? await translator.translate(text, from: source, to: target), !Task.isCancelled {
                            await onLine(SpeechLine(id: id, original: text, translated: translated, isFinal: false))
                        }
                    }
                }
            }
        }
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
    }

    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    /// Copies a captured audio sample buffer into a PCM buffer.
    static func pcmBuffer(from sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sample.formatDescription else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                  into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}

nonisolated final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
