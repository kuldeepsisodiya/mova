import Foundation
@preconcurrency import AVFoundation
import CoreMedia

/// PCM audio from either the microphone or captured app audio.
nonisolated struct AudioChunk: @unchecked Sendable {
    /// Not Sendable by declaration. Each buffer is produced once and handed off, never mutated afterwards.
    let buffer: AVAudioPCMBuffer
    /// 0…1 RMS level, for the waveform and silence detection.
    let level: Float
}

nonisolated enum AudioLevel {
    static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        let count = Int(buffer.frameLength)
        for i in 0..<count { sum += channel[i] * channel[i] }
        let rms = sqrt(sum / Float(count))
        // Map roughly -60 dB…0 dB onto 0…1.
        let db = 20 * log10(max(rms, 1e-7))
        return max(0, min(1, (db + 60) / 60))
    }
}

/// Tracks silence so a sentence can be finalized when the speaker pauses.
nonisolated struct SilenceDetector: Sendable {
    var threshold: Float = 0.12
    var requiredSilence: TimeInterval = 0.8
    private var silentSince: Date?
    private var spokeSinceLastPause = false

    /// Returns true once per pause, after speech.
    mutating func update(level: Float, at now: Date = .now) -> Bool {
        if level >= threshold {
            silentSince = nil
            spokeSinceLastPause = true
            return false
        }
        if silentSince == nil { silentSince = now }
        if spokeSinceLastPause, let since = silentSince, now.timeIntervalSince(since) >= requiredSilence {
            spokeSinceLastPause = false
            return true
        }
        return false
    }
}

/// Microphone capture. Used only when the user explicitly chooses microphone translation.
nonisolated final class MicrophoneCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var continuation: AsyncStream<AudioChunk>.Continuation?

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() throws -> AsyncStream<AudioChunk> {
        let session = AVAudioSession.sharedInstance()
        // .playAndRecord lets translated speech play while listening; voiceChat-style echo
        // cancellation reduces how much of Mova's own voice is picked up again.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let (stream, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(32))
        self.continuation = continuation
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            continuation.yield(AudioChunk(buffer: buffer, level: AudioLevel.rms(buffer)))
        }
        engine.prepare()
        try engine.start()
        continuation.onTermination = { [weak self] _ in self?.stop() }
        return stream
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        continuation?.finish()
        continuation = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

nonisolated enum SampleBufferAudio {
    /// Converts a captured CMSampleBuffer (ScreenCaptureKit / ReplayKit) to PCM.
    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sampleBuffer.formatDescription,
              let asbd = description.audioStreamBasicDescription else { return nil }
        var streamDescription = asbd
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else { return nil }
        let frames = AVAudioFrameCount(sampleBuffer.numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                  into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
