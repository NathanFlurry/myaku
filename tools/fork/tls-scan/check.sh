#!/bin/sh
# Everything about kept thread addresses in one command: the checks' own test, the source check over std/, and the
# scan of the inputs. Runs all three, also when one fails.
# Usage: check.sh <object, archive, program or toolchain folder>...    exit 0 only when all three pass
set -u
here=$(cd "$(dirname "$0")" && pwd)
[ $# -gt 0 ] || { echo "usage: check.sh <input>..." >&2; exit 2; }
worst=0
for step in "$here/test.sh" "$here/../tls-src-check.sh" "$here/run.sh"; do
    echo "---- $(basename "$step")"
    code=0
    if [ "$step" = "$here/run.sh" ]; then "$step" "$@" || code=$?; else "$step" || code=$?; fi
    echo "---- $(basename "$step"): exit $code"
    [ "$code" -le "$worst" ] || worst=$code
done
exit "$worst"
