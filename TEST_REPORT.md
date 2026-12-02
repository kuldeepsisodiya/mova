# Test report

Run on 2026-12-01, on Xcode 27.2 with the iPhone 16 (Mova) Simulator on iOS 26.5, using Swift Testing.

```bash
xcodebuild -project Mova.xcodeproj -scheme Mova -destination 'platform=iOS Simulator,name=iPhone 16 (Mova)' test
```

**Result: 69 of 69 tests passed** (`** TEST SUCCEEDED **`). The device build (`generic/platform=iOS`, `CODE_SIGNING_ALLOWED=NO`), including the `MovaBroadcast` extension, also compiles. It has not been installed or run, because this Mac has no signing identity.

## Automated tests

| Suite | Tests | What it covers |
|---|---|---|
| RetentionTests | 10 | Default policy is 15 minutes. The window is enforced at read time, between purges. Zero history keeps only the current item. Session-only clears on stop. Partials are replaced in place. Expiry is broadcast to subscribers. Persistence only for 24 h and Keep everything. Bounded buffer of 2000. Encrypted file round trip, with ciphertext that doesn't contain the plaintext. |
| SecurityTests | 9 | PBKDF2-HMAC-SHA256 against a published test vector. Unique salts. Generated password length and alphabet. Constant-time compare. Bootstrap reveals the password once. Lockout after 5 failures with a doubling pause. Sessions expire. Revoke one and revoke all. Wipe destroys credentials. |
| ProtocolTests | 9 | HTTP parsing, incomplete and oversized requests, cookies, security headers on every response. The WebSocket accept key matches the RFC 6455 §1.3 example (cross-checked with `openssl`). Masked frame decoding matches the §5.7 example. Unmasked client frames are rejected. 7-, 16- and 64-bit length encoding. |
| RoutingTests | 5 | Content endpoints return 401 without a session. A foreign `Host` gets 403 (DNS rebinding). Cross-origin login is refused. Login sets an `HttpOnly; SameSite=Strict` cookie. WebSocket upgrades need both the cookie and a same-origin `Origin`. |
| LiveServerTests | 3 | A real `NWListener` on 127.0.0.1:18765, driven by `URLSession`: health, the 401 lock, login, WebSocket snapshot, a live event and expiry. An unauthenticated socket is refused. **Starting twice leaves one working listener** (a regression test for the bug below). |
| EngineTests | 8 | Language detection, sentence splitting, same-language passthrough, the cache and its LRU eviction, Intelligence refinement with fallback, rejection of implausible refinements, and the Automatic mode heuristic. |
| ScreenPipelineTests | 6 | Paragraph grouping, two-column separation, deduplication, frame differencing, the frame throttle, and **real Vision OCR** on rendered text. |
| AudioTests | 1 | Silence detection |
| LanguageVariantTests | 4 | Plain English matches both English (US) and English (UK). An explicit region stays that region. Simplified and Traditional Chinese aren't mixed. Other languages are excluded. |
| PacerTests | 5 | OCR backs off when frames bring no new text and returns to full rate on new text. Heat and Low Power Mode slow it further. Automatic mode doesn't refine screen text with Foundation Models. Settings saved before the new outputs existed still decode. The Picture in Picture frame renders. |
| BroadcastTests | 9 | The App Group mailbox: items round-trip oldest first and are deleted on read, untranslated items are passed on, retention-window pruning, Zero history keeps only the newest, the 200-item cap, wipe, settings and status round-trips, the gate that skips frames while Mova is in front (and ignores a stale flag), and treating a stopped heartbeat as ended. |

### Measurements

These are from Simulator runs on an Apple Silicon Mac, so they are not device numbers.

| Measure | Result |
|---|---|
| WebSocket delivery, from a store write to the client receiving the event, over loopback | Under the asserted 200 ms bound. The whole end-to-end test, including PBKDF2 login, took 0.41 s. |
| Vision OCR of a 900×300 rendered image, accurate level | The whole test took 1.05 s, including rendering and Vision's first-request model load. A warm, steady-state figure has to be measured on device. |
| PBKDF2 at 210k iterations | Dominates the login time. Lockout tests took 0.49 s for 6 attempts. |

## Manual checks in the Simulator

| Check | Result |
|---|---|
| Probing the in-app server from the Mac: `/health`, unauthenticated `/api/history`, `Host: evil.example` | 200, 401 and 403. Security headers present. |
| Dashboard login in a browser | A wrong password shows the remaining attempts. The right one unlocks the live view and history. |
| Browser storage after login | `localStorage`, `sessionStorage` and IndexedDB are unused, there is no service worker, and the cookie is not readable from JS. |
| Demo session through the real store, live view, floating panel and dashboard | Works. **Demo** label visible on the phone and in the dashboard. |
| Dark mode, accessibility text size, forced right-to-left | Reviewed. Findings in DESIGN_REVIEW.md. |
| Broadcast extension installed | The system registered `app.mova.Mova.Broadcast` with PlugInKit when the app was installed. The App Group entitlement is present in both the app and the extension. |
| App Group mailbox | At launch the app wrote `settings.json` (foreground, en→hi, 900-second window) into the shared container. |
| Translate other apps button | A tap reached the system picker (`RPSystemBroadcastPickerView buttonPressed:` in the log) and ReplayKit asked for the system recording sheet. The Simulator doesn't present that sheet or run broadcasts. |

## Bug found by review, not by tests

