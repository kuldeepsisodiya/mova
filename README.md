<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/hero-dark.png">
  <img src="docs/assets/hero-light.png" alt="Mova: live translation for what your iPhone shows and says. A Chinese sentence above a short line, with its English translation below." width="100%">
</picture>

# Mova

**Beyond language.** Mova translates what your iPhone shows and says, live. It reads text on the screen and listens to speech, then translates both on your own devices. No account, no API key, no cloud.

It comes as two apps in one Xcode project:

- **Mova for Mac** mirrors your iPhone to the Mac and translates it there, with a clean feed for OBS.
- **Mova for iPhone** translates the room, other apps and photos on the phone itself.

> [!NOTE]
> Mova is an engineering build. Mova for Mac has been used with a real iPhone. The iPhone app compiles, and 51 automated tests pass, but its live screen and app-audio capture **haven't been run on a physical iPhone yet**. [TEST_REPORT.md](TEST_REPORT.md) says exactly what was checked.

## Contents

- [Features](#features)
- [Installation](#installation)
- [Usage](#usage)
- [Streaming with OBS](#streaming-with-obs)
- [Configuration](#configuration)
- [Troubleshooting](#troubleshooting)
- [Development](#development)
- [Contributing](#contributing)
- [License](#license)
- [Documents](#documents)

## Features

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/how-it-works-dark.png">
  <img src="docs/assets/how-it-works-light.png" alt="How it works: the iPhone mirrors over AirPlay or USB to Mova for Mac, which translates the screen and speech and sends them to the transcript, the Mova Feed window for OBS, and subtitles." width="100%">
</picture>

### Mova for Mac

- **Screen translation.** Reads the iPhone's screen and lays translations over it, in about 0.1 s per read.
- **Speech translation.** Listens to the iPhone's sound and translates speech as it's spoken, with a live line and the finished sentence.
- **Three ways to connect.** Mova's own AirPlay receiver (wireless), a USB cable, or the Mac's built-in AirPlay Receiver.
- **Only the language you choose.** Pick a source language and text in any other language is left alone.
- **Transcript.** Every screen and speech line, to copy, save or clear.
- **OBS output.** A Mova Feed window that's always available to capture, plus subtitle and feed Browser Sources.
- **Extras.** Read translations aloud, keep Mova above other windows, save a translated screenshot.

### Mova for iPhone

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/iphone-dark.png">
  <img src="docs/assets/iphone-light.png" alt="Three iPhone screens: a live conversation translated from Japanese, a floating translation window over a Korean chat, and translated signs in a photo." width="100%">
</picture>

| Feature | Status |
|---|---|
| Translate a photo or screenshot (Vision OCR with a translated overlay) | Built. OCR checked in the Simulator. |
| Translate copied text | Built |
| Live microphone translation (SpeechAnalyzer, SFSpeechRecognizer fallback) | Built, needs a device |
| Live screen translation, iOS 27 (ScreenCaptureKit) | Built, experimental, needs a device |
| Other apps on iOS 26 (ReplayKit broadcast) | Built, experimental. Translations appear when you return to Mova. |
| Live app-audio translation, iOS 27 | Built, experimental, needs a device |
| Instant, Intelligence (Foundation Models) and Automatic modes | Built. Intelligence falls back to Instant. |
| Floating subtitle window | Built |
| Browser dashboard on `127.0.0.1:8765` | Built, tested end to end |
| Rolling history, 15 minutes by default | Built and tested |
| Siri, Shortcuts and the Action Button | Built |
| Live Activity, Control Center, Share extension, LAN over TLS | **Not built.** See [PROGRESS.md](PROGRESS.md). |

## Installation

### Mova for Mac

You need a Mac with Apple silicon and macOS 26 or later.

**From the DMG:**

1. Download `Mova.dmg` from the latest release and open it.
2. Drag **Mova** into **Applications**.
3. The first time, Control-click Mova in Applications and choose **Open**. The app isn't notarized by Apple yet, so macOS asks once. If it still won't open, go to **System Settings › Privacy & Security** and click **Open Anyway**.

**From source** (needs Xcode 27.2 or later). Get the code (use this repository's address), then build and open the app:

```bash
git clone https://github.com/kuldeepsisodiya/mova.git && cd mova
```

```bash
xcodebuild -project Mova.xcodeproj -scheme MovaMac -configuration Release -derivedDataPath build/mac build
```

```bash
open build/mac/Build/Products/Release/Mova.app
```

The AirPlay receiver is a prebuilt library in the repo, so no other tools are needed. To rebuild it, see [Development](#development).

### Mova for iPhone

<img src="docs/assets/ipa-release.png" alt="Mova.ipa: the iPhone app, ready to install with your own Apple ID." width="100%">

You need iOS 26 or later. Live screen and app-audio capture need iOS 27.

**From the IPA:**

1. Download `Mova.ipa` from the latest release.
2. Install it with a sideloading tool such as [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io), signed with your own Apple ID.
3. On the iPhone, open **Settings › General › VPN & Device Management** and trust your Apple ID.

With a free Apple ID the app has to be signed again every 7 days.

**From source:** open `Mova.xcodeproj`, add your Apple ID in **Xcode › Settings › Accounts**, pick a team for the **Mova** target and run it on your iPhone. If `app.mova.Mova` is taken, change the bundle identifier and the App Group `group.app.mova.Mova`. [PROGRESS.md](PROGRESS.md#device-setup-and-testflight) has the full steps.

## Usage

### Translate your iPhone on the Mac

1. Open Mova for Mac.
2. Connect the iPhone in one of three ways:
   - **Wireless:** on the iPhone open Control Center › Screen Mirroring and pick **Mova (your Mac's name)**. Mova switches to it and starts by itself.
   - **Cable:** plug the iPhone in, unlock it, tap **Trust**, choose **USB** in Mova and press **Start** (⌘R).
   - **Mac's AirPlay Receiver:** mirror to the Mac itself, choose **Mac AirPlay** and press **Start**.
3. Pick the languages in the control bar. **Detect** works out the source language for you.

Translations appear over the iPhone picture and in the transcript on the right. At the top of the transcript:

- **Screen** and **Speech** turn each kind of translation on or off.
- The trash button clears the transcript.

### Translate on the iPhone

Open Mova, choose the languages and tap **Start translating**. Use the microphone for conversations, or translate other apps' screens and sound. To translate a photo or screenshot, tap **Translate a photo or screenshot** on the Translate tab.

To try the interface in the Simulator, launch a Debug build with `-MovaDemo`. It plays a short scripted English to Hindi conversation through the real pipeline, labelled **Demo**:

```bash
xcrun simctl launch booted app.mova.Mova -MovaDemo
```

### The iPhone's browser dashboard

1. In Mova, open **Settings › Browser dashboard** and turn it on. A password is shown once, so save it.
2. Open `http://127.0.0.1:8765` in Safari on the same iPhone, or on the Mac when you use the Simulator.
3. Enter the password to see the live translation and recent history.

The dashboard stores nothing in the browser. LAN access is off by default. When on, it's plain HTTP and labelled **not encrypted**.

## Streaming with OBS

Mova for Mac gives OBS three sources. All of them come from this Mac only.

| You want | Add in OBS | Address or window |
|---|---|---|
| The iPhone picture, clean | **macOS Screen Capture** › Window | **Mova Feed** |
| The iPhone picture, as a web page | **Browser** | `http://127.0.0.1:7351/feed` |
| Subtitles on a clear background | **Browser** | `http://127.0.0.1:7351/?style=bar&size=46` |

**Mova Feed** is always there while Mova runs, so you don't open anything first. The window sits just outside your displays, where it covers nothing and OBS still gets every frame. It's a fixed iPhone size and turns with the phone. To look at it, click the feed button over the iPhone. Closing it moves it back out of sight, and OBS keeps capturing either way, even with Mova's main window closed.

Options for the Browser Sources:

| Address | Option | Effect |
|---|---|---|
| `/feed` | `?bg=green` | Green screen behind the iPhone |
| `/feed` | `?translations=0` | The picture without translations |
| `/` | `style=bar`, `outline` or `box` | Subtitle look |
| `/` | `original=1` | Show the source text too |
| `/` | `align=left` | Left-aligned subtitles |
| `/` | `hold=6` | Fade a line after 6 seconds |
| `/` | `demo=1` | A sample line while you place it |

Copy ready-made addresses from **Settings (⌘,) › Streaming**.

## Configuration

### Mac keyboard shortcuts

| Action | Shortcut |
|---|---|
| Start or stop | ⌘R |
| Hold translation (stop reading, keep the picture) | ⇧⌘T |
| Translate screen text on or off | ⌥⌘1 |
| Translate speech on or off | ⌥⌘2 |
| Clear transcript | ⇧⌘⌫ |
| Translations over the iPhone | ⇧⌘O |
| Read new translations aloud | ⇧⌘L |
| Keep Mova above other windows | ⌥⌘F |
| Save translated screenshot | ⇧⌘S |
| Copy history | ⇧⌘C |
| Settings | ⌘, |

### Mac settings

- **AirPlay name:** the name the iPhone shows under Screen Mirroring, **Mova (your Mac's name)** at first. Change it on the AirPlay connect screen (click the name), from the source menu or **Translation › Rename AirPlay receiver…**, or in Settings › General. **Use default** puts the original back.
- **Source language:** with a language chosen, only text and speech in it are translated. With **Detect**, everything not already in your target language is translated.
- **Speech:** the first time, macOS downloads the speech model for the language. Speech needs Mova's receiver or a cable, because the Mac's AirPlay Receiver doesn't share its sound.
- **Sound:** the iPhone's sound plays on the Mac, with a volume slider and mute.
- **Languages:** download them from the button Mova shows, or in System Settings › General › Language & Region › Translation Languages.
- **History:** kept in memory for 15 minutes and never written to disk.

### Mac permissions

| Permission | Why |
|---|---|
| Local network | Mova's AirPlay receiver |
| Camera | Reading the iPhone over a cable (macOS treats its screen as a camera) |
| Microphone | Hearing the iPhone's sound over a cable. Nothing is recorded. |
| Speech recognition | Translating speech |
| Screen recording | Only for the Mac's built-in AirPlay Receiver |

## Troubleshooting

| Problem | Fix |
|---|---|
| Mova isn't listed under Screen Mirroring | Look for the name shown on Mova's AirPlay screen, which you may have renamed. Keep Mova open, and put the iPhone and Mac on the same Wi-Fi. Allow local network access if macOS asks. |
| The iPhone isn't listed under USB | Unlock the iPhone and tap **Trust**. Webcams and Continuity Camera aren't listed on purpose. |
| Speech isn't translated | Use Mova's receiver or a cable, and check **Speech** is on in the transcript. |
| English is translated into English | Pick the source language instead of **Detect**. |
| A language says it needs a download | Press **Download**, or add it in System Settings › Translation Languages. |
| OBS shows a black Mova Feed | Start translating in Mova. The feed is black while nothing is mirrored. |

## Development

```bash
xcodebuild -project Mova.xcodeproj -scheme Mova -destination 'platform=iOS Simulator,name=iPhone 16 (Mova)' test
```

The project has no third-party Swift packages. Release builds compile the demo mode out.

### AirPlay receiver library

Mova's AirPlay receiver is built on [UxPlay](https://github.com/FDH2/UxPlay) in `Vendor/UxPlay`. `Vendor/UxPlayLib/CMakeLists.txt` compiles it. To rebuild it after updating UxPlay (needs CMake and Homebrew's OpenSSL 3 and libplist):

```bash
cmake -S Vendor/UxPlayLib -B Vendor/UxPlayLib/build -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_BUILD_TYPE=Release && cmake --build Vendor/UxPlayLib/build -j 8
```

Then combine the five static libraries with `libcrypto.a` and `libplist-2.0.a` into `Vendor/UxPlayLib/libmova_uxplay.a` with `libtool -static`.

### Making the DMG

```bash
Packaging/dmg/make-dmg.sh
```

It builds Mova for Mac and writes `build/Mova.dmg`, with a drag-to-Applications window drawn from `Packaging/dmg/background.html`. It needs Google Chrome to draw the background. The first run asks to let your terminal control Finder, which lays out the window. Pass `--no-build` to pack the last build as it is.

### Repository artwork

The images in [docs/assets](docs/assets) are made from HTML in `docs/assets/src`, in Mova's own type and colours. Edit the HTML, then render them again (needs Google Chrome):

```bash
docs/assets/src/render.sh
```

`social-preview.png` (1280×640) is for **Settings › General › Social preview** on GitHub. Use `ipa-release.png` at the top of a release that ships `Mova.ipa`.

## Contributing

Issues and pull requests are welcome. Before you open a pull request:

1. Run the tests and build both apps.
2. Follow the writing and design rules in [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md): plain verbs, sentence case, no marketing in the interface.
3. Describe what you checked on a real device, and what you couldn't.

## License

Mova is licensed under the [GNU General Public License v3.0](LICENSE). You can use, change and share it, but anything you distribute that's built from it must be GPL-3.0 too, with its source available.

Mova for Mac includes [UxPlay](https://github.com/FDH2/UxPlay), which is also GPL-3.0 (`Vendor/UxPlay/LICENSE`). It's linked with OpenSSL 3 (Apache-2.0) and libplist (LGPL-2.1), both GPL-3.0 compatible.

## Documents

| Document | What's in it |
|---|---|
| [FEASIBILITY.md](FEASIBILITY.md) | SDK findings and what each iOS version allows |
| [ARCHITECTURE.md](ARCHITECTURE.md) | Modules, data flow and concurrency |
| [PRIVACY.md](PRIVACY.md) | What is kept, where, for how long, and how it's deleted |
| [TEST_REPORT.md](TEST_REPORT.md) | What was tested, results and measurements |
| [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md) | Tokens, type, components and icon |
| [DESIGN_REVIEW.md](DESIGN_REVIEW.md) | Screenshot review findings and fixes |
| [PROGRESS.md](PROGRESS.md) | What's done, what's next, and device and TestFlight steps |
