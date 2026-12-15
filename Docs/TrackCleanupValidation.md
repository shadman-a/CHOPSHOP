# Track-focused cleanup validation — 2026-12-09

## Scope

Replaced Discover/Sample/Create/Export navigation with a track library, full-song transport, independent pitch and speed controls, and a four-stem mixer. Removed pads, chopping, sequencer, bookmark, and export views. Existing SwiftData records and audio directories are preserved; optional pitch/rate fields maintain payload compatibility. Each successful import creates a new track; failed imports leave the current track intact.

## Automated audio and compatibility checks

`swift test --scratch-path /tmp/chopshop-track-core-tests` passed: 12 executed checks and 3 optional model/reproduction checks skipped because their external fixtures were not supplied. The new tests render actual AVAudioUnitTimePitch output offline and verify:

- 0.5× and 2× speed preserve a 440 Hz tone while changing duration.
- +12 and −12 semitone shifts produce 880 Hz and 220 Hz respectively.
- Pitch/rate settings survive JSON round trips, and older payloads without them still decode.

The existing STFT reconstruction and canonical import/waveform checks pass. No inference algorithm or model weights changed in this cleanup.

## YouTube download

Upgraded YouTubeKit from `7f75a2299dc329c0b7855afb25d47663a02855cb` to `7618e15c0fe10c8b0aff86b7241cd90cbe447f35`. This includes upstream [Unicode-safe JSON extraction](https://github.com/alexeichhorn/YouTubeKit/commit/1bca0b6), watch-page fallback, and player timestamp fixes. All three upstream JSON extraction regression tests passed.

The app's exact downloader and conversion sources passed the opt-in native Swift integration probe for the user-reported video `p2uB0E88rE0`: 1,389,342 downloaded bytes, 3,780,608 canonical stereo frames, and 8,186 waveform bins. Temporary downloaded audio was deleted. This is a Mac-hosted test of the same native Swift service; it does not imply a separate Mac downloader in the app.

Added fresh extraction retries, alternate AAC stream candidates, transfer status/size/type validation, playable audio validation, cancellation, request/resource timeouts, and user-facing failure messages. The production service still explicitly uses local extraction on iPhone, without an API key or remote extraction server.

## Builds and device installation

The final iOS device build passed. The final app was installed and launched successfully on the paired physical iPhone. The built Info.plist includes `UIBackgroundModes = [audio]`. Normal launch preserves the existing library and does not autoplay.

The Duo simulator build passed. Runtime UI/background verification is separate from compilation.

## Background playback implementation

TrackPlayer uses AVAudioSession's playback category, streamed file nodes, and a shared time/pitch unit. App lifecycle transitions save metadata without stopping playback. MPNowPlayingInfoCenter publishes title, duration, position and rate; remote commands support play, pause and seeking. Stem separation remains foreground-only and cancels between chunks when the app becomes inactive.

Apple references: [AVAudioUnitTimePitch](https://developer.apple.com/documentation/avfaudio/avaudiounittimepitch), [MPNowPlayingInfoCenter](https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter).

## Subsequent fixes and current publication status

A simulator check exposed buffered WAV lengths being reported before finalization. Imports now count written PCM frames directly, and track loading recovers the authoritative source length from disk before checking stem alignment. The expanded core suite passed 13 executed checks, with 3 optional fixture-dependent checks skipped.

YouTubeKit is now vendored from the revision above with an audio-only extraction path; see `Vendor/YouTubeKit/CHOPSHOP-PATCHES.md`. Transfers explicitly own delegate completion, display received megabytes, and use indeterminate progress when a total length is unavailable. Extraction has a cancellation-aware deadline independent of non-cooperative dependency tasks. These latest changes still require complete physical-device download verification. Earlier Mac probe results are historical and do not confirm that the reported iPhone stall is fixed.
