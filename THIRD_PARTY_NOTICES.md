# Third-party notices

PanelPilot does not vendor m1ddc, Crisp, MonitorControl, BetterDisplay, monitor-remote, or benqctl.

The DDC/CI packet layout follows the VESA host protocol: destination `0x6E`, source `0x51` on requests, reply seed `0x50`, and a length byte that fixes the checksum position. Known defective framings (trimming a `0x00` checksum, omitting `0x51` from a Get VCP checksum, scanning for the last non-zero byte) are intentionally not implemented.

Two short private-API ideas are reimplemented, not copied:

- SkyLight symbols `SLSDisplaySupportsHDRMode`, `SLSDisplayIsHDRModeEnabled`, and `SLSDisplaySetHDRModeEnabled` follow the calling convention used by [dylanbuchi/iina-auto-hdr](https://github.com/dylanbuchi/iina-auto-hdr) (MIT). PanelPilot's wrapper is original. Tests and the menu do not call it.
- MonitorPanel selectors `MPDisplayMgr`, `displays`, `displayID`, and `setPreferHDRModes:` follow the approach in [didriksg/Crisp](https://github.com/didriksg/Crisp) (MIT), which attributes related work to FreeDisplay (MIT). PanelPilot checks `responds(to:)` before each use. It is a fallback only, and this tree does not call it against a live display.

No source file from those repositories is included here.
