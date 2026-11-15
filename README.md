# System Loudness Meter

System-wide **LUFS and True Peak meter for macOS**. It measures the mixed
output of every app on your Mac (Safari, Chrome, Apple Music, Reaper, Finder
Quick Look, system sounds, and so on) according to **ITU-R BS.1770-4 / EBU R128**.

This repository has two apps:

| App | What it is | CPU (M1, measured) | RAM |
|---|---|---|---|
| **Loudness Meter Lite** (`SystemLoudnessMeterLite/`) | Just a number in the menu bar, plus a menu with every value | ~1.5–3% | ~32 MB |
| **System Loudness Meter** (`SystemLoudnessMeter/`) | Full window: big readouts, bar meters, 60 s history graph, target presets | ~40% | ~115 MB |

## Features

- **Momentary** (400 ms), **Short-term** (3 s), and **Integrated** loudness (LUFS) with absolute (−70 LUFS) and relative (−10 LU) gating
- **Loudness Range (LRA)** per EBU Tech 3342
- **True Peak** (dBTP) using polyphase oversampling: 4× up to 48 kHz, 2× up to 96 kHz
- Max Momentary and Max Short-term (full app)
- Target presets for Spotify/YouTube −14, Apple Music −16, Podcast −16, EBU R128 −23, and ATSC A/85 −24 (full app)
- Restarts capture automatically when you change the default output device or its sample rate
- Universal binary (Apple Silicon + Intel)

### Accuracy

These are the results of the included reference signals:

| Test signal | Result | Expected |
|---|---|---|
| 997 Hz sine, −20 dBFS, stereo (44.1 / 48 kHz) | −20.00 LUFS | −20.0 |
| 997 Hz sine, 0 dBFS, one channel | −3.01 LUFS | −3.01 |
| EBU 3342 style −20 / −30 LUFS steps | LRA 10.00 LU | 10 |
| fs/4 sine at 45° (inter-sample peak) | −0.05 dBTP | ≈ 0.0 |

## Where it measures

The meter uses a Core Audio **global process tap** (macOS 14.2+). It reads a
*copy* of the audio that apps send to the system:

```
Apps ──► (system output, e.g. Realphones) ──► Mac volume ──► speakers/headphones
  └──► copy ──► meter (numbers only)
```

- What the meter measures is the **content level, before the Mac volume
  control** and before any processing on the output device. Muting or lowering
  the Mac volume does not change the reading. A DAW master meter behaves the
  same way when you turn down the monitor knob.
- In-app volume does affect the reading, for example Reaper's master fader or a
  web player's volume slider.

### Safety and privacy

- The meter is **read-only**. It never sets volume, changes the default output
  device, or outputs or modifies any audio. The tap is created with
  `muteBehavior = .unmuted` on a private aggregate device.
- If the meter quits or crashes, the only thing that disappears is the numbers.
  Your audio is never in its signal path.
- Audio is not recorded, stored, or sent anywhere. The app does not use the
  network.

## Requirements

- macOS **14.2 (Sonoma) or later**
- Xcode Command Line Tools to build from source: `xcode-select --install`

## Build

```bash
./SystemLoudnessMeterLite/build.sh
```

```bash
./SystemLoudnessMeter/build.sh
```

Each script compiles a universal binary with `swiftc` (Xcode is not needed),
creates the `.app` bundle in that folder's `build/` directory, and signs it ad hoc.
Copy the app to `/Applications` if you want to keep it there:

```bash
ditto "SystemLoudnessMeterLite/build/Loudness Meter Lite.app" "/Applications/Loudness Meter Lite.app"
```

On first launch, macOS asks for **System Audio Recording** permission. If you
denied it, re-enable it in System Settings → Privacy & Security →
Screen & System Audio Recording.

Debug logging: launch with `open --env LOUDNESS_DEBUG=1 --stderr /tmp/meter.log "<app>"`.

## Running a downloaded build

Prebuilt apps are signed **ad hoc**, not notarized. macOS will block them the
first time you open a downloaded copy. To allow it, either:

- open System Settings → Privacy & Security and click **Open Anyway**, or
- run `xattr -dr com.apple.quarantine "/Applications/Loudness Meter Lite.app"`

Apps you build yourself are not blocked, because they never get the quarantine flag.

## Tests

```bash
./Tests/run.sh
```

## Project layout

```
SystemLoudnessMeterLite/
  Sources/main.swift            menu bar UI (AppKit, NSStatusItem)
  Sources/Loudness.swift        BS.1770 DSP: K-weighting, gating, LRA, true peak
  Sources/SystemAudioTap.swift  Core Audio global process tap + private aggregate device
  Info.plist, build.sh
SystemLoudnessMeter/
  Sources/App.swift             SwiftUI window + menu bar extra
  Sources/MeterModel.swift      UI state, ballistics, history
  Sources/Loudness.swift        same DSP (Lite has small CPU optimisations)
  Sources/SystemAudioTap.swift  same capture code
  Info.plist, build.sh
Tests/
  main.swift, run.sh            reference signals for the DSP
```

## Known limitations

- Tested so far only on one Mac (M1, macOS 15, 48 kHz). Bluetooth/AirPods
  sample-rate switches, multichannel interfaces, Intel Macs, and macOS 14.x have
  not been tested yet.
- The UI is in Indonesian.
- There is no auto-update, and builds are not notarized.

## Ringkasan (Bahasa Indonesia)

Meter LUFS dan True Peak untuk seluruh output audio Mac, sesuai standar
BS.1770-4 / EBU R128. Meter ini hanya *membaca* salinan audio, sebelum volume Mac,
jadi tidak pernah mengubah volume atau suara. Untuk build, jalankan
`./SystemLoudnessMeterLite/build.sh` (butuh macOS 14.2+ dan Command Line Tools).

## License

[MIT](LICENSE) © 2026 Alfeus Aditya
