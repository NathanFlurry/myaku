#!/bin/sh
# Find a thread's address that machine code uses after a call in which the task may have moved to another thread.
# Usage: run.sh [--allow FILE] [--also FILE] [--every-call] <object, archive, program or toolchain folder>...
#   A toolchain folder (build.sh's <out>) stands for the std archives in its std-store, each scanned alone.
#   --allow       another list than allow.txt; /dev/null for none
#   --also        a second list, of the program that is scanned: its own functions, by the same rules
#   --every-call  also calls that cannot wait. For an audit: such an address is not wrong.
# Exit 0: nothing found that is not allowed. 1: findings. 2: the input or the allow list is no good.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
allow=$here/allow.txt also=/dev/null every=
while [ $# -gt 0 ]; do
    case $1 in
        --allow) allow=$2; shift 2 ;;
        --also) also=$2; shift 2 ;;
        --every-call) every=--every-call; shift ;;
        -h|--help) sed -n '2,9s/^# \{0,1\}//p' "$0"; exit 0 ;;
        *) break ;;
    esac
done
[ $# -gt 0 ] || { echo "usage: run.sh [--allow FILE] [--also FILE] [--every-call] <input>..." >&2; exit 2; }
# llvm-objdump writes another text.
objdump=${OBJDUMP:-objdump}
"$objdump" --version | grep -q 'GNU objdump' || { echo "tls-scan: $objdump is not GNU objdump; set OBJDUMP" >&2; exit 2; }
scan() { python3 -I "$here/scan.py" --allow "$allow" --also "$also" --objdump "$objdump" $every "$@"; }
worst=0
for input in "$@"; do
    if [ -d "$input" ]; then
        list=$(find "$input" -name 'libblood_std-*.a' | sort)
        [ -n "$list" ] || { echo "tls-scan: no std archive below $input" >&2; exit 2; }
    else
        list=$input
    fi
    # One at a time: two archives define the same names.
    while IFS= read -r one; do
        [ $# -eq 1 ] && [ "$list" = "$one" ] || echo "== $one"
        code=0
        scan "$one" || code=$?
        [ $code -le $worst ] || worst=$code
    done <<LIST
$list
LIST
done
exit $worst
