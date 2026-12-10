#!/usr/bin/env bash
# Build libghostty-vt.a for aarch64 Linux (glibc) into .build/, with Olo's own
# script at the pinned Olo commit. Olo vendors no such build, and Zig can't
# make it on the Thor itself (LLVM takes its Cortex-X3 for a core with SVE,
# which the kernel doesn't enable: the build runner dies of an illegal
# instruction). Zig cross-compiles, so any Apple Silicon Mac or x86_64 Linux
# machine will do; the target is generic ARMv8, safe on the Thor.
set -euo pipefail
cd "$(dirname "$0")/.."
out=.build/libghostty-vt.a
commit=$(tr -d ' \n' < OLO_COMMIT)
if [[ -f $out && -f .build/libghostty-vt.commit && $(cat .build/libghostty-vt.commit) == "$commit" ]]; then
    echo "$out is current (Olo $commit)"
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tools" .build
curl -fsSL "https://raw.githubusercontent.com/benmyles/olo/$commit/tools/build-ghostty-vt.sh" -o "$work/tools/build-ghostty-vt.sh"
(cd "$work" && bash tools/build-ghostty-vt.sh --target aarch64-linux-gnu)
cp "$work/vendor/ghostty-vt/lib/aarch64-linux-gnu/libghostty-vt.a" "$out"
echo "$commit" > .build/libghostty-vt.commit
echo "built $out ($(du -h "$out" | cut -f1)) for Olo $commit"
