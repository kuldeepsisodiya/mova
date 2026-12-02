import Foundation
@preconcurrency import AVFoundation
import Speech

/// A transcription update. Volatile results share an `utteranceID` until they are finalized.
nonisolated struct TranscriptUpdate: Sendable, Equatable {
    var utteranceID: UUID
    var text: String
    var isFinal: Bool
}

nonisolated enum SpeechServiceError: LocalizedError {
    case notAuthorized
    case localeUnsupported(String)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .notAuthorized: "Allow speech recognition for Mova in Settings."
        case .localeUnsupported(let name): "Speech recognition isn't available for \(name) on this iPhone."
        case .unavailable: "Speech recognition isn't available right now."
        }
    }
}

protocol SpeechRecognizing: Sendable {
    func transcribe(_ audio: AsyncStream<AudioChunk>, locale: Locale) -> AsyncThrowingStream<TranscriptUpdate, Error>
}

/// Picks SpeechAnalyzer when the device supports it, otherwise SFSpeechRecognizer.
nonisolated struct SpeechRecognitionService: SpeechRecognizing {
    static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    func transcribe(_ audio: AsyncStream<AudioChunk>, locale: Locale) -> AsyncThrowingStream<TranscriptUpdate, Error> {
        if SpeechTranscriber.isAvailable {
            return AnalyzerTranscriber().transcribe(audio, locale: locale)
        }
        return LegacyTranscriber().transcribe(audio, locale: locale)
    }
}

/// iOS 26+ SpeechAnalyzer pipeline with volatile (partial) and final results.
nonisolated struct AnalyzerTranscriber: SpeechRecognizing {
    func transcribe(_ audio: AsyncStream<AudioChunk>, locale: Locale) -> AsyncThrowingStream<TranscriptUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                        throw SpeechServiceError.localeUnsupported(locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                    }
                    let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                                        reportingOptions: [.volatileResults, .fastResults],
                                                        attributeOptions: [])
                    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                        try await request.downloadAndInstall()
                    }
                    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                        throw SpeechServiceError.unavailable
                    }
                    let (inputs, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
                    let analyzer = SpeechAnalyzer(modules: [transcriber])

                    let feeder = Task {
                        var converter: AVAudioConverter?
                        for await chunk in audio {
                            if chunk.buffer.format != format {
                                if converter == nil || converter?.inputFormat != chunk.buffer.format {
                                    converter = AVAudioConverter(from: chunk.buffer.format, to: format)
                                }
                                guard let converter, let converted = AudioConversion.convert(chunk.buffer, with: converter, to: format) else { continue }
                                inputContinuation.yield(AnalyzerInput(buffer: converted))
                            } else {
                                inputContinuation.yield(AnalyzerInput(buffer: chunk.buffer))
                            }
                        }
                        inputContinuation.finish()
                    }

                    try await analyzer.start(inputSequence: inputs)

                    var utterance = UUID()
                    for try await result in transcriber.results {
                        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        continuation.yield(TranscriptUpdate(utteranceID: utterance, text: text, isFinal: result.isFinal))
                        if result.isFinal { utterance = UUID() }
                    }
                    feeder.cancel()
                    try? await analyzer.finalizeAndFinishThroughEndOfInput()
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// SFSpeechRecognizer fallback. Prefers on-device recognition and restarts
/// the request when it finalizes, so long sessions keep going.
nonisolated struct LegacyTranscriber: SpeechRecognizing {
    func transcribe(_ audio: AsyncStream<AudioChunk>, locale: Locale) -> AsyncThrowingStream<TranscriptUpdate, Error> {
        AsyncThrowingStream { continuation in
            guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
                continuation.finish(throwing: SpeechServiceError.localeUnsupported(locale.identifier))
                return
            }
            let state = LegacyState(recognizer: recognizer, continuation: continuation)
            let task = Task {
                state.begin()
                for await chunk in audio { state.append(chunk.buffer) }
                state.end()
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel(); state.end() }
        }
    }

    private final class LegacyState: @unchecked Sendable {
        let recognizer: SFSpeechRecognizer
        let continuation: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        private var task: SFSpeechRecognitionTask?
        private var utterance = UUID()

        init(recognizer: SFSpeechRecognizer, continuation: AsyncThrowingStream<TranscriptUpdate, Error>.Continuation) {
            self.recognizer = recognizer
            self.continuation = continuation
        }

        func begin() {
            lock.lock(); defer { lock.unlock() }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request
            let id = UUID()
            utterance = id
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if !text.isEmpty {
                        self.continuation.yield(TranscriptUpdate(utteranceID: id, text: text, isFinal: result.isFinal))
                    }
                    if result.isFinal { self.restart() }
                } else if error != nil {
                    self.restart()
                }
            }
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); let request = self.request; lock.unlock()
            request?.append(buffer)
        }

        private func restart() {
            lock.lock()
            request?.endAudio(); task?.cancel()
            request = nil; task = nil
            lock.unlock()
            begin()
        }

        func end() {
            lock.lock(); defer { lock.unlock() }
            request?.endAudio()
            task?.cancel()
            request = nil; task = nil
        }
    }
}

nonisolated enum AudioConversion {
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
}
