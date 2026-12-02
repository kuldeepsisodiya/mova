# Mova — Phase 0 Feasibility

Inspected on 2026-12-01. Every API named below was checked against the `.swiftinterface` or header files of the installed SDK, not recalled from memory. "Verified" in this document means *present in the SDK and compiles*. It never means "works on a device" unless the row says so.

## Environment

| Item | Found |
|---|---|
| Xcode | 27.2 (27B52), Apple Silicon (arm64) |
| Swift | 6.4.2 |
| SDKs | iphoneos 27.2, iphonesimulator 27.2 |
| Simulator runtimes | iOS 26.5, 27.0, 27.1 |
| iPhone 16 simulator | Not preinstalled. Created `iPhone 16 (Mova)` on iOS 26.5 (the iPhone 16 device type is refused by the 27.1 runtime). iPhone 17 / iOS 27.0 is used for the iOS 27 path. |
| Code-signing identities | **0 valid identities.** No physical-device build is possible until a team is added in Xcode → Settings → Accounts. |
| Project generators | None installed (no XcodeGen/Tuist). The project uses Xcode's file-system-synchronized groups so it needs no generator. |

## Key SDK findings

1. **ScreenCaptureKit exists on iOS 27** (`ios(27.0)` in the headers): `SCContentSharingPicker` (`present()`, `presentPickerForCurrentApplication()`, `isAvailable`), `SCStream`, `SCStreamConfiguration.capturesAudio`, `.excludesCurrentProcessAudio`, `SCShareableContentStyle.display/.window`.
   - `SCStreamErrorMissingBackgroundMode` (-3824) exists. The headers don't name the required mode, but Xcode 27.2's Info.plist definitions (`DVTCorePlistStructDefs`) list `UIBackgroundModes` value `screen-capture`, "App provides screen sharing services". Mova declares it. Capture was seen stopping on device without it. Re-test with it pending.
   - `minimumFrameInterval`, `queueDepth`, `pixelFormat` and `showsCursor` are `API_UNAVAILABLE(ios)`. Frame rate is therefore throttled in Mova's own code, not by the stream.
   - **ScreenCaptureKit is absent from the iPhone Simulator SDK.** All capture code is behind `#if canImport(ScreenCaptureKit)` + `@available(iOS 27, *)`, so it can only run on a physical iPhone.
2. **ReplayKit** (`RPBroadcastSampleHandler`, `RPSystemBroadcastPickerView`) is present on device and simulator. It is the iOS 26 path for cross-app capture, which needs a Broadcast Upload Extension target.
3. **Translation**: `TranslationSession(installedSource:target:)` (iOS 26.0) can be created outside SwiftUI, but only for language pairs already installed. Downloading languages still requires `.translationTask` / `prepareTranslation()` from a view. `Strategy.highFidelity` / `.lowLatency` exist, and `init(installedSource:target:preferredStrategy:)` requires **iOS 26.4**.
4. **Speech**: `SpeechAnalyzer`, `SpeechTranscriber` (`.volatileResults`, `.fastResults`, `isAvailable`, `supportedLocales`, `installedLocales`) and `AssetInventory` are iOS 26. `SFSpeechRecognizer` remains the fallback.
5. **Foundation Models**: `SystemLanguageModel.default.availability` with `.deviceNotEligible / .appleIntelligenceNotEnabled / .modelNotReady`, plus `supportsLocale(_:)` and `LanguageModelSession.respond(to:)`.
6. **Liquid Glass**: `glassEffect`, `GlassEffectContainer`, `.glass` / `.glassProminent` button styles are in SwiftUI/SwiftUICore.
7. **Vision**: the Swift `RecognizeTextRequest` with `automaticallyDetectsLanguage` and `RecognizedTextObservation.boundingBox` is available.

## Capability matrix

Legend: ✅ Fully supported · 🟡 Supported with limitations · 🧪 Experimental · ⛔ Unsupported · 📱 Requires physical-device verification

| Capability | Status | Notes |
|---|---|---|
| OCR of an image / screenshot / photo | ✅ | Vision `RecognizeTextRequest`. Runs on the simulator. |
| Language detection | ✅ | `NLLanguageRecognizer`. |
| On-device translation EN→HI | 🟡📱 | The API compiles. The Translation framework does not translate in the Simulator; language assets download only on device. |
| Intelligence Mode (Foundation Models) | 🟡📱 | Runtime-gated by `availability` and `supportsLocale`. Falls back to Instant Mode. Requires an Apple Intelligence-eligible device; an iPhone 16 is eligible. |
| Screen capture of other apps, iOS 27 | 🧪📱 | `SCContentSharingPicker` + `SCStream` with display style. Not testable in the simulator. The background-mode key is unconfirmed. |
| Screen capture of other apps, iOS 26 | 🧪📱 | ReplayKit Broadcast Upload Extension (`MovaBroadcast`). Built. It runs OCR and translation in the extension and hands results to the app through an App Group. `RPSystemBroadcastPickerView` and `RPBroadcastSampleHandler` are deprecated as of iOS 27 in favor of ScreenCaptureKit, so Mova uses them only on iOS 26. The Simulator doesn't run broadcasts. Not yet run on a device. |
| Internal app audio | 🧪📱 | `capturesAudio` + `excludesCurrentProcessAudio = true` (also prevents re-capturing Mova's own speech). DRM/protected audio is excluded by the system. |
| Microphone translation | ✅📱 | `AVAudioEngine` → `SpeechTranscriber`, `SFSpeechRecognizer` fallback. |
| Translated speech | ✅ | `AVSpeechSynthesizer`. Recognition pauses while Mova speaks in microphone mode. |
| In-app floating window | ✅ | Pure SwiftUI. |
| Picture-in-Picture as a cross-app overlay | 🧪⛔ | AVKit PiP is meant for video content. Using it as a general text overlay carries App Store review risk. **Not built.** Documented only. |
| Live Activities / Dynamic Island | 🟡 | Possible for session status (not a subtitle stream). Needs a Widget extension. **Not built yet.** |
| Localhost HTTP + WebSocket server | ✅ | `Network.framework` `NWListener`, hand-written HTTP/1.1 + RFC 6455. Unit-tested. |
| Server while Mova is backgrounded | ⛔📱 | iOS suspends the app's process shortly after backgrounding. The listener only stays reachable while Mova is in the foreground, or while a legitimate background mode keeps it alive. Unverified, and must not be assumed. |
| LAN dashboard over TLS | 🟡 | `NWProtocolTLS` needs a `SecIdentity`. Generating a self-signed identity on device needs a hand-built X.509 certificate, which is **not built yet**. LAN mode is off by default, and the UI and dashboard label its traffic **"not encrypted"**. |
| App Intents / Siri / Action Button / Back Tap | ✅ | App Intents in the main target. Back Tap goes through the user's Shortcuts. |
| Control Center control | 🟡 | Needs a Widget extension (`ControlWidget`). **Not built yet.** |
| Share Sheet extension | 🟡 | Needs an extension target. **Not built yet.** Photo and screenshot translation inside the app is built. |

## Decisions

- Deployment target: **iOS 26.0**, with iOS 27 APIs behind `@available` checks.
- One app target with modules as folders, a unit-test target, and the `MovaBroadcast` extension. Code used by both the app and the extension lives in `Shared/`. The Widget/Live Activity and Share extensions are deferred until a signing team exists.
- No third-party dependencies.
