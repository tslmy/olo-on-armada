#!/bin/bash
# Olo Desktop on ArmadaOS (AYN Thor), run on the handheld as its user.
# `just install` uploads this repository and runs it; it can run again at any
# time (an update, a repair). The OS image is never changed: Olo is built in a
# Fedora distrobox, and only files under /etc and the home folder are added.
#
#   install.sh [install]   build (or rebuild) and install
#   install.sh uninstall   take away what install added; keep the box and tree
#   install.sh purge       uninstall, then remove the box and the Olo tree
#   install.sh status      what is installed
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
box=olo
tree=${OLO_TREE:-$HOME/olo}
commit=$(tr -d ' \n' < "$here/OLO_COMMIT")
repo=https://github.com/benmyles/olo
etc=/etc/olo
log=$HOME/olo-build.log

say() { printf '\n== %s\n' "$*"; }
die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }
put() { # put MODE SRC DST [sudo]: install only when different
    local mode=$1 src=$2 dst=$3 run=${4:-}
    if ! cmp -s "$src" "$dst" 2>/dev/null; then
        $run install -D -m "$mode" "$src" "$dst" && echo "  installed $dst"
    fi
}
subst() { # subst FILE: a copy with @HOME@ filled in (a file: sudo closes pipes)
    local out
    out=$(mktemp)
    sed "s|@HOME@|$HOME|g" "$1" > "$out"
    echo "$out"
}

preflight() {
    [[ $(uname -m) == aarch64 ]] || die "this is for ArmadaOS on aarch64"
    grep -qs '^NAME="\?Armada' /etc/os-release || die "this is for ArmadaOS"
    command -v distrobox >/dev/null || die "distrobox is missing"
    sudo -n true 2>/dev/null || die "needs sudo without a password (Armada's default for its user)"
}

make_box() {
    say "The '$box' distrobox"
    if ! distrobox list --no-color 2>/dev/null | awk -F'|' '{gsub(/ /,"",$2); print $2}' | grep -qx "$box"; then
        distrobox create --yes --name "$box" --image registry.fedoraproject.org/fedora-toolbox:44
    fi
    distrobox enter "$box" -- bash -lc "rpm -q git git-lfs >/dev/null || sudo dnf install -y -q git git-lfs"
    echo "  ready"
}

