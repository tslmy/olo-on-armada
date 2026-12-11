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

**Olo** (`patches/`):

1. `0001`: `.cargo/config.toml` passes `-Clinker-features=-lld`, which
   nightly rustc rejects on aarch64 (it is unstable there, and rustc doesn't
   use LLD there anyway). Dropped for aarch64 only.
2. `0002`: touch on more than one screen. Olo sent every touchscreen to one
   display (the eDP one, else the first). Now a touch device goes to the
   output its udev `WL_OUTPUT` names. Finger slots are also kept apart per
   device. Before, a finger on each of the Thor's two panels was "slot 0"
   twice, the two-finger state never ended, and every later touch was
   ignored (touch froze).
3. `0003`: rav1d 1.1.0 as published lacks `src/arm/asm-offsets.h`, which its
   aarch64 assembly includes. `install.sh` puts the crate (checksum-checked)
   in `vendor/rav1d` with that header (`files/rav1d-asm-offsets.h`, from rav1d's
   v1.1.0 tag, BSD-2-Clause), and the patch points Olo's `[patch.crates-io]`
   at it.
4. `0004`: `~/.config/olo/never-lock` makes `lock_screen()` do nothing, which
   covers every way Olo locks: before sleep (closing the lid), logind's Lock,
   display off, being away, the screen saver, the power button, and relocking
   after a restart. `just auto-lock off` creates it. A lock can't be undone
   on the Thor without a keyboard.
5. `0005`: each screen's brightness slider drives its own panel. Olo assumes
   one built-in panel, so both sliders moved the first backlight it found
   (the bottom screen's). `files/udev/72-olo-thor-backlight.rules` tells it
   which backlight lights which connector (`OLO_CONNECTOR`) and which one the
   brightness keys drive (`OLO_INTERNAL`, the top screen). The second panel is
   then handled as an external display is. ArmadaOS's `armada-control`
   re-applies its saved bottom-screen brightness every 2 s, so Olo sets that
   one through `/etc/olo/olo-bottom-brightness` (`OLO_BRIGHTNESS_HELPER`,
   run with `sudo -n`). It asks armada-control, which also saves it for
   Plasma and Game Mode.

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
- `/etc/udev/rules.d/71-olo-thor-touch.rules`: `WL_OUTPUT` for each panel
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

- Olo's lock screen has no on-screen keyboard. If it locks, unlocking needs a
  keyboard and the account password. With `OLO_AUTO_LOCK=off` in `.env`
  (or `just auto-lock off`), Olo never locks: not on sleep or lid close, not
  on display off, the screen saver or being away, and not by hand
  (patch 0004).
- Builds go to `~/olo/target`, about 26 GB. Olo's `olo-sweep.timer` trims it
  daily.
