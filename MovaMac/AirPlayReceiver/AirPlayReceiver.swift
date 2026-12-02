import AVFoundation
import AudioToolbox
import CoreMedia
import VideoToolbox

/// Mova's own AirPlay receiver, built on UxPlay's receiver library (Vendor/UxPlay, GPL-3.0).
///
/// It shows up on the iPhone under Screen Mirroring with its own name, separate from this
/// Mac's built-in AirPlay Receiver, the way MirrorAct does. The iPhone sends H.264 video and
/// AAC-ELD sound. Mova decodes both itself: VideoToolbox for the picture, AudioToolbox for the
/// sound, played as soon as each piece arrives so they stay together.
nonisolated final class AirPlayReceiver: @unchecked Sendable {
    enum Event: Sendable {
        case client(name: String)
        case connected
        /// The first picture of a mirroring session arrived.
        case mirroring
        case disconnected
    }

    nonisolated enum ReceiverError: LocalizedError {
        case failed(Int32)
        var errorDescription: String? {
            switch self {
            case .failed(let code):
                "Mova couldn't start its AirPlay receiver (error \(code)). Check that Wi-Fi is on, then try again."
            }
        }
    }

    static let defaultName: String = {
        let host = Host.current().localizedName ?? "Mac"
        return "Mova (\(host))"
    }()

    /// The name the iPhone shows under Screen Mirroring.
    static var storedName: String {
        get {
            let name = UserDefaults.standard.string(forKey: "mac.airplay.name")?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.isEmpty ? defaultName : name
        }
        set { UserDefaults.standard.set(newValue, forKey: "mac.airplay.name") }
    }

    /// A stable, locally administered hardware address, so the iPhone keeps recognising Mova.
    static var hardwareAddress: String {
        if let stored = UserDefaults.standard.string(forKey: "mac.airplay.hwaddr") { return stored }
        var bytes = (0..<6).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = (bytes[0] & ~0x01) | 0x02
        let address = bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
        UserDefaults.standard.set(address, forKey: "mac.airplay.hwaddr")
        return address
    }

    static var keyFile: String {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mova", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("airplay-key.pem").path
    }

    static let shared = AirPlayReceiver()

    let displayLayer = AVSampleBufferDisplayLayer()
    let audio = AirPlayAudioPlayer()
    private let lock = NSLock()
    private let videoQueue = DispatchQueue(label: "app.mova.mac.airplay.video", qos: .userInteractive)
    private var running = false
    private var name = ""
    private var onEvent: (@Sendable (Event) -> Void)?

    // Reading
    private var throttle = FrameThrottle(framesPerSecond: 4)
    private var busy = false
    private var handler: (@Sendable (CGImage) async -> Void)?

    // Video decoding (videoQueue only)
    private var sps: Data?
    private var pps: Data?
    private var format: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?
    private var announced = false
    private var openConnections = 0

    private init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = .black
    }

    var isRunning: Bool { lock.withLock { running } }
    var currentName: String { lock.withLock { name } }

    func setEventHandler(_ handler: @escaping @Sendable (Event) -> Void) {
        lock.withLock { onEvent = handler }
    }

    /// Starts advertising. Restarting with a new name is how the name is changed.
    func start(name: String) throws {
        stop()
        var callbacks = mova_airplay_callbacks()
        callbacks.context = Unmanaged.passUnretained(self).toOpaque()
        callbacks.video = { context, data, length, h265, _ in
            guard let context, let data, length > 0, !h265 else { return }
            let receiver = Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue()
            let copy = Data(bytes: data, count: Int(length))
            receiver.videoQueue.async { receiver.decode(annexB: copy) }
        }
        callbacks.audio = { context, data, length, ct, _ in
            guard let context, let data, length > 0 else { return }
            let receiver = Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue()
            receiver.audio.play(Data(bytes: data, count: Int(length)), type: ct)
        }
        callbacks.audio_format = { context, ct, samplesPerFrame in
            guard let context else { return }
            Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue().audio.configure(type: ct, samplesPerFrame: Int(samplesPerFrame))
        }
        callbacks.volume = { context, db in
            guard let context else { return }
            Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue().audio.setSenderVolume(db: db)
        }
        callbacks.client = { context, name, _ in
            guard let context else { return }
            let receiver = Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue()
            let client = name.map { String(cString: $0) } ?? ""
            receiver.emit(.client(name: client))
        }
        callbacks.connected = { context in
            guard let context else { return }
            let receiver = Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue()
            receiver.lock.withLock { receiver.openConnections += 1 }
            receiver.emit(.connected)
        }
        callbacks.disconnected = { context in
            guard let context else { return }
            let receiver = Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue()
            let remaining = receiver.lock.withLock {
                receiver.openConnections = max(0, receiver.openConnections - 1)
                return receiver.openConnections
            }
            if remaining == 0 { receiver.sessionEnded() }
        }
        callbacks.reset = { context in
            guard let context else { return }
            let receiver = Unmanaged<AirPlayReceiver>.fromOpaque(context).takeUnretainedValue()
            receiver.lock.withLock { receiver.openConnections = 0 }
            receiver.sessionEnded()
        }
        callbacks.log = { _, level, message in
            #if DEBUG
            if let message, level <= 6 { print("[AirPlay] \(String(cString: message))") }
            #endif
        }
        // The iPhone sends its screen at up to this size, keeping its own aspect ratio.
        let code = mova_airplay_start(name, Self.hardwareAddress, Self.keyFile, 1920, 1080, 60, callbacks)
        guard code == 0 else { throw ReceiverError.failed(code) }
        lock.withLock {
            running = true
            self.name = name
        }
    }

    func stop() {
        guard lock.withLock({ running }) else { return }
        mova_airplay_stop()
        lock.withLock { running = false; openConnections = 0 }
        videoQueue.sync { resetVideo() }
        audio.reset()
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// Frames go to `onFrame`, at most `framesPerSecond` and one at a time, until `stopReading()`.
    func startReading(framesPerSecond: Double, onFrame: @escaping @Sendable (CGImage) async -> Void) {
        lock.withLock {
            handler = onFrame
            throttle = FrameThrottle(framesPerSecond: framesPerSecond)
            busy = false
        }
    }

    func stopReading() {
        lock.withLock { handler = nil }
    }

    /// The iPhone stopped mirroring: forget its stream so the next one starts clean.
    private func sessionEnded() {
        videoQueue.async { self.resetVideo() }
        audio.reset()
        emit(.disconnected)
    }

    private func emit(_ event: Event) {
        let onEvent = lock.withLock { self.onEvent }
        onEvent?(event)
    }

    // MARK: Video

    private func resetVideo() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        format = nil
        sps = nil
        pps = nil
        announced = false
    }

    /// One access unit in Annex-B form: NAL units separated by 00 00 00 01 start codes.
    private func decode(annexB data: Data) {
        var slices: [Data] = []
        var newSPS: Data?
        var newPPS: Data?
        for nal in Self.nalUnits(in: data) where !nal.isEmpty {
            switch nal[nal.startIndex] & 0x1F {
            case 7: newSPS = nal
            case 8: newPPS = nal
            case 9: break // access unit delimiter
            default: slices.append(nal)
            }
        }
        if let newSPS, let newPPS, newSPS != sps || newPPS != pps {
            sps = newSPS
            pps = newPPS
            makeDecoder()
        }
        guard !slices.isEmpty, let format, let decoder else { return }

        // AVCC: each NAL unit prefixed with its 4-byte big-endian length.
        var avcc = Data(capacity: slices.reduce(0) { $0 + $1.count + 4 })
        for slice in slices {
            var length = UInt32(slice.count).bigEndian
            withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
            avcc.append(slice)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block else { return }
        _ = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count) }
        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
            guard status == noErr, let image, let self else { return }
            self.show(image)
        }
        if status == kVTInvalidSessionErr { makeDecoder() }
    }

    private func makeDecoder() {
        guard let sps, let pps else { return }
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        var description: CMVideoFormatDescription?
        let made = sps.withUnsafeBytes { spsBytes in
            pps.withUnsafeBytes { ppsBytes in
                let pointers = [spsBytes.bindMemory(to: UInt8.self).baseAddress!, ppsBytes.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                                                                           parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                           nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
        }
        guard made == noErr, let description else { return }
        format = description
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var session: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: description, decoderSpecification: nil,
                                     imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
                                     decompressionSessionOut: &session)
        if let session {
            VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        }
        decoder = session
    }

    private func show(_ image: CVImageBuffer) {
        if !announced {
            announced = true
            emit(.mirroring)
        }
        if let sample = PictureFrames.sampleBuffer(from: image) {
            let renderer = displayLayer.sampleBufferRenderer
            if renderer.status == .failed { renderer.flush() }
            if !FeedMirror.shared.enqueue(sample) { renderer.enqueue(sample) }
        }
        let handler: (@Sendable (CGImage) async -> Void)? = lock.withLock {
            guard let handler, !busy, throttle.shouldAccept() else { return nil }
            busy = true
            return handler
        }
        guard let handler else { return }
        var cgImage: CGImage?
        VTCreateCGImageFromCVPixelBuffer(image, options: nil, imageOut: &cgImage)
        guard let cgImage else {
            lock.withLock { busy = false }
            return
        }
        Task { [self] in
            await handler(cgImage)
            lock.withLock { busy = false }
        }
    }

    /// Splits Annex-B data on 3- and 4-byte start codes.
    static func nalUnits(in data: Data) -> [Data] {
        var units: [Data] = []
        let bytes = [UInt8](data)
        var i = 0
        var start: Int?
        while i + 2 < bytes.count {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if let start {
                    var end = i
                    if end > start, bytes[end - 1] == 0 { end -= 1 }
                    units.append(Data(bytes[start..<end]))
                }
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if let start, start < bytes.count { units.append(Data(bytes[start...])) }
        return units
    }
}

/// Wraps a decoded picture so a display layer shows it the moment it's enqueued.
nonisolated enum PictureFrames {
    static func sampleBuffer(from image: CVImageBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return nil }
        PhoneScreenCapture.displayImmediately(sample)
        return sample
    }
}

