# CHOPSHOP

**Pull a song apart. Make it your own.**

CHOPSHOP is a native iPhone music app for separating stems, shifting pitch, and changing playback speed. Your library is made of tracks: add a song, open the player, and start listening.

## What it does

- **Four-stem separation** — split a recording into vocals, drums, bass, and other instruments with HTDemucs running on your iPhone.
- **Independent pitch and speed** — shift pitch from −12 to +12 semitones and change speed from 0.5× to 2×. Slow a song down without lowering its pitch.
- **Stem mixing** — adjust levels, mute or solo parts, and switch between the original recording and your stem mix.
- **YouTube imports** — search YouTube or paste a YouTube / YouTube Music video link. Extraction runs locally on the phone, with no API key or Mac companion.
- **Files imports** — bring in existing audio recordings through the system file picker.
- **Full-song playback** — seek through a track, jump forward or back, and control playback from the Lock Screen or Control Center.
- **A local track library** — tracks, stems, and edits stay on the device. The most recently opened track is restored on launch.
- **Duo layouts** — native adaptive arrangements for the inner display, with a compact player on smaller displays.

No pads, sequencer, or project setup. Just tracks.

## Getting started

### Requirements

- A Mac with **Xcode 27.1 or newer**. Device builds have been checked with Xcode 27.2.
- **iOS 26 or newer**. Native Duo arrangements use iOS 27.1+ APIs.
- Python 3 to fetch the stem model.
- An Apple development signing team to install on a physical iPhone.

### Build the app

```sh
git clone https://github.com/shadman-a/CHOPSHOP.git
cd CHOPSHOP
python3 Scripts/fetch_stem_model.py
open ChopShop.xcodeproj
```

In Xcode, select the **ChopShop** scheme, choose your signing team under **Signing & Capabilities**, and select your iPhone or simulator as the run destination.

The model fetch script downloads a pinned FP32 HTDemucs Core ML package and checks its SHA-256 hashes. Model weights are deliberately excluded from Git; they must be fetched before building the app. The package is bundled into the app, so separation works offline after installation.

### Use it

1. Tap **+** to add a song from YouTube or Files.
2. Open a track and press **Play**.
3. Adjust **Pitch** and **Speed** independently.
4. Tap **Separate stems** to start an on-device split.
5. Use the stem mixer to isolate or rebalance the parts.

Playback is configured to continue when the screen is locked or you switch apps. Stem separation and YouTube downloads can continue after locking the screen or switching apps when iOS grants a continued processing task. iOS shows progress and cancellation in a system Live Activity. Force-quitting stops the job, and iOS can end it under resource pressure. If background time is unavailable, the app asks you to keep it open. Background-compatible splits use the CPU and can be slower.

## YouTube downloader status

**YouTube import is experimental.** Some downloads have stalled on physical iPhones. The latest audio-only extraction and transfer changes still need end-to-end confirmation on device; successful Mac integration checks do not establish that the phone issue is resolved.

The importer uses a local, modified copy of [YouTubeKit](https://github.com/alexeichhorn/YouTubeKit). It prepares AAC audio without processing unused video formats, retries eligible failures with fresh stream URLs, validates downloaded audio, and reports transferred megabytes. Unknown file sizes show an indeterminate indicator. Cancellation and preparation/transfer timeouts prevent an endless wait in the UI.

Downloads are limited to **150 MB**; imported recordings are limited to **30 minutes**. Private, members-only, age-restricted, and otherwise unavailable recordings may not be importable. Use recordings you have permission to download and process.

## Under the hood

| Area | Implementation |
| --- | --- |
| Interface | SwiftUI and Observation |
| Track library | SwiftData metadata and local audio files |
| Playback | AVAudioEngine with synchronized file-player nodes |
| Pitch and speed | One shared AVAudioUnitTimePitch after the mixer |
| Stem separation | Core ML HTDemucs, chunked inference, overlap-add reconstruction |
| Waveforms | Cached peaks computed with Accelerate |
| System controls | AVAudioSession, MPNowPlayingInfoCenter, and remote playback commands |
| YouTube import | Native local extraction through the vendored YouTubeKit package |

`Workspace` coordinates imports, storage, separation, and playback. `TrackPlayer` streams the original and four aligned stems from disk through a shared effects unit. Audio file preparation and inference run outside the UI's audio callbacks.

Legacy sampler fields remain in stored payloads so older libraries can still be read; those controls are no longer part of the app.

## Development checks

Run the core audio and storage tests:

```sh
swift test
```

Run the vendored JSON parsing regression tests:

```sh
swift test --package-path Vendor/YouTubeKit --filter JSONExtractionTests
```

Run an opt-in network check against a public video:

```sh
swift run --package-path Integration/YouTubeProbe Probe \
  'https://www.youtube.com/watch?v=p2uB0E88rE0'
```

The probe uses the app's downloader and conversion sources, then removes its temporary audio. It is a development harness, not a runtime dependency of the iPhone app.

Core tests cover audio conversion, waveform generation, real pitch/speed output, saved-track compatibility, frame-count recovery, and spectral reconstruction. Full model/reference tests require additional fixtures and are skipped when those fixtures are absent. See [model validation](Docs/ModelValidation.md) and [track cleanup validation](Docs/TrackCleanupValidation.md) for details.

## Repository layout

```text
ChopShop/
  Audio/           Playback, effects, conversion, and Demucs DSP
  Models/          Track payloads, persistence, and workspace state
  Services/        Stem separation and YouTube imports
  Views/           Track player, library, and discovery UI
Configuration/     App configuration
Scripts/           Model download and validation utilities
Tests/             Core audio and storage tests
Integration/       Opt-in YouTube download probe
Vendor/YouTubeKit/ Local extraction dependency and patches
Docs/              Validation notes and third-party notices
```

## Credits

Stem separation uses [Demucs](https://github.com/facebookresearch/demucs) and the [TrevorJS HTDemucs Core ML conversion](https://huggingface.co/TrevorJS/htdemucs-CoreML). DSP work includes adaptations from [demucs-coreml-ios](https://github.com/tsyrenov1987/demucs-coreml-ios).

Third-party license notices are included in [Docs/ThirdParty](Docs/ThirdParty), [the app resources](ChopShop/Resources/ThirdParty), and [Vendor/YouTubeKit/LICENSE](Vendor/YouTubeKit/LICENSE). Local extractor changes are documented in [CHOPSHOP-PATCHES.md](Vendor/YouTubeKit/CHOPSHOP-PATCHES.md).
