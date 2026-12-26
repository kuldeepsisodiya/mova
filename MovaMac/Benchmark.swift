import AppKit
import AVFoundation
import CoreImage

/// `-MovaBenchmark still|moving` plays a fake iPhone screen at 60 frames a second through the
/// same path as a real one, prints what Mova itself used as JSON, and quits. Run it before and
/// after a change that's meant to make Mova lighter; see `Packaging/benchmark.sh`.
@MainActor
enum Benchmark {
    nonisolated static let isRunning = ProcessInfo.processInfo.arguments.contains("-MovaBenchmark")
    static let warmUp = 4.0
    static let duration = 15.0

    static func runIfRequested(session: MacSession) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-MovaBenchmark"), index + 1 < arguments.count else { return false }
        let mode = arguments[index + 1]
        if mode == "feed" {
            let folder = UserDefaults.standard.string(forKey: "MovaPictures") ?? NSTemporaryDirectory()
            Task { await checkFeed(session, pictures: URL(fileURLWithPath: folder)) }
            return true
        }
        if mode == "screens" {
            let folder = UserDefaults.standard.string(forKey: "MovaPictures") ?? NSTemporaryDirectory()
            Task { await showScreens(session, from: URL(fileURLWithPath: folder)) }
            return true
        }
        if mode == "edges" {
            Task { await checkEdges(session) }
            return true
        }
        if mode == "words" {
            Task { await checkWords(session) }
            return true
        }
        if mode == "freeze" {
            Task { await checkFreeze(session) }
            return true
        }
        Task { @MainActor in
            await session.startBenchmark()
            let player = FakePhone(moving: mode == "moving") { session.capture.receive($0) }
            NSApp.activate()
            player.start()
            try? await Task.sleep(for: .seconds(warmUp))
            let before = Usage.now(), started = Date()
            try? await Task.sleep(for: .seconds(duration))
            let after = Usage.now(), elapsed = Date().timeIntervalSince(started)
            player.stop()
            let report: [String: Any] = [
                "mode": mode,
                "cpuPercent": ((after.cpu - before.cpu) / elapsed * 1000).rounded() / 10,
                "wakeupsPerSecond": (Double(after.wakeups - before.wakeups) / elapsed).rounded(),
                "energyMilliwatts": (Double(after.nanojoules - before.nanojoules) / elapsed / 1e6).rounded(),
                "footprintMB": (Double(after.footprint) / 1_048_576).rounded(),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) {
                print(String(decoding: data, as: UTF8.self))
                fflush(stdout)
            }
            exit(0)
        }
        return true
    }
}

