# PanelPilot

A native macOS menu-bar instrument for a BenQ EW3280U. It is local, it has no account, and it does not change the display unless a write command is given an explicit flag. This repository does not claim that those writes have been shown to work on hardware.

The menu shows the monitor name, one status line, the preset, brightness, contrast, and volume, the preset list, and restore. On the EW3280U, a slider shows the value just read and can be released to write it back. Picture mode, Brightness Intelligence+, and HDRi stay unavailable. A control with no successful read shows the failure instead of a live slider.

## What is implemented

- A DDC/CI module with fixed-length packets, a Get VCP checksum that includes source `0x51`, single-copy capability reads, timeouts, a serial channel, and a mock transport.
- A `panelpilot` CLI for display list and inspect, a read-only capability scan, brightness, contrast, and volume gets, preset list, validate, and dry-run, and JSON diagnostics.
- A SwiftUI menu-bar app and settings window for macOS 14 and later, including this Mac.
- Semantic presets for Cinema HDR, Cinema SDR, Cinema HDRi, Productivity, Night, and Reading, with required and optional steps, skip-and-report, best-effort rollback, and a generation-keyed session ledger.
- An HDR boundary: public EDR headroom for reading, a private SkyLight write kept behind the flag, and MonitorPanel only as a guarded fallback.
- A read-only IINA-then-mpv observer. Neither app has to be installed.

## What is not claimed

Brightness `0x10`, contrast `0x12`, and volume `0x62` are the only codes treated as standard expected controls. On this machine a read-only probe did get one reply for each, and one capability string. Those values are labeled **unverified-until-repeated** in [Docs/HardwareResearch](Docs/HardwareResearch/README.md). They are not verified writes, and they are not a BenQ menu map.

Picture mode, Brightness Intelligence+, Cinema HDRi, and audio scenario are research leads. The presets name them as wishes. The app does not send a VCP code for them. No code was copied from m1ddc, Crisp, MonitorControl, or BetterDisplay. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Private HDR writes were not called against the live display while this repo was built. The menu never calls them.

## Safety

Writes, preset apply, and `hdr on` / `hdr off` refuse unless the command includes:

```text
--i-understand-this-changes-the-display
```

Without that flag the process exits 2 and sends nothing. `preset dry-run` is the default way to see a plan. Restore does not invent a session, so it cannot write an old value over a newer change. It also refuses a saved HDR value that is not exactly `on` or `off`, so an EDR headroom label cannot be played back as “turn HDR off”.

An armed brightness, contrast, or volume write is sent only to an EW3280U (`BNQ`, product `0x7954`), only when the value is within the maximum just read from that code, and only acknowledged when a following read matches. One matching readback is still not a repeated hardware verification. If rollback does not land, the session stays on disk as `rollbackFailed` instead of being reported as restored.

## Build

Requires macOS 14 or later and the Swift toolchain that ships with Xcode.

```sh
swift test
swift build --product panelpilot
swift build --product PanelPilotApp
```

`swift test` covers packet bytes, the `0x51` checksum, a zero checksum that must not be trimmed, preset validation, partial failure, ledger restore, and a mock monitor that is unsupported, locked, dishonest on readback, slow, or disconnected.

There is no GitHub Actions workflow in the tree. Publishing one needs a token with the `workflow` scope, which this publish did not have. The two commands above are the check.

The menu-bar binary is `PanelPilotApp`. The CLI is `panelpilot`.

## CLI

```text
panelpilot displays list
panelpilot displays inspect
panelpilot capabilities scan
panelpilot brightness get
panelpilot contrast get
panelpilot volume get
panelpilot preset list
panelpilot preset validate cinema-hdr
panelpilot preset dry-run cinema-sdr
panelpilot diagnostics export
panelpilot probe read-only
panelpilot hdr status
```

`diagnostics export` prints JSON. Preset files are in `Sources/PresetEngine/Resources/presets.json` and contain no VCP codes.

## Layout

```text
Sources/DDCTransport       packets, channel, mock, read-only probe
Sources/PanelPilotCore     display survey, control status, CLI parsing
Sources/PresetEngine       recipes, executor, session ledger
Sources/HDRAdapter         public EDR read, isolated private writes
Sources/MediaObserver      read-only IINA and mpv IPC
Sources/panelpilot         CLI
Sources/PanelPilotApp      menu bar and settings
Docs/ADR                   the architecture that shipped
Docs/HardwareResearch      the read-only probe
```

The architecture note is [Docs/ADR/0001-shipped-architecture.md](Docs/ADR/0001-shipped-architecture.md).

## License

MIT. Copyright ASMGKR Labs. See [LICENSE](LICENSE).