/// Plays the iPhone's AirPlay sound as it arrives: AAC-ELD (screen mirroring), AAC-LC or ALAC
/// (music), decoded with AudioToolbox and played with almost no buffering, so it stays with
/// the picture.
nonisolated final class AirPlayAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.mova.mac.airplay.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let output = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var type: UInt8 = 0
    private var samplesPerFrame = 480
    private var queued = 0
    private var tap: (@Sendable (AVAudioPCMBuffer) -> Void)?

    /// The decoded sound, for speech translation.
    func setTap(_ tap: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        queue.async { self.tap = tap }
    }
    private var userVolume: Float = 1
    private var senderVolume: Float = 1
    /// More than this much sound waiting means it's falling behind the picture: drop, don't queue.
    private static let maxQueuedSeconds = 0.25

    init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: output)
    }

    var volume: Float {
        get { queue.sync { userVolume } }
        set { queue.async { self.userVolume = newValue; self.applyVolume() } }
    }

    func setSenderVolume(db: Float) {
        // AirPlay sends -144 for mute, otherwise -30…0 dB on a flat scale.
        let fraction: Float = db <= -30 ? 0 : min(1, (db + 30) / 30)
        queue.async { self.senderVolume = fraction; self.applyVolume() }
    }

    private func applyVolume() { player.volume = userVolume * senderVolume }

    func configure(type: UInt8, samplesPerFrame: Int) {
        queue.async { self.setUp(type: type, samplesPerFrame: samplesPerFrame) }
    }

    func reset() {
        queue.async {
            self.player.stop()
            self.converter = nil
            self.inputFormat = nil
            self.type = 0
            self.queued = 0
        }
    }

    func play(_ packet: Data, type: UInt8) {
        queue.async {
            if self.converter == nil || self.type != type {
                self.setUp(type: type, samplesPerFrame: type == 2 ? 352 : type == 4 ? 1024 : 480)
            }
            self.decode(packet)
        }
    }

    private func setUp(type: UInt8, samplesPerFrame: Int) {
        let formatID: AudioFormatID
        let cookie: [UInt8]
        switch type {
        case 2:
            formatID = kAudioFormatAppleLossless
            // The ALAC "magic cookie" iOS's AirPlay uses: 352 frames, 16-bit, stereo, 44.1 kHz.
            cookie = [0x00, 0x00, 0x00, 0x24, 0x61, 0x6c, 0x61, 0x63, 0x00, 0x00, 0x00, 0x00,
                      0x00, 0x00, 0x01, 0x60, 0x00, 0x10, 0x28, 0x0a, 0x0e, 0x02, 0x00, 0xff,
                      0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xac, 0x44]
        case 4:
            formatID = kAudioFormatMPEG4AAC
            cookie = [0x12, 0x10]
        default:
            formatID = kAudioFormatMPEG4AAC_ELD
            cookie = [0xf8, 0xe8, 0x50, 0x00]
        }
        var description = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: formatID, mFormatFlags: 0,
                                                      mBytesPerPacket: 0, mFramesPerPacket: UInt32(samplesPerFrame),
                                                      mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        if type == 2 { description.mFormatFlags = 1 } // 16-bit source data
        guard let input = AVAudioFormat(streamDescription: &description) else { return }
        input.magicCookie = Data(cookie)
        guard let converter = AVAudioConverter(from: input, to: output) else { return }
        self.converter = converter
        self.inputFormat = input
        self.type = type
        self.samplesPerFrame = samplesPerFrame
        if !engine.isRunning { try? engine.start() }
        if !player.isPlaying { player.play() }
        applyVolume()
    }

    private func decode(_ packet: Data) {
        guard let converter, let inputFormat else { return }
        if Double(queued) / output.sampleRate > Self.maxQueuedSeconds { return }
        let compressed = AVAudioCompressedBuffer(format: inputFormat, packetCapacity: 1, maximumPacketSize: packet.count)
        packet.withUnsafeBytes { compressed.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
        compressed.byteLength = UInt32(packet.count)
        compressed.packetCount = 1
        compressed.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                              mDataByteSize: UInt32(packet.count))
        guard let pcm = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(max(samplesPerFrame, 1024))) else { return }
        var given = false
        var error: NSError?
        let status = converter.convert(to: pcm, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return compressed
        }
        guard status != .error, pcm.frameLength > 0 else { return }
        if !engine.isRunning { try? engine.start() }
        if !player.isPlaying { player.play() }
        tap?(pcm)
        let frames = Int(pcm.frameLength)
        queued += frames
        player.scheduleBuffer(pcm) { [weak self] in
            guard let self else { return }
            self.queue.async { self.queued = max(0, self.queued - frames) }
        }
    }
}
