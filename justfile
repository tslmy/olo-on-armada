set shell := ["bash", "-euo", "pipefail", "-c"]
set dotenv-load

# Run these from a computer with SSH access to the handheld (see env.example).

default:
    @just --list

# Syntax checks. Needs no handheld.
check:
    bash -n install.sh tools/remote.sh tools/build-ghostty-vt.sh files/bin/switch-to-olo files/bin/olo-session-once files/olo-switch-worker files/toolbox
    python3 -B -c 'import ast, sys; [ast.parse(open(f).read(), f) for f in sys.argv[1:]]' tools/*.py

# libghostty-vt for aarch64, built here (Zig can't build it on the Thor).
ghostty-vt:
    tools/build-ghostty-vt.sh

_upload: ghostty-vt
    COPYFILE_DISABLE=1 tar --no-xattrs --exclude=__pycache__ -cf - OLO_COMMIT install.sh patches files tools .build/libghostty-vt.a | tools/remote.sh 'rm -rf ~/.local/share/olo-on-armada && mkdir -p ~/.local/share/olo-on-armada && tar -xf - -C ~/.local/share/olo-on-armada'

# Build Olo at the pinned commit in a distrobox and install it. Safe to rerun. 30-90 min the first time.
install: _upload
    tools/remote.sh "OLO_AUTO_LOCK=${OLO_AUTO_LOCK:-} ~/.local/share/olo-on-armada/install.sh install"

# Pin Olo's latest commit (or the one given), then install it.
update commit="":
    c='{{commit}}'; [[ -n $c ]] || c=$(git ls-remote https://github.com/benmyles/olo HEAD | cut -f1); echo "$c" > OLO_COMMIT; echo "pinned Olo $c"
    just install

# Log in to Olo now (the current session closes). Logging out of Olo returns to Armada Desktop.
switch:
    tools/remote.sh '~/.local/bin/switch-to-olo'

# Back to Armada Desktop (Plasma) now.
desktop:
    tools/remote.sh 'steamos-session-select desktop'

# Olo locking by itself (display off, screen saver, away): off or on.
auto-lock mode: _upload
    tools/remote.sh 'python3 ~/.local/share/olo-on-armada/tools/olo-auto-lock.py {{mode}}'

# What is installed and running.
status: _upload
    tools/remote.sh '~/.local/share/olo-on-armada/install.sh status'

# Take Olo off the login screen and devices; keep the build (purge removes it too).
uninstall: _upload
    tools/remote.sh '~/.local/share/olo-on-armada/install.sh uninstall'

purge: _upload
    tools/remote.sh '~/.local/share/olo-on-armada/install.sh purge && rm -rf ~/.local/share/olo-on-armada'

# Touch on both screens, in a running Olo session. Uses sudo; hands off.
test-touch: _upload
    tools/remote.sh 'sudo python3 -B ~/.local/share/olo-on-armada/tools/touch-test.py'

# The controller as a mouse in a running Olo session. Uses sudo; hands off.
test-gamepad: _upload
    tools/remote.sh 'sudo python3 -B ~/.local/share/olo-on-armada/tools/gamepad-test.py'

# The pointer shows all over an external display, in a running Olo session. Uses sudo; hands off, ~1 min.
test-cursor output="DP-1": _upload
    tools/remote.sh 'sudo python3 -B ~/.local/share/olo-on-armada/tools/cursor-test.py {{output}}'

test: test-touch test-gamepad

# The last build's log.
log:
    tools/remote.sh 'tail -n 60 ~/olo-build.log'
