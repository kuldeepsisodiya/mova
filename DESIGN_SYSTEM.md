# Design system

Mova is a tool you look *through*, so the interface steps back and the translated line is always the loudest thing on screen. The system is monochrome. Color carries meaning, never decoration.

## The idea: the seam

One brand device carries the whole identity: **the seam**, a short horizontal line where one language becomes another. It sits between the original and the translation in the live view, between the two languages on Home, and under the dashboard's original line. It draws itself in (scaleX, 360 ms) when a final translation lands, and it's static under Reduce Motion. The wordmark and the app icon are built from the same cut.

## Color

| Token | Light | Dark | Use |
|---|---|---|---|
| Label (`.primary`) | #000000 | #FFFFFF | The translation, primary text |
| Secondary label | system | system | The original text, captions, partial results |
| Background | `systemBackground` | `systemBackground` | Pure black and white, not tinted |
| `Theme.live` | system green | system green | **Only** "translating now": the live dot and the dashboard status |
| `Theme.danger` | system red | system red | **Only** Stop, delete, wipe, failures and "not encrypted" |
| Accent | graphite #2E2E2E | near-white #F5F5F5 | Controls. An asset with a dark variant. |

The dashboard mirrors these as CSS custom properties, with light, dark and `prefers-contrast: more` variants (in high contrast the secondary greys collapse to full ink).

## Type

SF Pro throughout, through system text styles, so every size follows Dynamic Type. SF Mono only for technical values: latency, addresses and codes.

| Role | Style |
|---|---|
| Current translation | `.largeTitle`, semibold (`Font.movaTranslation`) |
| Language names on Home | 40 pt bold, `@ScaledMetric(relativeTo: .largeTitle)` |
| Original text in the live view | `.title3`, secondary |
| Earlier lines | `.title3` at 70% primary |
| Technical | `.footnote` monospaced, tabular digits (`Font.movaTechnical`) |
| Dashboard translation | `clamp(30px, 5.2vw, 60px)` × the viewer's size setting, SF Pro Display semibold, -0.015em |

## Space and shape

- Spacing: 4 · 8 · 12 · 16 · 24 · 40 (`Theme.Space.xs` … `.xxl`). Screen margins are 24.
- Hit targets are at least 44 pt (`Theme.minTarget`). Live controls are 52 pt.
- Shapes are circles for icon buttons and capsules for text buttons, both from Liquid Glass. The floating panel uses a 26 pt continuous radius. Nothing else is rounded for decoration.

## Liquid Glass, used selectively

Glass is only for controls that float over content: the live control bar (`GlassEffectContainer` so the buttons merge and morph), the minimize and swap buttons (`.buttonStyle(.glass)`), the primary Start button (`.glassProminent`) and the floating panel. Lists, history and settings use plain system materials. `movaGlass` falls back to an opaque `secondarySystemBackground` shape when **Reduce Transparency** is on.

## Components

| Component | Notes |
|---|---|
| `Wordmark` | Lowercase "mova", bold, -4.5% tracking, with a background-colored cut at 58% of the height |
| `Seam` | 1 pt line, 56 pt wide, animated on new final translations |
| `LiveDot` | Green when running, grey otherwise. Static, with no pulse, so it never competes with the text. |
| `Waveform` | 18 bars of recent audio level. Hidden in screen-only mode. |
| `FloatingTranslationPanel` | Drag to move, corner handle to resize, tap to expand to recent history, an options menu for size, opacity, original, copy and pause |
| `EventRow` | Original (optional) over translation. Text is selectable. Layout direction follows each language. |

## Writing

Sentence case. Plain verbs: "Start translating", "Stop", "Download for offline use", "Sign out all browsers". Errors say what happened and what to do ("Wrong password. 4 tries left before a pause."). Limits are stated plainly ("Screen and app-audio capture need a physical iPhone"), never hidden. No exclamation marks, no "Oops", no marketing in the interface.

## Right-to-left and multilingual

Each text view sets its layout direction from its own language (`LayoutDirection.direction(for:)`), so an Arabic translation is right-aligned inside an English interface. The interface itself mirrors under a right-to-left locale. Icons use `chevron.forward`, not `.right`. The dashboard sets `dir` per line and falls back to Noto fonts for Devanagari, Arabic and CJK.

## App icon

The chosen concept is **A, the split disc**: a disc cut by the seam, with the halves slightly offset, as one meaning carried across into another. Light, dark and tinted variants live in `Assets.xcassets/AppIcon`. The rejected concepts are B (stacked bars, which read as a menu) and C (an arch, too close to generic "connect" glyphs), in `docs/icon-concepts/`.
