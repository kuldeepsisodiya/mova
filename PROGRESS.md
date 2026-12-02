# Progress

Last updated 2026-12-01.

## Done

- Phase 0: SDK feasibility study and capability matrix ([FEASIBILITY.md](FEASIBILITY.md))
- Xcode project, Swift 6, iOS 26.0 deployment target, no dependencies
- Translation engine: Instant, Intelligence and Automatic modes, cache, detection and passthrough
- Language manager: featured order, favorites, recents, availability, downloads through `translationTask`
- Screen pipeline: ScreenCaptureKit capture on iOS 27, throttle, frame differencing, Vision OCR, paragraph grouping, new-block tracking
- Audio pipeline: microphone capture, SpeechAnalyzer with an SFSpeechRecognizer fallback, translated speech, echo suppression
- Photo and screenshot translation with an overlay, and copied-text translation
- Live view, floating panel, history with search and export, settings, Privacy & Security, the dashboard settings screen
- Local server: HTTP/1.1 and WebSocket, a password-protected dashboard, rate limiting, device list and revocation
- Retention store with eight modes, read-time expiry, and encrypted persistence for 24 hours and Keep everything
- App Intents: start, stop, open dashboard, switch target language, and App Shortcuts
- **ReplayKit broadcast extension** for translating other apps on iOS 26, with an App Group mailbox, foreground gating, retention-aware pruning and a Home button that opens the system broadcast sheet
- Demo mode for Simulator review (Debug only, always labeled)
- Icon concepts and the chosen icon. Design review rounds.
- **Picture in Picture** subtitles over other apps (AVSampleBufferDisplayLayer content source). Needs a device: PiP is unsupported in the Simulator.
- **Live Activity and Dynamic Island** (the `MovaLive` widget extension), verified in the Simulator
- Adaptive OCR pacing for heat and battery
- 69 automated tests, all passing

## Not built yet

| Item | What it needs |
|---|---|
| **Control Center control** | A `ControlWidget` in the same Widget extension |
| **Share extension** | An extension target that runs OCR on a shared image and translates it |
| **TLS for LAN access** | A self-signed `SecIdentity` generated on device, plus certificate pinning instructions for the browser. Until then LAN access stays labeled "not encrypted". |
| **The ScreenCaptureKit background mode** | Confirm the `UIBackgroundModes` value from Apple's documentation, then test on a device |
| **Icon Composer icon** | Rebuild concept A as a layered `.icon` |
| **Localization** | String catalogs, starting with Hindi and Arabic |

`UIBackgroundModes` currently contains only `audio`. It is meant for translated speech that plays during an active session, not for keeping the server alive. If App Review asks, that's how it should be described. If it turns out to be unjustified on device, remove it.

## Device setup and TestFlight

### First run on your iPhone

1. Xcode → Settings → Accounts: add your Apple ID.
2. Open `Mova.xcodeproj`. For each of **Mova**, **MovaBroadcast** and **MovaTests**, go to Signing & Capabilities and pick your team.
3. If `app.mova.Mova` is taken, change the bundle identifiers, for example to `com.yourname.mova` and `com.yourname.mova.Broadcast`. The extension's identifier must start with the app's. Then also update:
   - `BroadcastShared.extensionBundleID` in `Shared/BroadcastHandoff.swift`
   - the App Group: in Signing & Capabilities → App Groups, add `group.com.yourname.mova` to **both** targets, and change `BroadcastShared.appGroup` to match. Remove the old group from `Config/Mova.entitlements` and `Config/MovaBroadcast.entitlements`.
4. On the iPhone, turn on Developer Mode: Settings → Privacy & Security → Developer Mode, then restart.
5. Connect the iPhone, select it as the destination and run. The first time, trust the developer profile in Settings → General → VPN & Device Management.

### What to verify first on a device

1. EN→HI download from Home, then copied-text translation.
2. Microphone translation in Audio mode.
3. iOS 27: screen translation over another app, and whether capture survives switching away. If it stops with error -3824, the background mode is missing.
4. iOS 26: on Home, choose Screen, tap **Translate other apps**, confirm **Start Broadcast**, open another app with English text, then return to Mova. Check that:
   - translations appear, and the Translate other apps button shows the live state
   - frames of Mova itself aren't translated
   - the extension isn't killed for memory (look for `MovaBroadcast` jetsam reports in Settings → Privacy & Security → Analytics Data)
   - whether items arrive translated (translation inside the extension works) or untranslated (Mova translates them on return)
5. App-audio translation from a video app, and confirm Mova's own speech isn't re-captured.
6. The dashboard in Safari on the same iPhone while Mova is in the foreground, then what happens after switching away.
7. Thermal state during a 10-minute screen session.

### TestFlight

1. Join the Apple Developer Program (a paid membership is required for TestFlight).
2. In App Store Connect, create the app with the same bundle identifier.
3. In Xcode, set the version and build number, select **Any iOS Device**, then Product → Archive.
4. In the Organizer: Distribute App → App Store Connect → Upload.
5. Fill in the export compliance answer. `ITSAppUsesNonExemptEncryption` is `false`, because Mova uses only system cryptography for local data protection and authentication.
6. Add the privacy details in App Store Connect from [PRIVACY.md](PRIVACY.md): no data collected.
7. Add internal testers. External testers need a beta review. Explain screen capture and the local server in the review notes.
