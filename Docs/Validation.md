> Historical notes from the original sampler implementation. The current app focuses on tracks; see [README](../README.md) and [track cleanup validation](TrackCleanupValidation.md).

# Validation record

November 13, 2026. Xcode 27.1, Swift 6, macOS 26.6.2, Apple Silicon.

## Automated core tests

`swift test --scratch-path /tmp/chopshop-swift-tests` — 13 tests pass with the model/reference and full-recording environment variables:

1. Uneven frame selections partition into eight adjacent regions with no gaps or lost frames; too-short selections are rejected.
2. Pattern impulses land at their exact step frame at noninteger frames-per-beat tempo; one-shot tails wrap correctly and muted tracks are silent.
3. Octave varispeed has the expected duration and reverse uses the correct source positions.
4. A real 48 kHz mono CAF converts to 44.1 kHz stereo, preserves channel alignment, and produces cached nonzero waveform peaks.
5. SwiftData payload round trip preserves region frames, pitch, steps, stems references and tempo.
6. Three-bar WAV export matches the prepared playback PCM within 24-bit quantization tolerance; AAC export opens as playable stereo audio with AVAudioFile.
7. A project is written to a disk-backed SwiftData store, reopened in a fresh container, and its saved pad is rendered from the durable local audio file with its edits intact.

8. Streamed region export spans multiple I/O blocks and preserves exact start/end frames and stereo sample positions.

9. Demucs STFT roundtrip matches its FFT and overlap conventions.
10. Real Core ML CPU/GPU output matches independently generated original PyTorch stems, with every stem exceeding the 50 dB reference threshold.
11. Chunked separation writes four aligned Float32 files, reports actual progress, reuses byte-identical cache files and cleans up canceled jobs.
12. Existing project JSON without stem mixer settings decodes without losing the session.

13. The actual recording from an interrupted user split completes all 11 chunks with four aligned files.

The test-fixture recording is synthetic PCM generated for verification, never a decorative waveform or substituted separation result.

## Builds

- iOS Simulator Debug build: passed, no compiler warnings in the latest recorded build.
- Generic physical iOS Debug build with `CODE_SIGNING_ALLOWED=NO`: passed. This verifies device compilation, not signing or physical execution.
- Swift 6 strict concurrency enabled. iOS deployment target 26.0, compiled against SDK 27.1. Duo `ArrangementView` code is availability guarded.
- `git diff --check`: passed.

## YouTube

Native-only YouTubeKit extraction against public Big Buck Bunny video `aqz-KE-bpKQ` returned 6 AAC audio streams. A CDN range request returned HTTP 206 and 65,536 audio bytes. No companion or remote extractor was used.

The final complete integration test passed using the actual application service files in a macOS Swift executable, with native-only extraction and explicit AAC selection:

- Downloaded 30,767,611 bytes directly from YouTube.
- Converted to 27,984,978 audio frames at 44.1 kHz stereo (approximately 634.58 seconds).
- Generated 8,190 nonzero waveform bins (peak 1.0189073 in the decoded float source).
- Temporary downloaded and converted test files were removed on exit.

No Mac companion service, remote extractor, or inference server was used. This is a macOS harness test of the exact native service source, plus successful iOS device/simulator compilation; it is not a physical-iPhone execution claim. Integration/YouTubeProbe is the reproducible opt-in harness and was also build-checked. The original ten-minute import bound rejected this longer recording; the final bound is thirty minutes and source exports stream through bounded I/O buffers. Text search now uses the official YouTube page inside WKWebView; no API key is requested. Native browser navigation and video URL selection are compiled into the device build. Private/restricted videos and YouTube's future player changes are not covered by this test.

## Model and physical stem execution

The initial candidate was rejected. The replacement pinned FP32 HTDemucs package is bundled and its end-to-end audio output passes independent PyTorch comparisons on Mac CPU, Mac GPU and the owner's physical iPhone Duo. See [ModelValidation.md](ModelValidation.md) and the retrieved [StemDeviceValidation.json](StemDeviceValidation.json).

The physical pipeline generated four synchronized files from 7.8 seconds of stereo audio in 3.28 seconds, reused cached output, and started four playback nodes within one frame. Peak app resident memory during the verification was 1067.64 MiB. The signed updated app is installed. These short-fixture checks do not substitute for long-song listening/thermal tests.

## Physical-device acceptance still required

- Import recordings in the formats used by the owner; verify waveform scrubbing/selection and actual audio output.
- Measure pad latency and simultaneous touch performance using the actual device/audio route.
- Run looping transport for several minutes, edit notes/BPM, audition pads and listen for transitions, clipping, clicks and dropouts.
- Validate interruption, headphone removal, Bluetooth and audio-service reset behavior.
- Open/close and partially fold iPhone Duo; verify SwiftUI arrangement behavior, hinge regions, portrait/landscape and multitasking.
- Verify official IFrame playback/bookmarks and a complete direct YouTube/YouTube Music import on the actual network/device.
- Listen to WAV/AAC exports in another app; save/reopen after app termination and confirm edits.
- Broaden model checks to real music datasets, long recordings and thermal behavior. Real splitting, cached files, source selection and live mixer controls are now implemented; the physical short-fixture model/alignment/cache/clock checks passed.

## Deliberate limits

One 16-step pattern, eight pad voices, 40–240 BPM, thirty-minute imports, thirty-second processed pads, WAV/AAC export. Pitch changes duration. Pattern tails wrap for steady looping. Changing a prepared pattern/tempo preserves fractional bar position but can produce a short audio transition and stops pad auditions during installation. No MP3 encoder, independent time stretching, arrangement editor or MIDI features.

## Duo simulator environment

Early Duo simulator checks encountered local runtime-access failures. Later Duo builds and launch checks passed. Interactive automation and physical-device background playback verification remain separate checks; see [track cleanup validation](TrackCleanupValidation.md).

## Reported crash follow-up

Two abandoned partial stem staging directories and one completed split were present in the owner's app container. No matching CHOPSHOP crash report was available; the newest Jetsam log did not identify CHOPSHOP as a killed process. The original termination cause is unconfirmed.

The same 60.836-second recording passed both baseline and updated Mac runs. The patched signed app then passed a complete physical-phone run in 21.6346 seconds, producing exactly 2,682,880 frames in every stem. Per-chunk resident memory ranged approximately 722–1066 MiB, and physical footprint approximately 1588–1654 MiB, without sustained chunk-to-chunk growth. See the retrieved [report](StemLongDeviceValidation.json) and [memory measurements](StemLongDeviceMemory.json).

Hardening: keep the display awake during a foreground split, cancel when the app goes inactive, avoid surfacing cancellation as a model error, drain temporary objects per whole chunk, remove orphaned staging directories, record per-chunk diagnostics, and reopen the latest saved recording. This is evidence of a successful full-recording run, not proof that every crash condition has been eliminated.