tree_at_commit() {
    say "Olo tree at $commit"
    if [[ ! -d $tree/.git ]]; then
        distrobox enter "$box" -- bash -lc "git clone '$repo' '$tree' && cd '$tree' && git lfs install --local && git lfs pull"
    fi
    cd "$tree"
    # Take our patches back out (newest first), so the tree is Olo's own.
    local p
    for p in $(ls -r "$here"/patches/*.patch); do
        if git apply --check -R "$p" 2>/dev/null; then git apply -R "$p"; fi
    done
    # The rav1d override (0003) changes Cargo.lock as cargo builds.
    git -c core.hooksPath=/dev/null checkout --quiet -- Cargo.lock
    if [[ $(git rev-parse HEAD) != "$commit"* ]]; then
        git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch --quiet origin
        git -c advice.detachedHead=false -c core.hooksPath=/dev/null checkout --quiet "$commit" || die "can't check out $commit (local changes in $tree?)"
    fi
    echo "  at $(git log -1 --format='%h %cs %s' | cut -c1-80)"
}

patch_tree() {
    say "Patches"
    cd "$tree"
    # rav1d 1.1.0 as published lacks src/arm/asm-offsets.h; Olo builds it from
    # vendor/rav1d, the published crate (Cargo's download, else crates.io's) plus it.
    if [[ ! -f vendor/rav1d/src/arm/asm-offsets.h ]]; then
        local crate
        crate=$(ls "$HOME"/.cargo/registry/cache/*/rav1d-1.1.0.crate 2>/dev/null | head -1)
        if [[ -z $crate ]]; then
            crate=$(mktemp --suffix=.crate)
            curl -fsSL https://static.crates.io/crates/rav1d/rav1d-1.1.0.crate -o "$crate"
        fi
        echo "1932f060d5e7bd49dc9f8b272c1dc5e9ce0ffe141c28be900265d3989b36c9ed  $crate" | sha256sum -c --quiet - || die "rav1d crate checksum mismatch"
        rm -rf vendor/rav1d && mkdir -p vendor/rav1d
        tar -xzf "$crate" -C vendor/rav1d --strip-components=1
        install -m 644 "$here/files/rav1d-asm-offsets.h" vendor/rav1d/src/arm/asm-offsets.h
        echo "  vendor/rav1d: rav1d 1.1.0 with src/arm/asm-offsets.h"
    fi
    for p in "$here"/patches/*.patch; do
        git apply "$p" && echo "  applied $(basename "$p")"
    done
    # libghostty-vt for aarch64 glibc: Olo vendors none, and Zig can't build
    # it on the Thor (it takes the Cortex-X3 for an SVE core). `just
    # ghostty-vt` builds it on the computer running just and uploads it.
    local lib=vendor/ghostty-vt/lib/aarch64-linux-gnu/libghostty-vt.a
    if [[ -f $here/.build/libghostty-vt.a ]]; then
        put 644 "$here/.build/libghostty-vt.a" "$lib"
    fi
    [[ -f $lib ]] || die "$lib is missing: run \`just ghostty-vt\` on a computer that can build it"
}

build() {
    say "Building in the '$box' distrobox (log: $log)"
    local stamp
    stamp=$(mktemp)
    # Olo's own setup: its build dependencies, its pinned nightly Rust, Git
    # LFS files, then a release build installed into ~/.local/bin. Its last
    # step (the login screen's entry) can't be done from inside the box and
    # says so; that entry is ours (below), so only the binaries count here.
    distrobox enter "$box" -- bash -lc "cd '$tree' && tools/setup.sh" > "$log" 2>&1 || true
    if [[ ! $HOME/.local/bin/olo-app-server -nt $stamp ]] && ! grep -q 'built, and installed in ~/.local/bin' "$log"; then
        tail -n 30 "$log" >&2
        die "the build failed (above; whole log in $log)"
    fi
    rm -f "$stamp"
    echo "  built and installed in ~/.local/bin ($(ls "$HOME"/.local/bin/olo-* | wc -l) programs)"
    # setup.sh runs Olo's tests, which build into target/debug (~8 GB).
    # Installs and in-place upgrades use only target/release, so drop it:
    # the Thor's disk filled up with it.
    rm -rf "$tree/target/debug"
    # Olo's programs look for fonts the box has and Armada lacks.
    distrobox enter "$box" -- bash -lc "mkdir -p ~/.local/share/fonts/olo && cp -rn /usr/share/fonts/. ~/.local/share/fonts/olo/" || true
    fc-cache -f >/dev/null
    local missing
    missing=$(for f in "$HOME"/.local/bin/olo-*; do file -b "$f" | grep -q ELF && ldd "$f" 2>/dev/null | grep 'not found'; done | sort -u || true)
    [[ -z $missing ]] || die "libraries missing on the host: $missing"
}

host_files() {
    say "Login session, switch and devices"
    put 755 "$here/files/bin/switch-to-olo" "$HOME/.local/bin/switch-to-olo"
    put 755 "$here/files/bin/olo-session-once" "$HOME/.local/bin/olo-session-once"
    put 755 "$here/files/olo-switch-worker" "$etc/olo-switch-worker" sudo
    put 755 "$here/files/olo-bottom-brightness" "$etc/olo-bottom-brightness" sudo
    put 644 "$(subst "$here/files/olo.desktop")" "$etc/wayland-sessions/olo.desktop" sudo
    put 644 "$here/files/60-olo-session-dirs.conf" /etc/sddm.conf.d/60-olo-session-dirs.conf sudo
    local launcher icon
    for launcher in "$HOME/.local/share/applications/switch-to-olo.desktop" "$HOME/Desktop/switch-to-olo.desktop"; do
        put 755 "$(subst "$here/files/switch-to-olo.desktop")" "$launcher"
    done
    icon=$(ls "$tree"/data/brand/sizes/olo-logo-on-dark-256.png 2>/dev/null | head -1)
    [[ -z $icon ]] || put 644 "$icon" "$HOME/.local/share/icons/hicolor/256x256/apps/olo-switch.png"
    # Olo's own udev rules (monitor brightness, input power, presence), and
    # ours: each Thor touch panel to its own display, and each backlight.
    local rule changed=no
    for rule in 70-olo-displays 95-olo-input 73-olo-presence; do
        cmp -s "$tree/data/udev/$rule.rules" "/etc/udev/rules.d/$rule.rules" || changed=yes
        put 644 "$tree/data/udev/$rule.rules" "/etc/udev/rules.d/$rule.rules" sudo
    done
    cmp -s "$here/files/udev/71-olo-thor-touch.rules" /etc/udev/rules.d/71-olo-thor-touch.rules || changed=yes
    put 644 "$here/files/udev/71-olo-thor-touch.rules" /etc/udev/rules.d/71-olo-thor-touch.rules sudo
    cmp -s "$here/files/udev/72-olo-thor-backlight.rules" /etc/udev/rules.d/72-olo-thor-backlight.rules || changed=yes
    put 644 "$here/files/udev/72-olo-thor-backlight.rules" /etc/udev/rules.d/72-olo-thor-backlight.rules sudo
    if [[ $changed == yes ]]; then
        sudo udevadm control --reload
        sudo udevadm trigger --action=change --subsystem-match=backlight
        local ev
        for ev in /sys/class/input/event*; do
            case $(cat "$ev/device/name") in *_touchscreen) sudo udevadm trigger --action=change "$ev" ;; esac
        done
        sudo udevadm settle
    fi
    # thor-pad-mouse, if installed: the controller is a mouse in Olo too.
    if [[ -f $HOME/.config/systemd/user/pad-mouse.service ]]; then
        local dropin=$HOME/.config/systemd/user/pad-mouse.service.d/olo.conf
        if ! cmp -s "$here/files/pad-mouse-olo.conf" "$dropin"; then
            put 644 "$here/files/pad-mouse-olo.conf" "$dropin"
            systemctl --user daemon-reload
            systemctl --user try-restart pad-mouse.service
        fi
    fi
    python3 "$here/tools/olo-displays.py"
    # OLO_AUTO_LOCK=off (.env): no lock that comes by itself; see the README.
    case ${OLO_AUTO_LOCK:-} in off|on) python3 "$here/tools/olo-auto-lock.py" "$OLO_AUTO_LOCK" ;; esac
}

uninstall() {
    say "Taking Olo out of the login session and devices"
    if grep -qs 'Session=olo.desktop' /etc/sddm.conf.d/zz-holo-autologin.conf; then
        sudo /usr/libexec/armada/session-control default-desktop
    fi
    sudo rm -rf "$etc" /etc/sddm.conf.d/60-olo-session-dirs.conf
    sudo rm -f /etc/udev/rules.d/70-olo-displays.rules /etc/udev/rules.d/95-olo-input.rules \
        /etc/udev/rules.d/73-olo-presence.rules /etc/udev/rules.d/71-olo-thor-touch.rules \
        /etc/udev/rules.d/72-olo-thor-backlight.rules
    sudo udevadm control --reload
    rm -f "$HOME/.local/bin/switch-to-olo" "$HOME/.local/bin/olo-session-once" \
        "$HOME/.local/share/applications/switch-to-olo.desktop" "$HOME/Desktop/switch-to-olo.desktop" \
        "$HOME/.local/share/icons/hicolor/256x256/apps/olo-switch.png"
    if [[ -f $HOME/.config/systemd/user/pad-mouse.service.d/olo.conf ]]; then
        rm -f "$HOME/.config/systemd/user/pad-mouse.service.d/olo.conf"
        rmdir --ignore-fail-on-non-empty "$HOME/.config/systemd/user/pad-mouse.service.d"
        systemctl --user daemon-reload
        systemctl --user try-restart pad-mouse.service
    fi
    echo "  Olo's programs stay in ~/.local/bin and its settings in ~/.config/olo; 'purge' removes the box and $tree."
}

purge() {
    uninstall
    say "Removing the '$box' distrobox and $tree"
    distrobox rm --force "$box" || true
    rm -rf "$tree"
    rm -f "$HOME"/.local/bin/olo-* "$HOME/.config/systemd/user/olo-sweep."* "$HOME/.config/systemd/user/timers.target.wants/olo-sweep.timer"
    systemctl --user daemon-reload
}

status() {
    echo "Olo commit pinned: $commit"
    [[ -d $tree/.git ]] && echo "Olo tree:          $(git -C "$tree" log -1 --format='%h %cs')"
    ls "$HOME/.local/bin/olo-session" >/dev/null 2>&1 && echo "installed:         $(ls "$HOME"/.local/bin/olo-* | wc -l) programs, built $(date -r "$HOME/.local/bin/olo-app-server" '+%F %R')"
    echo "login entry:       $(test -f $etc/wayland-sessions/olo.desktop && echo yes || echo no)"
    echo "autologin:         $(sed -n 's/^Session=//p' /etc/sddm.conf.d/zz-holo-autologin.conf)"
    echo "running:           $(pgrep -x olo-session >/dev/null && echo 'Olo session' || echo 'not Olo')"
    for ev in /sys/class/input/event*; do
        case $(cat "$ev/device/name") in *_touchscreen)
            echo "touch:             $(cat "$ev/device/name") -> $(udevadm info -q property -p "$ev" | sed -n 's/^WL_OUTPUT=//p')" ;;
        esac
    done
    for bl in /sys/class/backlight/*; do
        echo "backlight:         $(basename "$bl") -> $(udevadm info -q property -p "$bl" | sed -n 's/^OLO_CONNECTOR=//p') $(cat "$bl/brightness")/$(cat "$bl/max_brightness")"
    done
}

stay_awake() { # no sleep while building (logind lets only root ask from SSH)
    sudo -n systemd-inhibit --what=sleep:idle --who=olo-on-armada --why="Building Olo" sleep infinity &
    inhibitor=$!
    # Ending its sleep ends the inhibitor (sudo -> systemd-inhibit -> sleep).
    trap 'for p in $(pgrep -P "$inhibitor"); do sudo -n pkill -P "$p" 2>/dev/null; done; true' EXIT
}

case ${1:-install} in
    install) preflight; stay_awake; make_box; tree_at_commit; patch_tree; build; host_files
             say "Done. Switch with the 'Switch to Olo' launcher (or: just switch)." ;;
    uninstall) uninstall ;;
    purge) purge ;;
    status) status ;;
    *) die "usage: install.sh [install|uninstall|purge|status]" ;;
esac
