# EW3280U read-only probe

Session: 22 November 2026, on the machine this repo was built on. One BenQ EW3280U was connected, along with the built-in display and an LG panel. The probe read EDID from each external DDC service, kept the service whose vendor was BNQ, and did not send VCP to the LG.

**No VCP write, HDR toggle, brightness change, input switch, or power command was sent.** `writesPerformed` is false.

Every number below is **unverified-until-repeated**. A capability string is an advertisement. It is not proof that a code can be written, and it is not a picture-mode map. One session is not a verification.

## What the public APIs showed

These come from CoreGraphics and `NSScreen`, not from DDC.

| Observation | Value |
|---|---|
| Name | BenQ EW3280U |
| Vendor | BNQ (`0x09D1`) |
| Product | `0x7954` |
| Active mode | 3360×1890 at 60 Hz |
| EDR headroom | current about 2.09, potential about 4.18 |

The EDR numbers mean macOS was already reporting extended dynamic range on that display. PanelPilot did not change it. Serial numbers are not recorded.

## What one DDC read returned

Source file: `ew3280u-readonly-probe.json`. Chip address `0x37`, read offset `0x51`, single-copy requests.

EDID manufacture fields: year 2021, week 8. That is before the April 2023 date in BenQ's Eye-CareU notes. This probe does not show whether that cutoff matters for this unit.

| Read | Result | Label |
|---|---|---|
| Brightness `0x10` | current 100, maximum 100, type `0x00` | unverified-until-repeated |
| Contrast `0x12` | current 50, maximum 100, type `0x00` | unverified-until-repeated |
| Volume `0x62` | current 41, maximum 50, type `0x00` | unverified-until-repeated |

The capability string completed once, after a null reply was retried, and ends in `mccs_ver(2.2)`. It names the model `EW3280U` and lists many VCP tokens, including `10`, `12`, `62`, and also `60`, `D6`, `DC`, and `E2`. Those extra tokens are research leads. PanelPilot does not send them. In particular, nothing here maps `DC` or `E2` to picture mode, HDRi, or Brightness Intelligence+.

## What this does not claim

- That brightness, contrast, or volume writes work, in SDR or while EDR headroom is up.
- That any BenQ menu item has a known VCP value.
- That the capability string is stable or truthful. A later read in the same hour stopped early and another returned a mismatched offset.
- That macOS HDR can be toggled safely. The private write path was not called.
