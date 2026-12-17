# Olo Desktop on ArmadaOS (AYN Thor)

<img width="200" height="200" alt="image" src="https://github.com/user-attachments/assets/4abb75b0-385e-42f1-a7c2-4b30aaa84183" />

A reproducible install of [Olo](https://github.com/benmyles/olo), a
BeOS-inspired Wayland desktop, on an AYN Thor running ArmadaOS (atomic
Fedora 44, aarch64). It does not change the OS image. Olo is built in a Fedora 44
distrobox, and on the host only files under `/etc` and the home folder are
added.

Olo is pinned to the commit in `OLO_COMMIT` and patched with `patches/`.

## Use

From a computer with SSH access to the Thor and [just](https://just.systems):

```bash
cp env.example .env    # set THOR_HOST and, if needed, THOR_USER / THOR_SSH_KEY
just install           # 30-90 minutes the first time; safe to rerun
just switch            # log in to Olo now
```

On the Thor, the **Switch to Olo** launcher (desktop and app menu) does the
same as `just switch`. Each switch lasts one login. Logging out of Olo, or Olo
crashing, returns to Armada Desktop (Plasma). Armada's SDDM logs in
automatically and never shows a session menu, so this launcher is the way in.

| Recipe | What it does |
| --- | --- |
| `just install` | Build Olo at the pinned commit and install it (also repairs) |
| `just update [commit]` | Pin Olo's latest commit (or the one given), then install |
| `just switch` / `just desktop` | Log in to Olo / back to Armada Desktop |
| `just auto-lock off\|on` | Whether Olo locks by itself |
| `just status` | What's installed, autologin, touch mapping |
| `just test` | Touch on both screens and the controller, inside a running Olo session (sudo) |
| `just uninstall` / `just purge` | Take Olo off the login screen / also remove the box and build |
| `just ghostty-vt` | Build libghostty-vt for aarch64 here (`install` does this) |

## What it changes

**Olo** (`patches/`). Pinned to the release v2026.12.12, which already has
what earlier versions of this repo patched in: aarch64 builds without
`-Clinker-features=-lld` (Olo now links with mold), rav1d's missing ARM header
(`vendor/rav1d`), touch on each of several screens (benmyles/olo#26: a touch
device goes to the output its udev `WL_OUTPUT` names, and contacts stay with
the device that started them), and a brightness slider per built-in panel
(benmyles/olo#27: udev's `OLO_CONNECTOR` and `OLO_INTERNAL`). Two patches remain:

1. `0001`: `~/.config/olo/never-lock` makes `lock_screen()` do nothing, which
   covers every way Olo locks: before sleep (closing the lid), logind's Lock,
   display off, being away, the screen saver, the power button, and relocking
   after a restart. `just auto-lock off` creates it. A lock can't be undone
   on the Thor without a keyboard. (Upstream, benmyles/olo#31 adds a
   Preferences ▸ Security option for this instead; it isn't merged yet.)
2. `0002`: the bottom screen's brightness goes through ArmadaOS's
   `armada-control`, which re-applies its saved bottom-screen brightness every
   2 s and so undoes Olo's own write. A backlight whose udev record has
   `OLO_BRIGHTNESS_HELPER` is set by running that program with `sudo -n`
   (`/etc/olo/olo-bottom-brightness RAW MAX`), which asks armada-control and
   so also saves it for Plasma and Game Mode. This shells out to a system
   service, so it stays local.

`files/udev/72-olo-thor-backlight.rules` gives each backlight its panel
(`OLO_CONNECTOR`), marks the top screen as the one the brightness keys drive
(`OLO_INTERNAL`), and names the helper for the bottom one.

**libghostty-vt**: Olo vendors no aarch64 glibc build of it, and Zig can't
build it on the Thor. LLVM takes the Snapdragon's Cortex-X3 for a core with
SVE, which the kernel doesn't enable, so Zig's build runner dies of an
illegal instruction. `just ghostty-vt` runs Olo's own
`tools/build-ghostty-vt.sh --target aarch64-linux-gnu` (pinned Zig and
Ghostty) on the computer running `just` (Apple Silicon Mac or x86_64 Linux),
caches it in `.build/`, and uploads it. The target is generic ARMv8.

**Host** (`files/`, installed by `install.sh`):

- `/etc/olo/wayland-sessions/olo.desktop` and
  `/etc/sddm.conf.d/60-olo-session-dirs.conf`. `/usr/local` is read-only on
  Armada, so the session entry lives under `/etc`. SDDM reads only the last
  `SessionDir`, so this file keeps win4wine's folder in the list too.
- `~/.local/bin/olo-session-once`: Olo's session entry. It points autologin
  back at Armada Desktop (Armada's `session-control default-desktop`), then
  starts Olo.
- `~/.local/bin/switch-to-olo`, `/etc/olo/olo-switch-worker` and the launchers.
  The switch refuses while XREAL glasses are plugged in (armada#953, as
  win4wine's does). It sets autologin to Olo, logs Plasma out properly (or
  restarts SDDM), and if Olo isn't up within a minute, returns to Armada
  Desktop.
- `/etc/udev/rules.d/71-olo-thor-touch.rules`: `WL_OUTPUT` for each panel, which
  Olo reads to send a panel's touches to its display
  (`top_touchscreen` is DSI-2, `bottom_touchscreen` DSI-1), plus Olo's own
  three udev rules.
- Display layout (`tools/olo-displays.py`): both panels landscape, as Plasma
  has them (KWin's Rotated270, Olo's 90° clockwise). The top screen is the
  main one, with the bottom screen centred under it. Only unset values are
  filled in, so changes made in Preferences ▸ Displays stay.
- If [thor-pad-mouse](https://github.com/tslmy/thor-pad-mouse) is installed:
  a drop-in that counts Olo's compositor as a desktop, so the right stick
  moves the pointer and R1/R2 click there too. Olo has no gamepad handling of
  its own.

## Notes

- External displays over USB-C DisplayPort work as an extended desktop. Olo
  puts a new one to the right of the main screen and remembers its position
  and mode per monitor. If the monitor says "no signal", the mode may be too
  fast for the link: the kernel accepted 4K60 (9.6 Gbps even at 6 bits per
  colour) on 2 lanes of HBR2, which carry 8.6 Gbps. 4 lanes carry 17.3.
  - On a Dell U3223QE, set USB-C Prioritization to High Resolution: High Data
    Speed leaves DisplayPort 2 lanes. Seen working at 4K60 that way.
  - Or choose a lower mode in Olo's display settings. 4K30 fits 2 lanes.
  - The link trained at HBR2, not HBR3, on the ArmadaOS test image used here.
- Olo's lock screen has no on-screen keyboard. If it locks, unlocking needs a
  keyboard and the account password. With `OLO_AUTO_LOCK=off` in `.env`
  (or `just auto-lock off`), Olo never locks: not on sleep or lid close, not
  on display off, the screen saver or being away, and not by hand
  (patch 0001).
- Builds go to `~/olo/target`, about 26 GB. Olo's `olo-sweep.timer` trims it
  daily.
