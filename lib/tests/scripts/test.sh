#!/bin/sh
# Runs Myaku's tests on one of the two task layers.
#
#   tests/scripts/test.sh threads              every task is an OS thread
#   tests/scripts/test.sh cheap                every task is a small stack
#   tests/scripts/test.sh cheap myaku -k watch   anything after the layer goes to `blood test`
#   tests/scripts/test.sh matrix               the cancel-safety matrix, also across cores (matrix.sh)
#
# The first two run the cells of the matrix too, once each: on threads in the machine's order, on cheap tasks in seeded
# orders. Only `matrix` runs them across cores and fails for a cell that is empty.
#
# BLOOD is the compiler to use (default: the one on PATH). RUN is put in front of it, for a resource
# limit for example.
#
# The tests name `std.tasks.PoolTasks`, std's thread layer. For the cheap layer this script tests a
# copy of the workspace in which that name is `std.tasks.FiberTasks`. The copy goes away once the
# std in use can switch the layer of a whole run from the environment.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
blood=${BLOOD:-blood}
layer=${1:-}
[ $# -gt 0 ] && shift
case "$layer" in
threads) cd "$root" ;;
matrix) exec "$root/tests/scripts/matrix.sh" "$@" ;;
cheap)
    # Not under .blood/: a workspace inside a store folder is refused on its second run.
    copy="$root/target/cheap"
    mkdir -p "$copy"
    # The copy keeps its own store, so a second run is as quick as the first layer's.
    for d in myaku tests examples; do rm -rf "$copy/$d"; cp -R "$root/$d" "$copy/$d"; done
    cp "$root/workspace.blood" "$copy/"
    find "$copy/myaku" "$copy/tests" "$copy/examples" -name '*.blood' \
        -exec sed -i 's/std\.tasks\.PoolTasks/std.tasks.FiberTasks/g' {} +
    cd "$copy"
    ;;
*) echo "usage: $0 threads|cheap [blood test arguments], or $0 matrix [runs]" >&2; exit 2 ;;
esac
# On stderr, so that a run on the wrong compiler or without its limit is seen at once.
echo "test.sh: layer=$layer blood=$(command -v "$blood" || echo "$blood (not found)") run=${RUN:-none}" >&2
# shellcheck disable=SC2086
exec ${RUN:-} "$blood" test "$@"
