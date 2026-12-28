#!/bin/sh
# Build this checkout's compiler and std store into a folder: <out>/blood and <out>/std-store.
#
#   build.sh <out folder> [all|std|compiler]
#
# `std` seals the store again with the compiler already in <out>, enough after a change in std/ alone.
#
# SEED=<blood binary>    what builds the compiler (default: the `blood` on PATH)
# RUN=<prefix command>   wraps the two heavy steps, for example to cap memory: they peak near 10 GB
# CHECK=0                leaves out the search for thread addresses that a task may take to another thread
# KEEP=1                 keeps <out>/build, about 2 GB, which makes the next build faster
#
# An installed toolchain is only read: the script refuses to write where one lives.
set -eu
src=$(cd "$(dirname "$0")/../.." && pwd)
[ $# -ge 1 ] || { echo "usage: build.sh <out folder> [all|std|compiler]" >&2; exit 2; }
step=${2:-all}
case $step in all | std | compiler) ;; *) echo "build.sh: no step $step" >&2; exit 2 ;; esac
mkdir -p "$1"
out=$(cd "$1" && pwd -P)
home=$(cd "$HOME/.blood" 2>/dev/null && pwd -P || echo "$HOME/.blood")
case $out/ in "$home"/*) echo "build.sh: $out belongs to the installed toolchain" >&2; exit 2 ;; esac
seed=${SEED:-$(command -v blood)}
ws=$out/build
run() { env BLOOD_STD_STORE=0 BLOOD_CALLS=off ${RUN:-} "$@"; }

# Only the packages the compiler is built from.
mkdir -p "$ws"
cp "$src/package.blood" "$ws/package.blood"
printf 'Workspace { members: ["std", "compiler", "pkg/*"] }\n' >"$ws/workspace.blood"
grep -v '^ *#' "$src/tools/bootstrap-members.txt" | grep . | while IFS= read -r member; do
    rm -rf "${ws:?}/$member"
    mkdir -p "$ws/$member"
    cp -Rp "$src/$member/." "$ws/$member/"
done
cd "$ws"

if [ "$step" != std ]; then
    run "$seed" build blood.drive.main -o "$ws/blood.new"
    # Strip before sealing: a store is tied to the binary that sealed it.
    strip "$ws/blood.new"
    mv -f "$ws/blood.new" "$out/blood"
fi
if [ "$step" != compiler ]; then
    chmod -R u+rwX "$out/std-store" "$out/std-store.new" 2>/dev/null || :
    rm -rf "$out/std-store.new"
    run "$out/blood" build --std-store "$out/std-store.new"
    chmod -R u+rwX "$out/std-store.new"
    rm -rf "$out/std-store"
    mv "$out/std-store.new" "$out/std-store"
fi
cd "$out"
# Last, so that a finding still leaves a toolchain to look at: its text is what the scan reads.
if [ "${CHECK:-1}" != 0 ]; then
    bad=0
    "$src/tools/fork/tls-audit.sh" || bad=1
    "$src/tools/fork/tls-src-check.sh" || bad=1
    [ ! -d "$out/std-store" ] || run "$src/tools/fork/tls-scan/run.sh" "$out" || bad=1
fi
[ -n "${KEEP:-}" ] || { chmod -R u+rwX "$ws"; rm -rf "$ws"; }
"$out/blood" --version
[ "${bad:-0}" = 0 ] || { echo "build.sh: a thread address may cross a wait, see above (CHECK=0 leaves this out)" >&2; exit 1; }
