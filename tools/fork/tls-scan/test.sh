#!/bin/sh
# Both checks against code whose answer is known, the files in seeds/, and the allow list's own rules.
# Usage: test.sh    needs the GNU assembler (AS) and what run.sh needs
set -eu
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bad=0
# say <what> <wanted> <got>
say() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "WRONG $1: wanted $2, got $3"; bad=1; fi; }
code() { rc=0; "$@" > "$tmp/out" 2>&1 || rc=$?; echo $rc; }
for f in kept reload; do "${AS:-as}" --64 -o "$tmp/$f.o" "$here/seeds/$f.s"; done

say 'kept addresses: exit code' 1 "$(code "$here/run.sh" --allow /dev/null "$tmp/kept.o")"
sed -n 's/^KEPT  \([^:]*\):.*/\1/p' "$tmp/out" | sort -u > "$tmp/found"
sed -n 's/^# finds //p' "$here/seeds/kept.s" | sort > "$tmp/wanted"
if diff "$tmp/wanted" "$tmp/found" > "$tmp/diff"; then
    echo "ok    each of the $(wc -l < "$tmp/wanted") functions that keep one is named, and no other"
else
    echo 'WRONG the functions named (< missed, > named without cause):'; grep '^[<>]' "$tmp/diff"; bad=1
fi
say 'the variable is named, whichever of its two parts is read first' 2 \
    "$(grep -Ec '^KEPT  seed\.(register|fresh_slow_path): address of tls_words ' "$tmp/out")"
say 'addresses read again: exit code' 0 "$(code "$here/run.sh" --allow /dev/null "$tmp/reload.o")"
grep '^KEPT' "$tmp/out" || :
say 'a call that cannot wait counts with --every-call' 1 "$(code "$here/run.sh" --allow /dev/null --every-call "$tmp/reload.o")"
say 'a file without code' 2 "$(code "$here/run.sh" "$here/seeds/kept.s")"

sed -n 's/^# finds \(.*\)/\1\t1\tkept on purpose here/p' "$here/seeds/kept.s" | head -10 > "$tmp/allow"
say 'ten allowed functions leave the rest' "$(($(wc -l < "$tmp/wanted") - 10))" \
    "$(code "$here/run.sh" --allow "$tmp/allow" "$tmp/kept.o" > /dev/null; sed -n 's/^KEPT  \([^:]*\):.*/\1/p' "$tmp/out" | sort -u | wc -l)"
printf 'seed.eleven\t1\tone more than ten\n' >> "$tmp/allow"
say 'an eleventh entry' 2 "$(code "$here/run.sh" --allow "$tmp/allow" "$tmp/kept.o")"
printf 'seed.two\t1\tone of its two is fine\n' > "$tmp/allow"
code "$here/run.sh" --allow "$tmp/allow" "$tmp/kept.o" > /dev/null
say 'one allowed address does not cover a second in the same function' '2 0' \
    "$(grep -c '^KEPT  seed\.two:' "$tmp/out" || :) $(grep -c '^allowed  seed\.two:' "$tmp/out" || :)"
printf 'seed.two\t2\tboth of its two are fine\n' > "$tmp/allow"
code "$here/run.sh" --allow "$tmp/allow" "$tmp/kept.o" > /dev/null
say 'two allowed addresses cover both' '0 1' \
    "$(grep -c '^KEPT  seed\.two:' "$tmp/out" || :) $(grep -c '^allowed  seed\.two:' "$tmp/out" || :)"
printf 'seed.register\t1\t\n' > "$tmp/allow"
say 'an entry without a reason' 2 "$(code "$here/run.sh" --allow "$tmp/allow" "$tmp/kept.o")"
say 'the allow list in use' 0 "$(code "$here/run.sh" "$tmp/reload.o")"

src=$here/../tls-src-check.sh
say 'source, kept addresses: exit code' 1 "$(code "$src" "$here/seeds/kept.blood.txt")"
named() { sed -n 's/^[^ ]*: \(std[^ ]*\) keeps.*/\1/p' "$tmp/out" | sort -u | tr '\n' ' '; }
say 'source, the functions named' "$(sed -n 's/^\/\/ finds \(std\)/\1/p' "$here/seeds/kept.blood.txt" | sort | tr '\n' ' ')" "$(named)"
code "$src" --ids "$here/seeds/kept.blood.txt" > /dev/null
say 'source, with thread ids' "$(sed -n 's/^\/\/ finds \(id \)\{0,1\}std/std/p' "$here/seeds/kept.blood.txt" | sort | tr '\n' ' ')" "$(named)"
say 'source, addresses read again: exit code' 0 "$(code "$src" --ids "$here/seeds/reload.blood.txt")"
grep ' keeps ' "$tmp/out" || :
say 'source, 400 random functions: none missed' 0 "$(code python3 "$here/fuzz-src.py" "$tmp" 0 399)"
say 'source, a folder without code' 2 "$(code "$src" "$here/seeds")"
exit $bad
