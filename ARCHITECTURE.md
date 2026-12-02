# Architecture

One app target, a ReplayKit broadcast upload extension (`MovaBroadcast`) and a unit-test target. Modules are folders, not frameworks, so the project needs no generator. Swift 6 language mode with strict concurrency: types default to nonisolated, UI state lives on the main actor, and every stage of the pipeline that holds mutable state is an actor.

```
Mova/
  App/            MovaApp: entry point, lock on background
  Core/           SessionCoordinator (@MainActor @Observable), Models, Preferences, DemoMode
  Capture/        ScreenCaptureService: SCContentSharingPicker + SCStream (iOS 27, device only)
  OCR/            OCRService (Vision), ParagraphGrouper, FrameFingerprint, ScreenChangeTracker
  Speech/         MicrophoneCapture, SpeechRecognitionService (Analyzer / Legacy), SpeechSynthesisService
  Translation/    TranslationEngine, SystemTranslator, FoundationModelService, LanguageManager, LanguageDetector
  Storage/        RetentionStore (actor), EncryptedHistoryFile (AES-GCM)
  Security/       DashboardAuth (actor), KeychainStore
  Server/         LocalServer (NWListener), HTTP/1.1 parser, RFC 6455 WebSocket
  Output/         FloatingTranslationPanel
  Intents/        App Intents and App Shortcuts
  UI/             Home, Live, History, Language picker, Settings, Privacy, Dashboard settings, Image
  DesignSystem/   Theme tokens, Wordmark, Seam, LiveDot, Waveform, movaGlass
  Resources/      dashboard.html / .css / .js (served from the bundle)
Shared/           Compiled into both the app and the extension: OCRService, ParagraphGrouper,
                  FrameFingerprint, ScreenChangeTracker, FrameThrottle, TextBox, BroadcastHandoff
MovaBroadcast/    SampleHandler (RPBroadcastSampleHandler), BroadcastPipeline (actor)
MovaMac/          The macOS app: PhoneScreenCapture, MacPipeline (actor), MacTranslator (actor),
                  MacSession (@MainActor), MainView, subtitle window
```

## Data flow

```
 Screen (SCStream, iOS 27) ──► FrameThrottle ──► fingerprint diff ──► Vision OCR ──► ParagraphGrouper ──► ScreenChangeTracker ─┐
                                                                                                                              │ new blocks only
 App audio (SCStream) ─┐                                                                                                      ▼
 Microphone (AVAudio) ─┴─► AudioConversion ──► SpeechTranscriber (partials + finals) ──► echo filter ──────────────► TranslationEngine
                                                                                                                              │
                                     detect ► passthrough? ► LRU cache ► SystemTranslator ► (Intelligence refine, checked) ◄──┘
                                                                                                                              │
                                                                       TranslationEvent ──► RetentionStore (actor) ──► changes()
                                                                                                │                         │
                                                         SessionCoordinator (MainActor) ◄───────┘                         ▼
                                                         Live view · Floating panel · History · Speech   LocalServer ► WebSocket clients
```

- **Backpressure.** The screen path drops frames while one is being processed (`isProcessingFrame`) and throttles to the configured fps, because `minimumFrameInterval` is unavailable on iOS. An unchanged fingerprint skips OCR entirely. Only blocks that weren't on screen before are translated, up to 12 per frame.
- **Partials.** Speech partials are debounced at 250 ms and replace the same event in place (same `id`, `isFinal == false`). The store, the live view and the dashboard all update one row instead of appending.
- **Echo.** App-audio capture sets `excludesCurrentProcessAudio`, so Mova's own speech is never captured. In microphone mode, transcripts that arrive while Mova is speaking, or that closely match what it just said, are dropped.
- **Retention is enforced at read time.** `RetentionStore.validEvents()` filters by age on every read, and a 5-second purge loop broadcasts `expired` so clients remove rows. An expired item is never served, even between purges.

## Concurrency

| Component | Isolation | Why |
|---|---|---|
| SessionCoordinator | `@MainActor` | Owns UI state and orchestrates the services |
| TranslationEngine, SystemTranslator | actor | Session cache and LRU cache |
| RetentionStore | actor | The single source of truth for history. `AsyncStream` fan-out. |
| DashboardAuth | actor | Sessions, lockouts and the password hash |
| LocalServer | serial `DispatchQueue` | Network.framework callbacks are queue-based |
| SCStream output | its own queue | Frames are converted to `CGImage` before crossing into async code |

`TranslationSession` is not `Sendable`. It is used only inside `SystemTranslator`, and is bound with `nonisolated(unsafe)` exactly where the framework hands it across an await. Protocols are deliberately not marked `nonisolated`, because that inference would make conforming actors illegal.

## Local server

