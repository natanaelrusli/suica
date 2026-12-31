# Clipboard and physical ports: design

Status: built from the Owner's request on 2026-12-31 ("clipboard feature and detect the performance on all mac ports", then "add a Jemuran animation when copying and opening the clipboard, with proper list UI"). Choices marked _my call_ are the builder's.

Both live in the app only: the background agent and the `suica` CLI take no part.

## Clipboard

| Where | What |
|---|---|
| On each copy | A clothesline (*jemuran*) drops in under the menu bar, the new copy is pegged on, the line dips and springs back, and it leaves after two seconds. It takes no clicks |
| ⌃⌘V in any app | The clothesline opens with the last 15 copies: ← → and Return, or a click, put one back on the clipboard; Esc or a click elsewhere closes it |
| **Clipboard** (⇧⌘C, under Work) | The same line, and below it the list: search, copy, delete, clear all, and the picked copy in full |

- **History:** the last 50 copies, 20 MB each and 100 MB together, in memory only. Quitting Suica forgets them (_my call_: a clipboard carries secrets).
- **Secrets:** copies marked concealed, transient or auto-generated (nspasteboard.org) and copies made in Passwords, Keychain Access, 1Password and Bitwarden are left out, also when the Owner switches app right after copying; so any copy made within half a second of switching to or from such an app is left out too. A password window that never comes to the front, such as a quick-access one, is only known by its marks. A secret copied from anywhere else is kept; the page says so.
- **Permission:** since macOS 15.4 the system can ask before an app reads the clipboard. Suica reads once to be listed in System Settings; while macOS would ask at every copy, or refuses, it reads nothing and the page says what to allow.
- **Kinds:** text (with its RTF and HTML), images (kept as PNG) and files (by location; one that is gone is marked when picked, and the clipboard keeps what it holds). The same content again moves to the front.
- **Reading:** macOS announces no copies, so the change counter is read twice a second and the contents only when it moved.
- **A window of its own, not the notch panel** (_my call_): it also works on a Mac without a notch, and the notch keeps to what the agent does.
- **Glass**: the open clothesline uses the app's own `glass` style, so it follows Appearance → Glass and Reduce Transparency. The clearer Liquid Glass was tried and dropped: over a document the header cannot be read.
- **Animation:** every movement ends by itself; at rest the line costs no CPU. *Reduced* motion only fades; *Off* shows no line on a copy.
- **Shortcut:** a Carbon hot key, which needs no Accessibility permission. macOS does not say when another app has the same one; both then react. Suica holds it only while the history is on.

Not included: pasting into the other app (needs Accessibility permission), pinned copies, a history on disk, choosing the shortcut.

## Physical ports

A card on **System**, read from the I/O registry every two seconds while the page is visible (about 2 ms).

| Shown | Registry source |
|---|---|
| The ports and whether something is connected | `IOPort` |
| Display, link rate and lanes; resolution and refresh rate | `IOPortTransportState`; CoreGraphics, matched by product and serial number |
| USB devices and their link speed | `IOUSBHostDevice`, tied to its port by `UsbIOPort` |
| Thunderbolt devices, and the most a port can do | `IOThunderboltSwitch` and `IOThunderboltPort`, tied by `Socket ID` |
| Charging power | `WinningPowerSourceOption` of `IOPortFeaturePowerSource` |
| The cable's own rating | The identity in its chip (`IOPortTransportComponentCCUSBPDSOPp`) |

- Speeds are what a link was set up at, not traffic or a measured transfer. A port and a cable are rated over both lanes, so a Gen 1 cable says 10 Gb/s.
- The names are Apple's and undocumented: a part that is missing is left out, and USB devices without a port are listed apart.
- Checked on an M5 MacBook Pro with a USB-C display. Not checked on hardware: Thunderbolt devices, SD cards, HDMI, MagSafe, other Macs.

Not included: a transfer speed test, Ethernet and headphone sockets, notices when a cable is slow.
