<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/hero-dark.svg">
  <img src="docs/assets/hero-light.svg" alt="Mova: live translation for what your iPhone shows and says. Sentences in Chinese, Japanese and Korean appear one at a time, each followed by its English translation." width="100%">
</picture>

[![Latest release](https://img.shields.io/github/v/release/kuldeepsisodiya/mova?label=release&color=30d158)](https://github.com/kuldeepsisodiya/mova/releases/latest)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-black)
![iOS 26 or later](https://img.shields.io/badge/iOS-26%2B-black)
[![GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-black)](LICENSE)

**[Download](https://github.com/kuldeepsisodiya/mova/releases/latest)** &nbsp;&nbsp; **[Features](#features)** &nbsp;&nbsp; **[Use it with OBS](#streaming-with-obs)** &nbsp;&nbsp; **[Report a problem](#report-a-problem)**

</div>

# Mova

Mova translates what your iPhone shows and says, live. It reads the text on the screen and listens to speech, then translates both on your own devices. No account, no API key, no cloud.

<img src="docs/assets/mova-demo.webp" alt="Mova for Mac translating three Chinese screens into English: a chat, a menu and a train notice. Each translation appears over the iPhone picture and in the transcript beside it." width="100%">

<p align="center"><sub>Mova for Mac at normal speed, reading sample screens. The translations are its own.</sub></p>

It comes as two apps:

- **Mova for Mac** mirrors your iPhone to the Mac and translates it there, with a clean feed for OBS.
- **Mova for iPhone** translates conversations, other apps and photos on the phone itself.

> [!NOTE]
> Mova for Mac has been used with a real iPhone. The iPhone app is an early build: its live screen and app-audio capture **haven't been run on a physical iPhone yet**.

## Contents

- [New in 0.2](#new-in-02)
- [Features](#features)
- [Installation](#installation)
- [Usage](#usage)
- [Streaming with OBS](#streaming-with-obs)
- [Configuration](#configuration)
- [Privacy](#privacy)
- [Troubleshooting](#troubleshooting)
- [Report a problem](#report-a-problem)
- [Development](#development)
- [Contributing](#contributing)
- [License](#license)

## New in 0.2

- **Glossary:** choose how names and words are translated.
- **One area:** translate only the subtitles, or only the chat.
- **Freeze:** stop the picture, zoom in and read.
- **Starts by itself** when an iPhone is on the cable.
- **OBS gets the same picture as the preview**, even while Mova is minimized.
- **The same text is translated once**, not again each time it's read.
- **Much less CPU:** about a third of what it was on a still screen, and half on a moving one.
- **Fixes:** the last change before a screen goes still is always read, Stop always stops, Freeze works every time, and the USB choice stays chosen.

## Features

<img src="docs/assets/mova-iphone.webp" alt="Mova for Mac showing a real iPhone over a USB cable, with the languages, Stop, Hold, Freeze and transcript controls." width="100%">

<p align="center"><sub>A real iPhone over a USB cable.</sub></p>

### Mova for Mac

**Translate**

| Feature | What it does |
|---|---|
| Screen translation | Reads the iPhone's text in 0.1 to 0.2 s and translates it |
| Speech translation | Translates what's said in the iPhone's sound: a live line, then the finished sentence |
| Translations over the iPhone | Puts each translation where the original text is. Turn it on with ⇧⌘O. |
| Detect language | Works out the source language for you |
| Only the language you choose | Pick a source language and text in any other language is left alone |
| Glossary | Choose how names and words are translated, for screen text and speech |
| One area | Draw a box and only that part is translated. Upright and sideways each keep their own. |
| Read aloud | Speaks new translations |

**See and control**

| Feature | What it does |
|---|---|
| Freeze | Stops the picture with its translations, so you can zoom in and read |
| Hold | Keeps showing the iPhone, but pauses translation |
| Transcript | Every line once, newest first, to copy, save as text or clear |
| Translated screenshot | Saves the screen with its translations as a picture |
| Subtitle window | The latest translation in a window of its own |
| Keep Mova in front | Stays above a game or video in another window |
| iPhone sound | Plays on the Mac, with volume and mute |
| Live readings | How fast each picture is shown, read and translated |

**Connect**

| Feature | What it does |
|---|---|
| Wireless | Mova is its own AirPlay receiver: choose it under Screen Mirroring and it starts |
| USB cable | Starts by itself when you plug the iPhone in |
| Mac's AirPlay Receiver | Works with the one built into macOS too |
| AirPlay name | Change the name your iPhone sees |

**Stream**

| Feature | What it does |
|---|---|
| Mova Feed | A clean iPhone picture that OBS can always capture, without Mova's controls |
| Browser feed | The same picture as a web page, with an optional green screen |
| Subtitles | A Browser Source with a clear background, in three styles and any size |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/how-it-works-dark.png">
  <img src="docs/assets/how-it-works-light.png" alt="How it works: the iPhone mirrors over AirPlay or USB to Mova for Mac, which translates the screen and speech and sends them to the transcript, the Mova Feed window for OBS, and subtitles." width="100%">
</picture>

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
| Live Activity, Control Center, Share extension, LAN over TLS | **Not built.** |

## Installation

### Mova for Mac

You need a Mac with Apple silicon and macOS 26 or later.

**From the DMG:**

1. Download `Mova.dmg` from the [latest release](https://github.com/kuldeepsisodiya/mova/releases/latest) and open it.
2. Drag **Mova** into **Applications**.
3. The first time, Control-click Mova in Applications and choose **Open**. The app isn't notarized by Apple yet, so macOS asks once. If it still won't open, go to **System Settings › Privacy & Security** and click **Open Anyway**.

**From source** (needs Xcode 27.2 or later). Get the code, then build and open the app:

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

1. Download `Mova.ipa` from the [latest release](https://github.com/kuldeepsisodiya/mova/releases/latest).
2. Install it with a sideloading tool such as [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io), signed with your own Apple ID.
3. On the iPhone, open **Settings › General › VPN & Device Management** and trust your Apple ID.

With a free Apple ID the app has to be signed again every 7 days.

**From source:** open `Mova.xcodeproj`, add your Apple ID in **Xcode › Settings › Accounts**, pick a team for the **Mova** target and run it on your iPhone. If `app.mova.Mova` is taken, change the bundle identifier and the App Group `group.app.mova.Mova`. If you change them, change `BroadcastShared` in `Shared/BroadcastHandoff.swift` to match.

## Usage

### Translate your iPhone on the Mac

1. Open Mova for Mac.
2. Connect the iPhone in one of three ways:
   - **Wireless:** on the iPhone open Control Center › Screen Mirroring and pick **Mova**. Mova switches to it and starts by itself.
   - **Cable:** plug the iPhone in, unlock it, tap **Trust**, and Mova starts by itself. To start by hand instead, turn off **Start when an iPhone is plugged in** in Settings.
   - **Mac's AirPlay Receiver:** mirror to the Mac itself, choose **Mac AirPlay** and press **Start**.
3. Pick the languages in the control bar. **Detect** works out the source language for you.

Translations appear in the transcript on the right. Press ⇧⌘O to show them over the iPhone too. At the top of the transcript:

- **Screen** and **Speech** turn each kind of translation on or off.
- The trash button clears the transcript.

To fix a name Mova gets wrong, right-click its line and choose **Add to glossary…**, keep only the name, and type your translation. To translate just the subtitles or the chat, press ⇧⌘A and drag a box around them. **Whole screen** goes back.

To look at something closely, press ⇧⌘F to freeze the picture, then pinch or press ⌘+ to zoom. Press ⇧⌘F again to go back to live.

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

**Mova Feed** is always there while Mova runs, so you don't open anything first. Choose how it works in Settings › General › Windows:

- **Mova Feed matches the preview** (default): OBS gets the same picture as Mova's preview, at the same size and without Mova's controls. Resizing Mova resizes it in OBS. While Mova is minimized or closed, OBS keeps getting the picture.
- **Off:** the feed is a fixed iPhone size, whatever you do with Mova's window. To look at it, click the feed button over the iPhone.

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
| Freeze or unfreeze | ⇧⌘F |
| Zoom a frozen picture in, out, or to fit | ⌘+, ⌘-, ⌘0 |
| Translate screen text on or off | ⌥⌘1 |
| Translate speech on or off | ⌥⌘2 |
| Translate only one area | ⇧⌘A |
| Add to glossary | ⇧⌘G |
| Clear transcript | ⇧⌘⌫ |
| Translations over the iPhone | ⇧⌘O |
| Read new translations aloud | ⇧⌘L |
| Keep Mova above other windows | ⌥⌘F |
| Save translated screenshot | ⇧⌘S |
| Copy history | ⇧⌘C |
| Settings | ⌘, |

### Mac settings

- **AirPlay name:** the name the iPhone shows under Screen Mirroring, **Mova** at first. Change it on the AirPlay connect screen (click the name), from the source menu or **Translation › Rename AirPlay receiver…**, or in Settings › General. **Use default** puts the original back.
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

## Privacy

- Reading, listening and translating happen on your Mac or iPhone. Mova has no server, account, ads or analytics.
- macOS and iOS download language models from Apple when you ask for them. Your text isn't part of that.
- On the Mac, the transcript stays in memory for 15 minutes. Mova writes it to disk only when you save it. Your glossary and settings are saved on the Mac.
- On the iPhone, history lasts 15 minutes unless you choose otherwise. Longer history is encrypted on the device.
- The OBS pages are served on `127.0.0.1`, so only your own Mac can open them.

## Troubleshooting

| Problem | Fix |
|---|---|
| Mova isn't listed under Screen Mirroring | Look for the name shown on Mova's AirPlay screen, which you may have renamed. Keep Mova open, and put the iPhone and Mac on the same Wi-Fi. Allow local network access if macOS asks. |
| The iPhone isn't listed under USB | Unlock the iPhone and tap **Trust**. Webcams and Continuity Camera aren't listed on purpose. |
| Speech isn't translated | Use Mova's receiver or a cable, and check **Speech** is on in the transcript. |
| English is translated into English | Pick the source language instead of **Detect**. |
| A language says it needs a download | Press **Download**, or add it in System Settings › Translation Languages. |
| The iPhone shows 9:41 and a full battery | iOS does this whenever its screen is captured over a cable. Mirror wirelessly to see the real time. |
| The OBS page doesn't open | Another app is using port 7351. Mova says so in Settings › Streaming and connects once the port is free. |
| OBS shows a black Mova Feed | Start translating in Mova. The feed is black while nothing is mirrored. |

## Report a problem

Found a bug, or want something added? **[Open an issue](https://github.com/kuldeepsisodiya/mova/issues/new)** and I'll fix it as soon as I can.

It helps to include:

- what you did, what happened and what you expected
- your Mova, macOS and iOS versions
- how the iPhone is connected: wireless, cable or the Mac's AirPlay Receiver
- a screenshot, with anything private covered

## Development

```bash
xcodebuild -project Mova.xcodeproj -scheme Mova -destination 'platform=iOS Simulator,name=iPhone 16 (Mova)' test
```

The project has no third-party Swift packages. Release builds compile the demo mode out.

### Checking Mova for Mac

Mova can test itself on a made-up iPhone screen, with no iPhone connected. Each check opens a Mova window, prints `PASS` or what failed, and quits. `words` and `edges` need English and Spanish downloaded.

```bash
build/mac/Build/Products/Release/Mova.app/Contents/MacOS/Mova -MovaBenchmark edges -mac.source en -mac.target es -mac.obs YES
```

Use `words` for the glossary, areas and repeated text, `freeze` for Freeze, and `edges` for still screens, glossary changes while frozen, and Stop. To measure CPU and energy use:

```bash
Packaging/benchmark.sh build/mac/Build/Products/Release/Mova.app
```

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

The images in [docs/assets](docs/assets) are made from the files in `docs/assets/src`, in Mova's own type and colours. Edit them, then render them again (needs Google Chrome):

```bash
docs/assets/src/render.sh
```

`mova-demo.webp` is a recording of `-MovaBenchmark screens`, which plays pictures of `screens.html`.

`social-preview.png` (1280×640) is for **Settings › General › Social preview** on GitHub. Use `ipa-release.png` at the top of a release that ships `Mova.ipa`.

## Contributing

Issues and pull requests are welcome. Before you open a pull request:

1. Run the tests and build both apps.
2. In the interface, use plain verbs and sentence case, and no marketing.
3. Describe what you checked on a real device, and what you couldn't.

## License

Mova is licensed under the [GNU General Public License v3.0](LICENSE). You can use, change and share it, but anything you distribute that's built from it must be GPL-3.0 too, with its source available.

Mova for Mac includes [UxPlay](https://github.com/FDH2/UxPlay), which is also GPL-3.0 (`Vendor/UxPlay/LICENSE`). It's linked with OpenSSL 3 (Apache-2.0) and libplist (LGPL-2.1), both GPL-3.0 compatible.