- `NWListener` with `requiredLocalEndpoint = 127.0.0.1:8765` and `requiredInterfaceType = .loopback` in local mode. LAN mode listens on all interfaces except cellular, only after an explicit confirmation.
- Restarting is idempotent. A start with the same configuration is a no-op. A start with a different configuration waits for the old listener to finish cancelling before binding, because binding the port again too early fails with `EADDRINUSE` (found in review; see TEST_REPORT).
- Every response carries `Cache-Control: no-store`, a strict CSP (`default-src 'self'`, `frame-ancestors 'none'`), `X-Content-Type-Options` and `Referrer-Policy`. The `Host` header must be the bound address (DNS-rebinding defense). State-changing requests and WebSocket upgrades require a same-origin `Origin`.
- Auth uses PBKDF2-HMAC-SHA256 (210,000 iterations, 16-byte salt), stored in the Keychain with `ThisDeviceOnly`. Session tokens are 32 random bytes, stored only as SHA-256 hashes, and sent as the `HttpOnly; SameSite=Strict` cookie `mova_session`. After 5 failures an address is locked out for 30 s, doubling with each further lockout.
- Endpoints: `GET /`, `/dashboard.css`, `/dashboard.js`, `/health` (public). `POST /api/login`, `/api/logout`. `GET /api/status`, `/api/languages`, `/api/session`, `/api/history` (authenticated). `WS /ws/translation` (authenticated). Messages: `snapshot`, `event`, `update`, `expired`, `cleared`, `status`, `logout`.

## The iOS 26 broadcast path

On iOS 26 the only public way to see other apps' screens is a system broadcast to a Broadcast Upload Extension. The extension runs in its own process with a small memory limit, and Mova is usually suspended in the background meanwhile. So the work is split:

```
 System broadcast ─► SampleHandler (ReplayKit threads)
                       │ drop if busy, paused, throttled, or Mova itself is in front
                       ▼
                     CVPixelBuffer ─► oriented, downscaled to 1600 px ─► CGImage
                       ▼
                     BroadcastPipeline (actor): fingerprint ─► Vision OCR ─► group ─► new blocks (≤ 8)
                       │   translate with TranslationSession(installedSource:target:) if the pair is installed
                       ▼
                     App Group mailbox: one atomic JSON file per item ─► Darwin notification "items"
                                                                                  │
 Mova (when running) ◄─ BroadcastReceiver ◄────────────────────────────────────────┘
     drain: delete each file as it's read ─► translate any item the extension couldn't ─► RetentionStore
```

- **Feedback loop.** While Mova is in front the broadcast would capture Mova's own translations. The app writes `appInForeground` into the shared settings and refreshes it every 10 seconds. The extension skips frames while the flag is fresh, and ignores it after 30 seconds, so a crash can't stop capture forever.
- **Retention.** The extension prunes waiting items by the same window as the history (Zero history keeps only the newest, and unlimited policies are capped at 24 hours), with at most 200 items. The app drops anything older than the window when it drains. Clear history and Emergency wipe also empty the mailbox.
- **Status.** The extension writes `status.json` (phase, a heartbeat every 5 seconds, any message for the user). A heartbeat older than 20 seconds counts as ended. When a broadcast ends, the session-end retention rules apply.
- **Starting and stopping.** The system sheet can only be opened by a tap on `RPSystemBroadcastPickerView`. Mova lays the picker over its own button at 2% opacity, with its button stretched to the label, using only public UIKit API. Stopping goes through the same sheet or the status bar.
- **What isn't possible on iOS 26.** Mova can't draw over other apps, and it's suspended while you're in them, so translations are collected for when you return. The dashboard is served by the app, so it isn't updated meanwhile either.

## Capture availability

`ScreenCaptureFactory` returns `SCKScreenCapture` only when `#if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)` holds and the OS is iOS 27 or later. Otherwise it returns `UnavailableScreenCapture`, which says why in plain words. The UI never pretends a capture is running.

## Mova for Mac

The macOS target reads a cable-connected iPhone's screen. It compiles all of `Shared/` (OCR, grouping, change tracking, `LanguageVariants`) and nothing from `Mova/`.

```
 iPhone (USB, trusted) ─► CoreMediaIO kCMIOHardwarePropertyAllowScreenCaptureDevices = 1
                           ▼
                         AVCaptureDevice (.external, modelID "iOS Device", muxed) ─► AVCaptureSession
                           │                                   └─► AVCaptureVideoPreviewLayer (the live phone image)
                           ▼
                         AVCaptureVideoDataOutput (BGRA, late frames dropped) ─► FrameThrottle 1.5 fps, busy flag
                           ▼  VTCreateCGImageFromCVPixelBuffer
                         MacPipeline (actor): 64×64 fingerprint ─► Vision OCR ─► ParagraphGrouper (≤ 24 blocks)
                           │   language: the block if ≥ 0.8 confident, else the whole screen's text
                           ▼
                         MacTranslator (actor): LanguageVariants.resolve ─► TranslationSession(installedSource:) ─► LRU cache
                           ▼
                         MacSession (@MainActor): overlays over the preview (AVMakeRect), history, subtitle window
```

- **Change detection.** The shared 16×16 fingerprint missed frames where only a line of text changed (seen in testing with game labels). The Mac pipeline uses a 64×64 thumbnail with a 0.6 threshold, and reads the screen again at least every 3 seconds anyway.
- **Language detection.** Short labels are ambiguous: "商店" alone scored 37% Traditional Chinese and 34% Japanese. The whole screen's text decides, unless a block is clearly in another language.
- **Downloads.** Sessions are headless. A missing pair (or TranslationErrorDomain 16) becomes a Download button, which drives `.translationTask` with the resolved variants.
- **Signing.** Ad-hoc ("Sign to Run Locally"), no sandbox, no hardened runtime, so it runs from a local build without a developer account.
