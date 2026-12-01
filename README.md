<p align="center">
  <img src="docs/icon.png" width="128" alt="System Loudness Meter icon">
</p>

<h1 align="center">System Loudness Meter</h1>

<p align="center">
  System-wide <b>LUFS & True Peak meter for macOS</b>, measured to <b>ITU-R BS.1770-4 / EBU R128</b>.
</p>

<p align="center">
  <img alt="macOS 14.2+" src="https://img.shields.io/badge/macOS-14.2%2B-000000?logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white">
  <img alt="Apple Silicon + Intel" src="https://img.shields.io/badge/Universal-Apple%20Silicon%20%2B%20Intel-555555">
  <img alt="BS.1770-4" src="https://img.shields.io/badge/ITU--R-BS.1770--4-2E7D32">
  <img alt="MIT License" src="https://img.shields.io/badge/License-MIT-blue">
</p>

It measures what every app on your Mac plays (Safari, Chrome, Apple Music,
Reaper, Finder Quick Look, system sounds, and so on), or just one output device
and channel pair, such as your audio interface's main outs. It only reads a copy
of the audio, so it never touches your volume or your sound.

This repository has two apps:

| App | What it is | CPU (M1, measured) | RAM |
|---|---|---|---|
| **Loudness Meter Lite** (`SystemLoudnessMeterLite/`) | Just a number in the menu bar, plus a menu with every value | ~1.5–3% | ~32 MB |
| **System Loudness Meter** (`SystemLoudnessMeter/`) | Full window: big readouts, bar meters, 60 s history graph, target presets | ~10% | ~105 MB |

## Features

- **Momentary** (400 ms), **Short-term** (3 s), and **Integrated** loudness (LUFS) with absolute (−70 LUFS) and relative (−10 LU) gating
- **Loudness Range (LRA)** per EBU Tech 3342
- **True Peak** (dBTP) using polyphase oversampling: 4× up to 48 kHz, 2× up to 96 kHz
- Max Momentary and Max Short-term (full app)
- Target presets for Spotify/YouTube −14, Apple Music −16, Podcast −16, EBU R128 −23, and ATSC A/85 −24 (full app)
- **Source selection**: the system default output (default), or one output device and channel pair, e.g. *MADIface Pro · ch 1–2 (Analog 1 / Analog 2)*. Never downmixed (menu **Sumber** in Lite, picker in the full app header)
- Restarts capture automatically when you change the output device or its sample rate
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

The meter uses Core Audio **process taps** (macOS 14.2+). It reads a *copy* of
the audio that apps send to an output device:

```
Apps ──► output device (Realphones, audio interface, …) ──► volume ──► speakers/headphones
  └──► copy ──► meter (numbers only)
```

macOS has no single "last" master bus: every output device is its own
endpoint. So you choose a **source**. It always reads everything that every app
sends to that device, mixed, without downmix:

| Source | What it reads |
|---|---|
| **Ikuti output default** (default) | The device macOS is outputting to; follows it when you switch |
| **Device · ch X–Y** | One device and channel pair, e.g. your **multichannel interface's** main outs (RME MADIface, UAD, MOTU, …) |

> **Why there is no "all apps" mode:** macOS's global stereo tap folds *every*
> channel of a multichannel output into L/R at reduced level. Reaper playing to
> channels 1–2 of a 70-channel MADIface Pro read **−46.0 LUFS** through it, against
> **−14.1 LUFS** on *MADIface Pro · ch 1–2* for the same playback. That is wrong
> information for a meter, so the app never uses it.
>
> **Tip:** pick your interface's main outs as the source. Virtual devices such as
> Realphones System-Wide also play out through that interface, so it is the true
> last point in the chain: it read correctly both with Reaper → MADIface directly
> (−14.1) and with Reaper → Realphones → MADIface (−14.7, after Realphones processing).
> Source labels show the driver's channel names, e.g. *ch 1–2 (Analog 1 / Analog 2)*.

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
  Sources/SystemAudioTap.swift  per-device process tap + private aggregate device, source list
  Info.plist, build.sh          ./build.sh install replaces the /Applications copy
SystemLoudnessMeter/
  Sources/App.swift             SwiftUI window + menu bar extra
  Sources/MeterModel.swift      UI state, ballistics, history
  build.sh                      also compiles the Lite folder's Loudness.swift + SystemAudioTap.swift
icon/                           app icon (AppIcon.icns) and its generator
docs/                           images for this README
  Info.plist, build.sh
Tests/
  main.swift, run.sh            reference signals for the DSP
```

## Known limitations

- Tested so far only on one Mac (M1, macOS 15, 48 kHz). The device source was
  checked live on an RME MADIface Pro (70 ch) to start and stream without errors;
  level accuracy through it is covered by the channel-pair test, not yet by a
  real playback test. Bluetooth/AirPods sample-rate switches, Intel Macs, and
  macOS 14.x have not been tested yet.
- A device source reads the device's first output stream only.
- The UI is in Indonesian.
- There is no auto-update, and builds are not notarized.

## Ringkasan (Bahasa Indonesia)

Meter LUFS dan True Peak untuk seluruh output audio Mac, sesuai standar
BS.1770-4 / EBU R128. Meter ini hanya *membaca* salinan audio, sebelum volume Mac,
jadi tidak pernah mengubah volume atau suara. Meter selalu membaca gabungan semua
aplikasi yang menuju satu device, tanpa dilebur. Kalau memakai audio interface
multichannel (mis. MADIface Pro), pilih **Sumber → MADIface Pro · ch 1–2 (Analog 1 / Analog 2)**
sebagai titik akhir chain. Untuk build, jalankan
`./SystemLoudnessMeterLite/build.sh` (butuh macOS 14.2+ dan Command Line Tools).

## License

[MIT](LICENSE) © 2026 Alfeus Aditya
