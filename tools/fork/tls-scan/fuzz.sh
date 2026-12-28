#!/bin/sh
# The scan against programs that really change threads. Not part of test.sh: it needs clang, gcc and a CPU with
# wrfsbase, and takes about 20 s for each seed.
# Usage: fuzz.sh <scratch folder> [first seed] [seeds]
#
# Each seed makes 250 random C functions that take addresses of a thread-local array, keep, pass and read them around
# calls to `blood$wait`, in branches, loops and jump tables, put them into the owner word of a lock and take them out of
# it, with floating-point numbers alive beside them. That call moves the thread pointer to the next of 61
# copies of the thread's block, as a stolen task would find it, so a kept address reads a wrong number and the
# function reports itself. Six compiler settings. A function that did so and that the scan does not name is a miss:
# exit 1. The scan also names functions whose bad path no argument took; those are counted as extra.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
[ $# -gt 0 ] || { echo "usage: fuzz.sh <scratch folder> [first seed] [seeds]" >&2; exit 2; }
mkdir -p "$1" && cd "$1"
first=${2:-1} count=${3:-4}
clang -O2 -fPIC -c "$here/seeds/moves.c" -o moves.o
stale=0 missed=0 extra=0 seed=$first
while [ "$seed" -lt $((first + count)) ]; do
    python3 -I "$here/seeds/random_c.py" "$seed" 250 > p.c
    for cc in "clang -O0" "clang -O1" "clang -O2 -mavx2" "clang -O3 -fno-omit-frame-pointer -mavx2" "gcc -O1" "gcc -O2"; do
        $cc -w -fPIC -fno-stack-protector -c p.c -o p.o
        clang p.o moves.o -o p
        ./p > ran
        sort ran > really
        code=0
        "$here/run.sh" --allow /dev/null p.o > scan.txt || code=$?
        [ $code -le 1 ] || { cat scan.txt; exit 2; }
        sed -n 's/^KEPT  \(f[0-9]*\):.*/\1/p' scan.txt | sort -u > named
        m=$(comm -23 really named | tr '\n' ' ')
        [ -z "$m" ] || echo "seed $seed, $cc: missed $m"
        stale=$((stale + $(wc -l < really))) missed=$((missed + $(comm -23 really named | wc -l)))
        extra=$((extra + $(comm -13 really named | wc -l)))
    done
    seed=$((seed + 1))
done
echo "fuzz: $count seeds, $((count * 6)) builds, $stale functions used a wrong address, $missed missed, $extra extra"
[ "$stale" -gt 0 ] && [ "$missed" -eq 0 ]