/// `-MovaBenchmark freeze` checks that Freeze can be used again and again: after unfreezing,
/// after Stop while frozen, and after Hold while frozen. Prints one line per step and quits.
extension Benchmark {
    private static func checkFreeze(_ session: MacSession) async {
        let player = FakePhone(moving: false) { session.capture.receive($0) }
        player.start()
        var failures = 0
        func expect(_ step: String, _ condition: () -> Bool) async {
            let started = Date()
            while !condition(), Date().timeIntervalSince(started) < 6 { try? await Task.sleep(for: .milliseconds(50)) }
            let passed = condition()
            if !passed { failures += 1 }
            print(passed ? "ok  " : "FAIL", step, String(format: "%.1f s", Date().timeIntervalSince(started)))
        }
        await session.startBenchmark()
        await expect("Freeze available after Start") { session.canFreeze }
        for round in 1...3 {
            session.setFrozen(true)
            await expect("round \(round): frozen") { session.isFrozen }
            session.setFrozen(false)
            await expect("round \(round): unfrozen, Freeze available") { !session.isFrozen && session.canFreeze }
        }
        session.setFrozen(true)
        session.stop()
        await session.startBenchmark()
        await expect("Freeze available after Stop while frozen, then Start") { session.canFreeze }
        session.setFrozen(true)
        session.setHeld(true)
        session.setHeld(false)
        await expect("Freeze available after Hold while frozen, then Resume") { !session.isFrozen && session.canFreeze }
        print(failures == 0 ? "PASS" : "FAILED: \(failures)")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}

/// `-MovaBenchmark words` checks the glossary and the area on real text recognition and
/// translation (English to Spanish, which must be installed). Saved words aren't touched.
extension Benchmark {
    private static func checkWords(_ session: MacSession) async {
        var failures = 0
        func check(_ step: String, _ passed: Bool, _ detail: String = "") {
            if !passed { failures += 1 }
            print(passed ? "ok  " : "FAIL", step, detail)
        }
        func prepared(_ text: String, _ words: [(String, String)], _ target: String = "en") -> String {
            let glossary = Glossary()
            glossary.set(words.map { GlossaryEntry(original: $0.0, translation: $0.1, target: "en") })
            switch glossary.apply(to: text, target: Locale.Language(identifier: target)) {
            case .done(let text): return "=" + text
            case .translate(let text): return text
            }
        }
        check("whole text", prepared("原石!", [("原石", "Primogems")]) == "=Primogems")
        check("inside Chinese", prepared("获得原石 x3", [("原石", "Primogems")]) == "获得Primogems x3")
        check("not inside a word", prepared("planning with ann", [("Ann", "Anna")]) == "planning with Anna")
        check("next to Chinese", prepared("打败ann吧", [("Ann", "Anna")]) == "打败Anna吧")
        check("longest first", prepared("the Dragon King, a dragon", [("dragon", "Drake"), ("Dragon King", "Rex")]) == "the Rex, a Drake")
        check("replaced once", prepared("a b here", [("a", "b"), ("b", "c")]) == "b c here")
        check("symbols", prepared("get C++ (now)", [("C++", "Cpp")]) == "get Cpp (now)")
        check("same text, misread letter", SameText.matches("The shop opens again tomorrow", "The shop opens agaln tomorrow"))
        check("same text, other spacing", SameText.matches("Hello, world", "hello world"))
        check("different number", !SameText.matches("You have 12 new messages today", "You have 13 new messages today"))
        check("different short words", !SameText.matches("on", "off") && !SameText.matches("Yes", "Yet"))
        check("different sentences", !SameText.matches("The shop opens again tomorrow", "The shop closes again tomorrow"))
        check("other language untouched", prepared("获得原石 x3", [("原石", "Primogems")], "es") == "获得原石 x3")

        session.selectedDeviceID = CaptureDeviceOption.movaAirPlay.id
        session.chooseCable()
        session.refreshDevices()
        check("USB stays chosen", session.selectedDevice?.isAirPlay != true, session.selectedDevice?.name ?? "no iPhone plugged in")
        session.selectedDeviceID = CaptureDeviceOption.movaAirPlay.id
        session.refreshDevices()
        check("AirPlay stays chosen", session.selectedDevice?.isAirPlay == true)

        let player = FakePhone(moving: false) { session.capture.receive($0) }
        player.start()
        await session.startBenchmark()
        func wait(_ condition: () -> Bool) async -> Bool {
            let started = Date()
            while !condition(), Date().timeIntervalSince(started) < 15 { try? await Task.sleep(for: .milliseconds(50)) }
            return condition()
        }
        func done() -> [String] { session.overlays.compactMap(\.translated) }
        check("screen translated", await wait { done().count >= 10 }, "\(done().count) texts, first: \(done().first ?? "")")
        session.saveToGlossary(GlossaryEntry(original: "weather", translation: "Zorvex", target: session.targetCode))
        check("glossary used on screen", await wait { done().count >= 10 && done().allSatisfy { $0.contains("Zorvex") } },
              (done().filter { !$0.contains("Zorvex") }.first.map { "without it: \($0)" } ?? done().first ?? "") + " (\(done().count) texts)")
        session.removeFromGlossary(session.glossary[0])
        check("removed again", await wait { done().count >= 10 && !done().contains { $0.contains("Zorvex") } }, done().first ?? "")

        // Reading the same screen from scratch must not list anything twice.
        check("every line listed once", await wait { session.history.count >= 14 })
        let lines = session.history.count
        session.translatesScreenAgain()
        try? await Task.sleep(for: .seconds(6))
        check("same screen again adds no lines", session.history.count == lines && Set(session.history.map(\.original)).count == lines,
              "\(lines) then \(session.history.count)")

        let whole = session.latency ?? 0
        let area = TextBox(x: 0, y: 0.25, width: 1, height: 0.25)
        session.setArea(area)
        check("only the area is read", await wait { !session.overlays.isEmpty && session.overlays.count <= 5 }, "\(session.overlays.count) texts")
        check("positions fit the screen", session.overlays.allSatisfy { $0.box.y >= 0.24 && $0.box.y + $0.box.height <= 0.51 },
              String(format: "read in %.0f ms, whole screen %.0f ms", (session.latency ?? 0) * 1000, whole * 1000))
        session.setArea(nil)
        check("whole screen again", await wait { session.overlays.count >= 10 }, "\(session.overlays.count) texts")
        print(failures == 0 ? "PASS" : "FAILED: \(failures)")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}

/// `-MovaBenchmark screens -MovaPictures <folder>` shows the folder's pictures as if they were an
/// iPhone's screen, 6 seconds each, and really reads and translates them. For the README's recording.
extension Benchmark {
    private static func showScreens(_ session: MacSession, from folder: URL) async {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        session.showsOverlay = true
        await session.startBenchmark()
        for file in files {
            guard let picture = CIImage(contentsOf: file) else { continue }
            var buffer: CVPixelBuffer?
            let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
            CVPixelBufferCreate(nil, Int(picture.extent.width) & ~1, Int(picture.extent.height) & ~1,
                                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer)
            guard let buffer else { continue }
            CIContext().render(picture, to: buffer)
            if let sample = PictureFrames.sampleBuffer(from: buffer) { session.capture.receive(sample) }
            print("SHOWING", file.lastPathComponent)
            fflush(stdout)
            try? await Task.sleep(for: .seconds(6))
        }
        exit(0)
    }
}

/// `-MovaBenchmark edges` checks moments that are easy to get wrong: a screen that changes once and
/// then stays still, glossary changes on a frozen picture, and what OBS shows after Stop.
extension Benchmark {
    private static func checkEdges(_ session: MacSession) async {
        var failures = 0
        func check(_ step: String, _ passed: Bool, _ detail: String = "") {
            if !passed { failures += 1 }
            print(passed ? "ok  " : "FAIL", step, detail)
        }
        func wait(_ seconds: Double = 8, _ condition: () -> Bool) async -> Bool {
            let started = Date()
            while !condition(), Date().timeIntervalSince(started) < seconds { try? await Task.sleep(for: .milliseconds(50)) }
            return condition()
        }
        func send(_ page: CVPixelBuffer) {
            if let sample = PictureFrames.sampleBuffer(from: page) { session.capture.receive(sample) }
        }
        func shows(_ word: String) -> Bool { session.overlays.count >= 10 && session.overlays.allSatisfy { $0.original.contains(word) } }
        guard let weather = FakePhone.page(0, about: "weather"), let traffic = FakePhone.page(0, about: "traffic") else { exit(2) }

        await session.startBenchmark()
        send(weather)
        check("first screen read", await wait { shows("weather") })
        // Two pictures close together, then none: iPhones only send a picture when something changes.
        send(weather)
        try? await Task.sleep(for: .milliseconds(60))
        send(traffic)
        check("the last picture before a still screen is read", await wait { shows("traffic") })

        let asked = Date()
        check("translated", await wait(25) { session.overlays.allSatisfy { $0.translated != nil } },
              String(format: "%.1f s, ", Date().timeIntervalSince(asked))
              + "waiting for \(session.overlays.filter { $0.translated == nil }.map(\.original))")
        check("none counted as waiting", session.pendingTranslations == 0, "\(session.pendingTranslations)")
        check("OBS has the translations", await wait(2) { session.obs.shownOverlays >= 10 }, "\(session.obs.shownOverlays)")
        session.setFrozen(true)
        session.saveToGlossary(GlossaryEntry(original: "traffic", translation: "Zorvex", target: session.targetCode))
        check("glossary change shows on a frozen picture",
              await wait(25) { session.overlays.count >= 10 && session.overlays.allSatisfy { $0.translated?.contains("Zorvex") == true } },
              session.overlays.first?.translated ?? "")
        session.setFrozen(false)
        session.stop()
        try? await Task.sleep(for: .milliseconds(300))
        check("OBS is cleared after Stop", session.obs.shownOverlays == 0, "\(session.obs.shownOverlays) left")
        let lines = session.history.count
        send(weather)
        try? await Task.sleep(for: .seconds(2))
        check("nothing is added after Stop", session.history.count == lines, "\(lines) then \(session.history.count)")
        print(failures == 0 ? "PASS" : "FAILED: \(failures)")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}

/// `-MovaBenchmark feed -MovaPictures <folder>` checks the Mova Feed as OBS sees it, combined and separate, with
/// the main window open, moved, minimized and closed. Saves pictures of Mova's own windows only.
extension Benchmark {
    private static func checkFeed(_ session: MacSession, pictures: URL) async {
        var failures = 0
        func check(_ step: String, _ passed: Bool, _ detail: String = "") {
            if !passed { failures += 1 }
            print(passed ? "ok  " : "FAIL", step, detail)
        }
        func settle(_ seconds: Double = 1) async { try? await Task.sleep(for: .seconds(seconds)) }
        func capture(_ step: String) async {
            let report = await FeedSelfTest.check()
            check(step, report["listed"] as? Bool == true && (report["framesIn3s"] as? Int ?? 0) > 30,
                  "\(report["framesIn3s"] ?? 0) frames, \(report["frame"] ?? report["error"] ?? "not listed")")
        }
        guard let main = NSApp.windows.first(where: { $0.title == "Mova" }),
              let feed = NSApp.windows.first(where: { $0.title == FeedWindowController.title }) else { exit(2) }
        let original = main.frame // macOS remembers the window's place, so put it back at the end
        main.setFrame(CGRect(x: 380, y: 140, width: 1054, height: 760), display: true)
        let player = FakePhone(moving: true) { session.capture.receive($0) }
        player.start()
        await session.startBenchmark()
        await settle(2)
        guard main.isOnActiveSpace else {
            print("SKIPPED the rest: Mova's window isn't on this Space")
            fflush(stdout)
            exit(3)
        }
        // The feed is off-screen at the preview's size, and never moves with the main window.
        func matches() -> Bool {
            let preview = FeedWindowController.shared.anchor?.bounds.size ?? .zero
            return preview.width > 1 && feed.frame.size == preview && !NSScreen.screens.contains { $0.frame.intersects(feed.frame) }
        }

        check("combined: feed matches the preview, off-screen", matches(), "\(feed.frame)")
        check("main window draws its own picture", main.isOpaque || main.backgroundColor != .clear)
        await capture("combined: OBS gets frames")
        await FeedSelfTest.picture(of: [main], to: pictures.appendingPathComponent("combined.png"))
        await FeedSelfTest.picture(of: [feed], to: pictures.appendingPathComponent("combined-feed.png"))
        // Dragged in small steps: the preview must stay in the same place inside the window, and the feed must not move.
        let resting = feed.frame, start = main.frame.origin
        let place = FeedWindowController.shared.anchor.map { $0.convert($0.bounds, to: nil) }
        var steady = true
        for step in 1...60 {
            main.setFrameOrigin(CGPoint(x: start.x + CGFloat(step), y: start.y - CGFloat(step) / 2))
            try? await Task.sleep(for: .milliseconds(16))
            if feed.frame != resting || FeedWindowController.shared.anchor.map({ $0.convert($0.bounds, to: nil) }) != place { steady = false }
            if step == 30 { await FeedSelfTest.picture(of: [main], to: pictures.appendingPathComponent("dragging.png")) }
        }
        check("dragging: preview and feed stay steady", steady)
        let before = feed.frame.size
        main.setContentSize(CGSize(width: main.frame.width, height: main.frame.height - 100))
        await settle()
        check("combined: follows a resize", matches() && feed.frame.height < before.height, "\(before) to \(feed.frame.size)")
        session.setArea(TextBox(x: 0.1, y: 0.3, width: 0.8, height: 0.3))
        await settle(0.5)
        await FeedSelfTest.picture(of: [main], to: pictures.appendingPathComponent("area.png"))
        await FeedSelfTest.picture(of: [feed], to: pictures.appendingPathComponent("area-feed.png"))

        let size = feed.frame.size
        main.miniaturize(nil)
        await settle(1.5)
        check("minimized: feed kept, same size", !main.frame.intersects(feed.frame) && feed.isVisible && feed.frame.size == size && main.isMiniaturized)
        await capture("minimized: OBS gets frames")
        main.deminiaturize(nil)
        await settle(1.5)
        check("restored: feed matches again", matches())

        session.feedCombined = false
        await settle()
        check("separate: feed is off-screen, iPhone size", !main.frame.intersects(feed.frame), "\(feed.frame)")
        await capture("separate: OBS gets frames")
        await FeedSelfTest.picture(of: [main], to: pictures.appendingPathComponent("separate.png"))
        session.feedCombined = true
        await settle()
        check("combined again", matches())
        main.setFrame(original, display: true)
        await settle(0.5)
        main.close()
        await settle(1.5)
        check("closed: feed kept, main stays closed", feed.isVisible && !main.frame.intersects(feed.frame) && !main.isVisible)
        await capture("closed: OBS gets frames")
        print(failures == 0 ? "PASS" : "FAILED: \(failures)")
        fflush(stdout)
        exit(failures == 0 ? 0 : 1)
    }
}

/// What the kernel has charged to this process so far.
private nonisolated struct Usage {
    var cpu: Double, wakeups: UInt64, nanojoules: UInt64, footprint: UInt64

    static func now() -> Usage {
        var info = rusage_info_v6()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return Usage(cpu: ticks * Double(base.numer) / Double(base.denom) / 1e9,
                     wakeups: info.ri_pkg_idle_wkups + info.ri_interrupt_wkups,
                     nanojoules: info.ri_energy_nj, footprint: info.ri_phys_footprint)
    }
}

/// iPhone-sized pages of text, drawn once up front so that drawing them isn't measured.
private nonisolated final class FakePhone: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.mova.mac.benchmark", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private let pages: [CVPixelBuffer]
    private var tick = 0

    init(moving: Bool, onFrame: @escaping @Sendable (CMSampleBuffer) -> Void) {
        pages = (0..<(moving ? 24 : 1)).compactMap(Self.page)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        timer.setEventHandler { [unowned self] in
            tick += 1
            if let sample = PictureFrames.sampleBuffer(from: pages[tick % pages.count]) { onFrame(sample) }
        }
    }

    func start() { timer.resume() }
    func stop() { timer.cancel() }

    static func page(_ number: Int) -> CVPixelBuffer? { page(number, about: "weather") }

    static func page(_ number: Int, about topic: String) -> CVPixelBuffer? {
        let width = 1178, height = 2556
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.96, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for line in 0..<14 {
            let text = "Line \(line + 1): the \(topic) today is warm and quiet" as NSString
            text.draw(at: CGPoint(x: 60, y: 160 + line * 160 + number * 6),
                      withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.current = nil
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer)
        guard let buffer, let image = context.makeImage() else { return nil }
        CIContext().render(CIImage(cgImage: image), to: buffer)
        return buffer
    }
}
