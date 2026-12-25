# Refine

*[Version française](README.md)*

Refine is an iOS and macOS app that enhances and restores the quality of the music in your audio files. Made with SwiftUI ❤️

## What it does

- **Spectrum analysis**: finds the cut-off left by the encoder (≈ 16–17 kHz at 128 kbps), estimates the original bitrate, spots “fake lossless” files (FLAC/WAV made from an MP3) and measures stereo width.
- **Master diagnosis**: loudness and true peak (ITU-R BS.1770 / EBU R 128), punch (crest/RMS), and tonal balance against the average of today’s masters (dull, bass-heavy, thin…).
- **Restoration engine**, 100% on your device (no data sent, no account):
  - **Apollo AI** (default): the [Apollo](https://github.com/JusperLee/Apollo) neural network, trained to restore MP3s (24–128 kbps), converted to Core ML and run on the GPU. It rebuilds the highs and repairs compression artefacts across the whole spectrum; “Boost the rebuilt highs” brings them back to the level the spectrum’s slope predicts. See `Tools/ConvertApollo` and `THIRD_PARTY_NOTICES.md` (CC BY-SA 4.0).
  - **Signal processing** (Accelerate/vDSP), instant: spectral hole filling and high-frequency reconstruction by band replication.
  - **No reconstruction**: the original spectrum is kept; only the stages below apply.
- **Repairs**, only where the defect is present: clipping (clipped peaks redrawn), pre-echo (the breath an MP3 smears just before percussion), stereo image narrowed in the highs by the encoder.
- **Mix**, without separating instruments:
  - **Vocals**: a −6 to +6 dB slider on what sits at the centre of the image, where the voice is mixed;
  - **Sibilance and harshness** (switch on while listening): a de-esser and dynamic control of the mids, targeting only extreme peaks;
  - **Mono bass**: kick and bass at the centre below 120 Hz.
- **Master**, only for detected defects (a good master comes out untouched):
  - **Tonal balance**: restores clarity to a dull sound, lightens excess bass or low mids;
  - **Punch**: gives a master squashed by the limiter its dynamics back (three-band transient shaper);
  - **Level and peaks**: raises a weak master towards −14 LUFS, with a true-peak limiter at −1 dBTP.
- **Intensity** (Subtle, Balanced, Intense): scales the automatic corrections; “Balanced” corrects what the measurements justify.
- **Remembered settings**: a new track starts from the last settings you used; a restored track keeps its own.
- **Queue**: “Restore all”, in the library, restores the tracks that have no restored version yet, one after the other; you can cancel one of them, or all of them. On iPhone and iPad, the screen stays on until the last one: turning off, it would take the GPU away from Refine.
- **Export** 16-bit / 44.1 kHz with TPDF dither: ALAC, WAV, or AAC 256 kbps (the format Apple Music and AirPods use), with the title, artist, cover and album of the original file.
- **Comparison**: before/after spectrogram with a draggable divider, A/B listening in sync without gaps and at equal loudness, so the louder version doesn’t win for the wrong reason. Playback goes through `AVPlayer`: on iPhone, with AirPods, Spatial Audio (spatialised stereo, head tracking) is set in Control Center, and the track appears in “Listening Now” and on the Lock Screen; on the Mac, it appears in Control Center and the keyboard’s playback keys drive it.
- **Vocal removal**: in the player, the microphone button takes the voice out while you listen, like Apple Music Sing, and a slider sets how much of it to keep; the result can be exported. Apple’s own model (`AUSoundIsolation`) isolates the voice on the device, and Refine subtracts it from the track.
- **Mac version**: the same app, the same code (one multiplatform target), a native window, drag and drop plus double-clicking an audio file in the Finder, ⌘, for Settings, and “Save” going through the Mac’s save panel. Live Activities and the icon choice stay iPhone-only.
- **Live Activity**: during a restoration, the Lock Screen and the Dynamic Island show the track’s vinyl and a spectrum lighting up from the lows to the rebuilt highs. Outside the app, Refine carries on with the CPU, since iOS keeps the GPU for the app in front; if iOS interrupts it, the activity switches to “Paused” and restoration picks up where it was when you come back (the `RefineWidgets` extension shares its data through `RefineShared`).

> What compression deleted cannot be recovered exactly: Refine rebuilds it plausibly. Other engines can be added behind the `RestorationEngine` protocol; a spectral model plugs in through `SpectralModel` and `SpectralBlockProcessor`.

## Development

Xcode 27, iOS 27, macOS 26. The `Refine` target is multiplatform (no Mac Catalyst): the same code builds the iPhone/iPad app and the Mac app, with `#if os(iOS)` / `#if os(macOS)` where an API only exists on one side (audio session, Live Activity, alternate icons, toolbar placements). The `RefineWidgets` extension stays iOS-only. The project uses synchronized folders: any file added under `Refine/` or `RefineTests/` is compiled automatically.

```bash
xcodebuild -project Refine.xcodeproj -scheme Refine -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
xcodebuild -project Refine.xcodeproj -scheme Refine -destination 'platform=macOS' test
```

The icon is an Icon Composer document (`Refine/AppIcon.icon`) whose background is a real spectrogram, generated by `Tools/IconSpectrogram`. The previous icon is still offered in the app’s Settings (alternate icon `AppIconClassic`).

The icon picker previews are the iOS 27 exports of `AppIcon.icon` and `AppIconClassic.icon`: `ictool <document>.icon --export-image --platform iOS --rendition Default|Dark --width 360 --height 360 --scale 1 --design-generation 27` (`ictool` lives in `Icon Composer.app`). The About, Feedback and Support Refine pages come from the `Atom-Shared` package, whose Refine icon reuses that export.

The app’s and the widget’s strings live in two String Catalogs (`Refine/Resources/Localizable.xcstrings`, `RefineWidgets/Localizable.xcstrings`): French is the source language, English the translation.

## Releasing

Two workflows in GitHub’s Actions tab, with no number to type:

- **TestFlight**: Xcode Cloud builds the iPhone, iPad and Mac app, and GitHub hands it to the internal testers, or to the external ones too.
- **Release**, from `main`: the same for the internal testers, the iOS and macOS versions ready to submit in App Store Connect, then a GitHub release with the Ad Hoc IPA and the notarized Mac app.

The version follows the last `v*` tag; the project’s only serves local builds. The steps are shared by every app: they are in [Atom-Shared](https://github.com/atomtoto/Atom-Shared#releases), with the setup.
