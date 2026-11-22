# ADR 0001 — Architecture that shipped

PanelPilot is one Swift package, not a fork of Crisp and not a wrapper around m1ddc. The menu bar app and the `panelpilot` CLI link the same libraries. Where the two architecture reviews disagreed, this tree follows the second review, except that the product keeps the six control states from the build request: verified, supported but unverified, experimental, locked, unsupported, unavailable.

## Transport

DDC packets have a fixed length. A Get VCP request is four bytes and its checksum includes source `0x51` as well as destination `0x6E`. A reply checksum uses seed `0x50` over the bytes the length field declares. A checksum of zero is kept. Capability reads are single-copy. The channel runs one operation at a time, times out, and quarantines after a timeout or a disconnect. Tests use a mock monitor. The live read path is separate and refuses set-VCP.

Standard codes used as expected controls are only brightness `0x10`, contrast `0x12`, and volume `0x62`. BenQ picture mode, Brightness Intelligence+, HDRi, and audio scenario are not commands. A code that shows up in a capability string stays a research lead.

## Presets and the ledger

Presets are desired states for Cinema HDR, Cinema SDR, Cinema HDRi, Productivity, Night, and Reading. They carry required and optional settings and the policies skip-and-report and best-effort rollback. They do not contain VCP codes. The executor walks discover, snapshot, validate, plan, apply, verify, then complete, partial success, or rollback.

Before an armed apply, the ledger writes a session whose generation is the new head for that display. A later user change advances the generation and clears the authoritative session. Restore runs only when the session is still the head and each live value still equals the recorded after-value. Otherwise it does nothing. A required step that is skipped or refused fails the preset. Rollback counts as success only when the actuator reports the previous value applied. A failed rollback leaves the session phase `rollbackFailed` so a later recovery can still see it. The macOS HDR toggle is stored only as `on`, `off`, or `unknown`. Public EDR headroom is not that toggle.

## HDR and media

HDR state in the menu is the public `NSScreen` EDR headroom. `SLSDisplaySetHDRModeEnabled` exists behind the write flag. MonitorPanel is a guarded fallback and is selected only when a caller asks for it. Tests never call either private path, and this session did not call them on the live display.

The media client prefers an IINA `input-ipc-server` socket, then mpv. It sends only `get_property`, `observe_property`, and `unobserve_property`. A socket directory it creates is mode `0700`. Neither player is required. Classification uses transfer characteristics, not file names.

## What the menu is allowed to do

The menu shows the display, one status line, the active preset, three disabled sliders with an explicit status, the six presets as dry runs, and a restore button that stays off. Nothing is drawn as a working control while hardware support is unknown.
