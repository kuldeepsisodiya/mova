# Design review

The review was screenshot-driven, on the iPhone 16 Simulator (iOS 26.5) in demo mode and in a desktop browser for the dashboard. Each round: screenshot, list what is wrong, fix, then screenshot again.

## Findings and fixes

| # | Screen | Finding | Fix | Verified |
|---|---|---|---|---|
| 1 | Home | The wordmark was hidden in the navigation bar's overflow | Moved into the layout, top-left | ✅ |
| 2 | Home, picker | Language names were verbose ("English (Latin, United States)") | Plain names, with the script shown only where it changes meaning (Chinese, Serbian, Punjabi) | ✅ |
| 3 | Home | Large dead space above the language pair | Recomposed: the latest translation and quick actions at the top, and the language pair and Start low in thumb reach | ✅ |
| 4 | Home | "Doesn't run in the Simulator" was shown in red, as if it were an error | Secondary color in the Simulator. Red is kept for real failures on device. | ✅ |
| 5 | Live | The header scrolled away mid-screen with the content | Pinned with `safeAreaInset(edge: .top)` | ✅ |
| 6 | Live | The floating panel covered the live controls | Default position moved to the top area (y = 130). The panel stays draggable. | ✅ |
| 7 | Dashboard | Demo data wasn't labeled | **Demo** label in the toolbar, driven by `status.demo` | ✅ |
| 8 | Dashboard | Too many bordered pills, wrapping to two rows | Position, appearance, clear and lock moved into a **More** menu. The toolbar is one row on desktop, and latency and A−/A+ hide on narrow screens. | ✅ |
| 9 | Dashboard | A stray space in "Earlier , kept for…" | Fixed in the markup | ✅ |
| 10 | Dashboard | **Not loading at all after a session started** | A real bug: a double start raced to rebind the port. See TEST_REPORT. | ✅ |
| 11 | Home, accessibility text sizes | The language names shrank to tiny text (a fixed 40 pt with a 0.5 minimum scale factor, squeezed vertically). Rows were truncated. | Home scrolls when it overflows. Language names use `@ScaledMetric` and wrap to two lines. | ✅ |
| 12 | Home, right-to-left | The output row's chevron pointed right | `chevron.forward` everywhere | Built, not re-screenshotted |
| 13 | Home, accessibility text sizes | Two-line output summary centered | `.multilineTextAlignment(.leading)` | Built, not re-screenshotted |

Dark mode was reviewed on the live view: pure black, the translation at full white, the original in secondary grey, green only on the live dot, red only on Stop. No changes were needed.

### Broadcast button (iOS 26)

| # | Finding | Decision |
|---|---|---|
| 14 | The system broadcast picker is a small record glyph, which would be a second, off-style Start control | Mova's own full-width Start capsule stays, with the system picker laid over it at 2% opacity and its button stretched to the capsule. Taps go to the real system sheet. VoiceOver reads Mova's label. |
| 15 | While broadcasting, the same button needs to say it's live | It changes to a material capsule with the live dot and "Stop translating other apps". The text under it says to come back to Mova to see translations, because iOS 26 doesn't let Mova draw over other apps. |

Verified in the Simulator: the button renders and the tap reaches the picker. The system sheet itself only appears on a device.

## Open issues

- **The app icon is low-contrast on the home screen.** In the Simulator on iOS 26, the PNG icon renders as a black disc on dark grey, and the seam is barely visible. iOS 26's Liquid Glass icons are meant to come from an **Icon Composer `.icon`** file with layers, so the system can render clear, tinted and dark appearances properly. Next step: rebuild concept A in Icon Composer with the disc and the seam as separate layers.
- **Not localized.** The interface is English only. A right-to-left locale doesn't mirror the app until a right-to-left localization is added. The mirroring was checked by forcing the writing direction.
- **The Live view at accessibility text sizes**, landscape and iPad layouts weren't reviewed.
- **Translated text in the floating panel** truncates at 3 lines when collapsed. That's intended, but VoiceOver users should get an action to expand it. Not built.
- The Privacy, History and Language picker screens were built and used, but they weren't put through a dedicated screenshot round in this pass.
