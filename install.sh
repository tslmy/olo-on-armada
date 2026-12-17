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
    # Take our patches back out (newest first), so the tree is Olo's own:
    # the ones applied here last time, which an update may have dropped.
    local p applied
    applied=$(git rev-parse --git-path olo-on-armada)
    [[ -d $applied ]] || applied=$here/patches
    for p in $(ls -r "$applied"/*.patch 2>/dev/null); do
        if git apply --check -R "$p" 2>/dev/null; then git apply -R "$p"; fi
    done
    # Until December 2026 this put rav1d there itself; Olo has its own now.
    if [[ -d vendor/rav1d && -z $(git ls-files vendor/rav1d | head -1) ]]; then rm -rf vendor/rav1d; fi
    # Checked out in the box, which has Git LFS (Armada doesn't).
    distrobox enter "$box" -- bash -lc "cd '$tree' && git -c core.hooksPath=/dev/null checkout --quiet -- Cargo.lock"
    if [[ $(git rev-parse HEAD) != "$commit"* ]]; then
        git cat-file -e "$commit^{commit}" 2>/dev/null || git fetch --quiet origin
        distrobox enter "$box" -- bash -lc "cd '$tree' && git -c advice.detachedHead=false -c core.hooksPath=/dev/null checkout --quiet '$commit' && git lfs pull" || die "can't check out $commit (local changes in $tree?)"
    fi
    echo "  at $(git log -1 --format='%h %cs %s' | cut -c1-80)"
}

patch_tree() {
    say "Patches"
    cd "$tree"
    local p applied
    applied=$(git rev-parse --git-path olo-on-armada)
    rm -rf "$applied" && mkdir -p "$applied"
    for p in "$here"/patches/*.patch; do
        git apply "$p" || die "$(basename "$p") doesn't apply to Olo $commit"
        cp "$p" "$applied/"
        echo "  applied $(basename "$p")"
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
    cd "$tree"
    : > "$log"
    # What Olo's tools/setup.sh does to build, without its host side (which
    # layers packages on an atomic system): build dependencies, Olo's
    # pinned nightly Rust.
    distrobox enter "$box" -- bash -lc "cd '$tree' && set -e
        missing=\$(bash tools/setup.sh --missing build run dev)
        [ -z \"\$missing\" ] || sudo dnf install -y \$missing
        command -v rustup >/dev/null || [ -x ~/.cargo/bin/rustup ] || { sudo dnf install -y rustup; rustup-init -y --profile minimal --default-toolchain none --no-modify-path; }
        PATH=\$HOME/.cargo/bin:\$PATH rustup toolchain install" >> "$log" 2>&1 ||
        { tail -n 30 "$log" >&2; die "the build's dependencies didn't install (above; whole log in $log)"; }
    # Olo's own build and install into ~/.local/bin: on the host, building in
    # the box (files/toolbox). It checks the host has the libraries first.
    local shim
    shim=$(mktemp -d)
    install -m 755 "$here/files/toolbox" "$shim/toolbox"
    if ! PATH="$shim:$PATH" OLO_TOOLBOX="$box" OLO_SKIP_UI_LINT=1 SESSIONS="$etc/wayland-sessions" tools/install-session.sh >> "$log" 2>&1; then
        tail -n 30 "$log" >&2
        die "the build failed (above; whole log in $log)"
    fi
    rm -rf "$shim"
    # (Else Olo's own updater would look for a real toolbox of that name.)
    rm -f "$HOME/.local/share/olo/toolbox"
    tools/dev/sweep --install > /dev/null || true
    echo "  built and installed in ~/.local/bin ($(ls "$HOME"/.local/bin/olo-* | wc -l) programs)"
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
