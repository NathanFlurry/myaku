#!/bin/sh
# Checks the pages under docs/: builds and runs every example they link, and compares what each prints with the page.
#
#   docs/scripts/check.sh            every page
#   docs/scripts/check.sh 03 05      only the pages of the guide whose file names start with these numbers
#
# BLOOD is the compiler to use (default: the one on PATH). RUN is put in front of it and of the programs, for a
# resource limit for example. ROUNDS is how often each program runs on each number of schedulers (default 3).
#
# An example is one file, linked from its page:
#   - a program has `pub fn main`. It runs with 1 and with 4 schedulers and must exit 0 and print what the page shows
#     in the first ```text block after the words "`<file name>` prints";
#   - a file of tests has no `main`. `blood test` must pick at least one test, and all must pass.
#
# Also checked, in check.py: each ```blood block of a page is a part of an example that page links; links lead
# somewhere; every example is linked; no page or example holds a sentence
# known to be wrong, or a path of somebody's machine.
# AUDIT_WORDS adds words no page or example may hold (separated by |, any case).
#
# Exits 1 if anything fails, after it has tried everything.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
blood=${BLOOD:-blood}
ws="$root/target/docs"
echo "check.sh: blood=$(command -v "$blood" || echo "$blood (not found)") run=${RUN:-none}" >&2

# Writes one package per example into $ws, and $ws/list with a line for each: kind, package, file. The store in
# $ws/.blood stays, so a second run is quick.
mkdir -p "$ws"
bad=0 programs=0 tests=0 runs=0
rm -f "$ws/list"
python3 "$root/docs/scripts/check.py" "$root" "$ws" "$@" || bad=1
# Without the list the numbers on the command line were wrong.
[ -f "$ws/list" ] || exit 1
rm -rf "$ws/myaku"
cp -R "$root/myaku" "$ws/myaku"
cd "$ws"

fail() { echo "FAILED $*"; bad=1; }
while read -r kind package file <&3; do
    if [ "$kind" = tests ]; then
        tests=$((tests + 1))
        # shellcheck disable=SC2086
        if ${RUN:-} "$blood" test "$package" --timeout 60 >"$package.log" 2>&1 && grep -q 'picked=[1-9]' "$package.log"; then
            echo "ok $file ($(grep -o 'passed=[0-9]*' "$package.log" | tail -1))"
        else
            fail "$file: its tests do not pass"
            tail -n 30 "$package.log"
        fi
        continue
    fi
    programs=$((programs + 1))
    rm -f "$package.bin"
    # shellcheck disable=SC2086
    if ! ${RUN:-} "$blood" build "$package.main" -o "$package.bin" >"$package.log" 2>&1; then
        fail "$file does not build"
        tail -n 30 "$package.log"
        continue
    fi
    good=1
    for workers in 1 4; do
        round=0
        while [ "$round" -lt "${ROUNDS:-3}" ]; do
            round=$((round + 1)) runs=$((runs + 1)) code=0
            # shellcheck disable=SC2086
            BLOOD_FIBER_WORKERS=$workers ${RUN:-} timeout 60 "./$package.bin" >"$package.out" 2>"$package.err" || code=$?
            # Compared after a crash too: the report below reads the file, and `set -e` would end the script without it.
            diff "$package.expected" "$package.out" >"$package.diff" || [ "$code" -ne 0 ] || code="0, another text"
            if [ "$code" != 0 ]; then
                fail "$file with $workers schedulers, round $round: exit $code, the page (<) against the program (>):"
                cat "$package.diff"
                tail -n 5 "$package.err"
                good=0
                break
            fi
        done
    done
    [ "$good" -eq 0 ] || echo "ok $file"
done 3<list
echo "programs=$programs tests=$tests runs=$runs"
[ "$bad" -eq 0 ] && echo "docs: ok"
exit "$bad"
