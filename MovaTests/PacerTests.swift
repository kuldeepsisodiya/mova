import Testing
import Foundation
import CoreVideo
@testable import Mova

@Suite struct PacerTests {
    @Test func backsOffWhenNothingIsNew() {
        var pacer = AdaptivePacer(framesPerSecond: 1, maxInterval: 4)
        for _ in 0..<10 { pacer.record(foundNewText: false) }
        #expect(pacer.interval == 4)
        pacer.record(foundNewText: true)
        #expect(pacer.interval == 1)
    }

    @Test func heatSlowsChecks() {
        var pacer = AdaptivePacer(framesPerSecond: 1)
        let t0 = Date(timeIntervalSince1970: 1000)
        let first = pacer.shouldRun(now: t0, thermal: .serious)
        let tooSoon = pacer.shouldRun(now: t0.addingTimeInterval(2), thermal: .serious)
        let later = pacer.shouldRun(now: t0.addingTimeInterval(3), thermal: .serious)
        #expect(first && !tooSoon && later)
        #expect(AdaptivePacer.heatFactor(.nominal, lowPower: true) == 2)
    }

    @Test func automaticModeSkipsRefinementForScreenText() {
        #expect(SessionCoordinator.mode(.automatic, for: .screen) == .instant)
        #expect(SessionCoordinator.mode(.automatic, for: .microphone) == .automatic)
        #expect(SessionCoordinator.mode(.intelligence, for: .screen) == .intelligence)
    }

    @Test func oldSettingsStillDecode() throws {
        let json = #"{"floatingWindow":false,"localDashboard":true,"networkDashboard":false,"translatedVoice":false}"#
        let outputs = try JSONDecoder().decode(OutputDestinations.self, from: Data(json.utf8))
        #expect(outputs.floatingWindow == false)
        #expect(outputs.pictureInPicture)
        #expect(outputs.localDashboard)
    }

    @Test func pipFrameRenders() throws {
        let buffer = try #require(PictureInPictureSubtitles.render(translation: "नमस्ते, आप कैसे हैं?", original: "Hello, how are you?"))
        #expect(CVPixelBufferGetWidth(buffer) == 960)
        #expect(PictureInPictureSubtitles.sampleBuffer(from: buffer) != nil)
    }
}
