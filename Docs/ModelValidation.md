# On-device HTDemucs validation

The initial installed build had no validated separator. That limitation is now replaced by a real FP32 HTDemucs pipeline. No filtering, duplicate-source files, residual substitutes, or cloud inference are used for the four named stems.

## Pinned model and provenance

- Model: [TrevorJS/htdemucs-CoreML](https://huggingface.co/TrevorJS/htdemucs-CoreML), revision `f46494c39557da0b318e8e33af2acc8b354504f6`.
- Original model: Meta HTDemucs, ordered drums / bass / other / vocals, weights from `demucs==4.1.0` for independent reference generation.
- Conversion/host reference: [TrevorS/slurper](https://github.com/TrevorS/slurper), inspected revision `eab5f8b064338f1bf9cd63fc6683852929a5146d`. The model card identifies the conversion as MIT. No slurper application source was copied.
- Accelerate STFT and overlap helpers adapted from [tsyrenov1987/demucs-coreml-ios](https://github.com/tsyrenov1987/demucs-coreml-ios), revision `8bc00d620eada4c75dc668c37704feb675be2f59`, MIT. The inverse uses the exact squared-window envelope at the edges rather than a constant envelope.
- Notices: [Demucs](ThirdParty/Demucs-LICENSE.txt), [StemDSP](ThirdParty/StemDSP-LICENSE.txt). The model card's license is MIT.

The former mlboydaisuke candidate was rejected because its published recipe and actual interface differed. It is not used. This replacement has an explicit spectral/time contract and has been checked against PyTorch end to end.

## Setup and integrity

```sh
python3 Scripts/fetch_stem_model.py
```

This fetches the approximately 209 MB FP32 package to `ModelsDownloaded/htdemucs_fp32.mlpackage` and verifies every file. Xcode has an explicit model resource reference and compiles the package into the app. The installed app bundles the weights: splitting needs no network or additional model download. Model binaries are ignored by git, so new checkouts must run the script before building.

SHA-256:

| File | SHA-256 |
|---|---|
| Manifest.json | `3e531ba0529b4afa31f003ace2973f43edac96eefadbf89940ffe1ea5ab8a118` |
| model.mlmodel | `1b97e7f457df338347ee0049246f2701e95977e25cdfb12896e00b0a26d2e28c` |
| weights/weight.bin | `a901ad380afd63e364931b20174392063146ebdb56e33c4e06afb265a651e5ec` |

## Actual interface

44.1 kHz stereo, a 343,980-frame (7.8 s) segment, Float32 throughout. Inputs and outputs are validated at model load; see [ModelDescription.txt](ModelDescription.txt).

| Name | Shape | Meaning |
|---|---|---|
| mix | 1 × 2 × 343980 | Raw stereo waveform |
| spec | 1 × 4 × 2048 × 336 | Left real, left imaginary, right real, right imaginary STFT planes |
| time | 1 × 8 × 343980 | Four stereo time-domain branches |
| freq | 1 × 16 × 2048 × 336 | Four stereo complex spectral branches |

The Swift host computes periodic Hann 4096-point STFT, hop 1024, normalized FFT, reflect padding and Demucs frame cropping. It reconstructs each frequency branch via inverse STFT and adds the matching time branch. Model outputs are read using their actual strides. Each chunk runs sequentially with 25% overlap, centered final padding and normalized triangular crossfades.

Four rolling accumulation buffers hold only one chunk, so audio-buffer RAM does not grow with song duration. All stems are written as Float32 stereo WAV to preserve headroom and exact synchronization. A complete manifest is published atomically only after all four files close and their frame counts match the source. Cancellation discards partial staging files. Cached completions are reused without rerunning inference.

## Independent numerical gate — passed

The repository's `Scripts/validate_demucs_reference.py` generated stereo input, STFT and four raw reference stems using the original PyTorch HTDemucs model. The Swift test then ran the downloaded Core ML package and compared reconstructed audio, not just tensor shapes or sums. Test fixture: deterministic stereo tones and decaying noise bursts, one complete 7.8-second segment. This verifies implementation equivalence; it is not a human-listening or music-dataset quality score.

Observed on the Mac with Xcode 27.2:

- Maximum STFT absolute error against PyTorch: `7.1525574e-07`.
- CPU-only SDR against PyTorch: drums 108.11 dB, bass 110.35 dB, other 109.64 dB, vocals 80.55 dB.
- CPU+GPU SDR: drums 110.61 dB, bass 129.18 dB, other 116.49 dB, vocals 84.17 dB.
- Every source passed the 50 dB reference gate.
- Real chunked pipeline test passed: aligned files, actual progress, byte-identical cached outputs, cancellation cleanup.
- All 12 core/model tests passed together. Existing project JSON without stem mixer fields still decodes.

The app uses `.cpuAndGPU`, which excludes the Neural Engine. No claim is made that this model runs on ANE.

Reproduce (Python environment with torch, numpy and demucs 4.1.0):

```sh
python Scripts/validate_demucs_reference.py /tmp/chopshop-demucs-golden
xcrun coremlc compile ModelsDownloaded/htdemucs_fp32.mlpackage /tmp/chopshop-validated-model
CHOPSHOP_STEM_GOLDEN=/tmp/chopshop-demucs-golden \
CHOPSHOP_STEM_MODEL=/tmp/chopshop-validated-model/htdemucs_fp32.mlmodelc \
swift test --scratch-path /tmp/chopshop-core-tests
```

The model tests are opt-in and skipped without the environment variables. They never substitute mocks or generated stem files.

## Physical device — passed

Tested on the owner's connected physical iPhone Duo (`iPhone19,4`), iOS 27.3. See the retrieved [StemDeviceValidation.json](StemDeviceValidation.json).

- Actual Core ML `.cpuAndGPU` reconstruction against the same independent PyTorch fixture passed: drums 111.30 dB, bass 129.17 dB, other 117.13 dB, vocals 84.31 dB SDR.
- One direct model prediction including setup: 1.90 seconds.
- Complete chunked pipeline for the 7.8-second stereo fixture (including its overlapping final chunk): 3.28 seconds.
- All four cached files contain exactly 343,980 frames.
- Cache lookup: 0.00038 seconds, no repeated inference.
- Four AVAudioPlayerNode timelines, sampled against a common render clock: 15,960 / 15,960 / 15,959 / 15,959 frames. Alignment passed within one frame. The graph check muted the test audio.
- Peak app resident memory during this verification: 1,067.64 MiB (approximately 1.04 GiB), from Darwin getrusage. This includes the app, validation fixtures, model and playback graph, not just weight size.

These are measured results for a short fixture. Long tracks, background behavior, thermal throttling, musical listening quality and multiple audio routes still need broader use/testing. Model equivalence on a synthetic input does not establish a musical quality score.

The signed app was installed with the compiled model. DEBUG verification uses only files explicitly placed under Documents/StemCheck and never opens or changes the owner's saved projects. Normal launches do not run the check.