**The dashboard didn't come up after a session started.** At launch, `bootstrap()` started the server. Starting a session started it again. The second start cancelled the first listener and bound the port immediately, before the old socket was released, so it failed with `EADDRINUSE` (seen in the Simulator log) and left nothing listening. The fix: a start with the same configuration is a no-op, and a reconfiguration waits for the old listener's `.cancelled` state before binding. Verified afterwards: `/health` returns 200 both at launch and after a session starts. The regression test `doubleStart` is included.

## Found on a real iPhone 16 (iOS 27.2.1, installed with Sideloadly)

| Problem | Cause, from the device log | Fix |
|---|---|---|
| "Unable to translate" | `TranslationSession(installedSource:target:)` has no UI. translationd logged "_LTTextSession is running headless, so can't ask a delegate to complete validation" (TranslationErrorDomain 16), and its language list showed Hindi as not downloaded. Mova's own check had reported the pair as available. | That error is now read as "needs a download". Mova opens the system download sheet once per pair, and Home shows a Download button. |
| Screen capture stopped when Mova was minimized | `UIBackgroundModes` had only `audio`. Xcode's Info.plist definitions list `screen-capture` ("App provides screen sharing services") as the value ScreenCaptureKit needs. | Added `screen-capture`. Frames are now converted to CGImage with VideoToolbox on the CPU, because iOS doesn't allow GPU work from a backgrounded app. |
| English pairs reported "not downloaded" | The iPhone had English (UK) downloaded, not English (US). Mova asked for plain "en", which the framework reads as US English. | `LanguageVariants.resolve` (in Shared/) picks an installed regional variant for Home's status, the translator, downloads and the broadcast extension. If none is installed, it asks to download the variant that's already on the iPhone, then the iPhone's region. |
| The iPhone got hot, and screen capture stopped after a while | Not confirmed from a device log (the iPhone was disconnected). Likely causes in the code: OCR ran on every changed frame, which on a game or video is every frame, and Automatic mode also ran Foundation Models on each screen paragraph. Sustained background CPU use is what iOS kills apps for. | `AdaptivePacer` backs off to one check every 4 seconds while nothing new appears, and slows ×1.5 to ×8 as the iPhone heats up (×2 more in Low Power Mode). Screen text skips Foundation Models refinement in Automatic mode. Mova says once when it slows down for heat. |
| Start stuck on a spinner | The screen-sharing picker never answered, and Mova waited forever | 60-second timeout, and tap the button to cancel |

These fixes are built and unit-tested. Whether capture now survives backgrounding has to be re-checked on the iPhone.

## Not verified, and why

| Item | Reason |
|---|---|
| Live screen capture (ScreenCaptureKit) | Absent from the Simulator SDK. Needs an iOS 27 device. |
| The broadcast extension running: frames, OCR, translation in the extension, the 50 MB memory limit | The Simulator doesn't run broadcasts. Needs an iOS 26 device. It's also unverified whether `TranslationSession` works inside a broadcast extension. If it doesn't, items arrive untranslated and Mova translates them when you return, which is handled. |
| App-audio capture and own-audio exclusion | Needs a device |
| The `UIBackgroundModes` value that ScreenCaptureKit requires (`SCStreamErrorMissingBackgroundMode`) | Not named in the headers, and deliberately not guessed |
| Real translation EN→HI, language downloads | The Translation framework doesn't translate in the Simulator |
| Intelligence mode quality and latency | Needs an Apple Intelligence-enabled device |
| SpeechAnalyzer accuracy and latency | Needs a device and a microphone |
| Server reachability while Mova is backgrounded | Expected to stop once iOS suspends the app. Must be measured on device. |
| Face ID lock | The Simulator can enroll Face ID, but this wasn't exercised |
| Thermal and battery behavior | Needs a device |
| Launch performance, memory under a long session | Not profiled |

## Translation speed (measured on this Mac, 2026-12-01)

Traditional Chinese → English with Apple's Translation framework, the standard model:

| Measure | Result |
|---|---|
| Vision OCR of a 1179×2556 phone frame, accurate | 200–220 ms. The same at 0.66× and 0.5× resolution, so downscaling doesn't help. |
| One translation, warm | 270–340 ms per sentence. It didn't slow down over 300 calls in a row (329 → 342 ms). |
| First translation of a session | About 1.3 s while macOS loads the model |
| 12 paragraphs: one by one / batched / joined into one request / 4 parallel sessions | 3.6 s / 3.4 s / 3.2 s / 4.1 s. The system service translates one sentence at a time. |
| Low-latency strategy | Not available. Its model isn't downloaded for this pair. |

**What this means.** A live translator can't keep up by translating everything: a screen with 20 paragraphs is about 6 seconds of translation. The Mac app was waiting for all of that before reading the next frame, and a queue that only grows is what makes such apps lag further the longer they run.

**The change.** Reading and translating are now separate.
- Every changed frame is read in about 200 ms, and text that's already translated shows at once.
- One worker translates the text that's on screen now: new text first, then larger text. Text that scrolls away before its turn is dropped.
- A call that takes more than 8 seconds is abandoned and its session replaced.

A harness compiled from the app's own pipeline code, fed rendered phone frames:
- first translation at 1.8 s, then one every 0.35 s
- after a screen change, the 9 waiting paragraphs from the old screen were dropped and the new screen started translating at once

The iPhone app got the same queue. It also no longer slows down on a static screen: that slowdown had delayed reading new text by up to 4 seconds.

Not measured with a real iPhone over USB yet.
