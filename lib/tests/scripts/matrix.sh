#!/bin/sh
# Runs the cancel-safety matrix: every public wait of the library against five rules (tests/matrix/table.blood says
# which), and prints the table.
#
#   tests/scripts/matrix.sh        all five runs: 200 seeded orders on one scheduler, 200 orders in real time on 1, 4 and
#                                  8 schedulers, where a task goes on at another scheduler after every wait, and 200 on
#                                  8 schedulers that take tasks from each other, as programs run by default
#   tests/scripts/matrix.sh 4      only the named runs, of: orders 1 4 8 steal
#   tests/scripts/matrix.sh --table   the run `orders`, and then the page docs/cancel-table.md on standard output; all
#                                  else goes to standard error. After a wait was added or changed:
#                                      mkdir -p target && tests/scripts/matrix.sh --table >target/cancel-table.md
#                                      mv target/cancel-table.md docs/cancel-table.md
#
# BLOOD and RUN are those of test.sh. LOGS is a folder that keeps the output of each run.
#
# Exits 1 if a public wait has no row, a cell failed, a cell is empty (neither tested in every run nor refused with a
# reason), or docs/cancel-table.md is not what the run `orders` says.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
[ $# -gt 0 ] || set -- orders 1 4 8 steal
page=
if [ "$1" = --table ]; then
    [ $# -eq 1 ] || { echo "usage: $0 --table" >&2; exit 2; }
    page=1
    set -- orders
    exec 3>&1 1>&2
fi
if [ -n "${LOGS:-}" ]; then logs=$LOGS; mkdir -p "$logs"; else logs=$(mktemp -d); trap 'rm -rf "$logs"' EXIT; fi
rm -f "$logs"/run-*.log
# A verdict that Blood kept from an earlier run would stand for no run at all.
export BLOOD_NO_VERDICT_CACHE=1
bad=0
for run in "$@"; do
    log="$logs/run-$run.log"
    case "$run" in
    orders) "$root/tests/scripts/test.sh" cheap tests/matrix --show-output --timeout 300 >"$log" 2>&1 ;;
    1 | 4 | 8)
        # Taking tasks from each other is off here, because it undoes the forced moves: a task that is sent away is taken
        # back at once.
        MYAKU_MATRIX=cores BLOOD_FIBER_WORKERS=$run BLOOD_FIBER_MIGRATE=1 BLOOD_FIBER_STEAL=0 \
            "$root/tests/scripts/test.sh" cheap tests/matrix --show-output --timeout 300 >"$log" 2>&1 ;;
    steal)
        MYAKU_MATRIX=cores BLOOD_FIBER_WORKERS=8 BLOOD_FIBER_MIGRATE=0 BLOOD_FIBER_STEAL=1 \
            "$root/tests/scripts/test.sh" cheap tests/matrix --show-output --timeout 300 >"$log" 2>&1 ;;
    *) echo "usage: $0 [orders] [1] [4] [8] [steal]" >&2; exit 2 ;;
    esac
    code=$?
    [ $code -eq 0 ] || bad=1
    echo "run $run: exit $code, $(grep 'picked=' "$log" | tail -1)"
done
grep -hE '^cell .* FAILED|^no row for|^a row, but|^listed, but|^refused .*\[|^blood trap|timed out' "$logs"/run-*.log | sort -u
awk -v runs="$*" '
    BEGIN { need = split(runs, r, " ") }
    FNR == 1 { file++ }
    $1 == "row" && !($2 in row) { row[$2] = 1; order[++rows] = $2 }
    $1 == "refused" && NF > 3 && $3 ~ /^[1-5]$/ { why = $0; sub(/^[^ ]+ [^ ]+ [^ ]+ /, "", why); no[$2, $3] = why }
    $1 == "try" { tried[FILENAME, $2 " " $3] = 1 }
    $1 == "cell" { delete tried[FILENAME, $2 " " $3] }
    $1 == "cell" && $4 == "ok" { ran[$2, $3, file] = 1 }
    END {
        # A trap or a wait that never ended leaves no answer.
        for (t in tried) { split(t, part, SUBSEP); sub(/.*run-/, "", part[1]); sub(/\.log$/, "", part[1]); print "no answer from " part[2] " in run " part[1] }
        printf "%-36s %s\n", "wait", "rule 1    rule 2    rule 3    rule 4    rule 5"
        for (i = 1; i <= rows; i++) {
            line = sprintf("%-36s", order[i])
            for (rule = 1; rule <= 5; rule++) {
                n = 0
                for (f = 1; f <= need; f++) if ((order[i], rule, f) in ran) n++
                if ((order[i], rule) in no) { word = "refused"; refused++ }
                else if (n == need) { word = "tested"; tested++ }
                else { word = "EMPTY"; empty++ }
                line = line sprintf(" %-9s", word)
            }
            print line
        }
        printf "\nmatrix: waits=%d rules=5 cells=%d tested=%d refused=%d empty=%d runs=%d\n", rows, rows * 5, tested, refused, empty, need
        exit rows == 0 || empty > 0
    }' "$logs"/run-*.log || bad=1

# Prints the page. Its own text says only what holds for every row. What differs between waits comes from the run: the lines
# `refused` and `remark`, and the word `as-ever` that a cell of rule 4 prints about itself.
page() { awk '
    # Capital first letter; names of the library as code, without its name in front.
    function tidy(text,   out) {
        out = ""
        while (match(text, /(myaku\.)?[A-Za-z_]+(\.[A-Za-z_]+)+/)) {
            out = out substr(text, 1, RSTART - 1) "`" name_of(substr(text, RSTART, RLENGTH)) "`"
            text = substr(text, RSTART + RLENGTH)
        }
        text = out text
        return toupper(substr(text, 1, 1)) substr(text, 2)
    }
    function name_of(name) { sub(/^myaku\./, "", name); return name }
    function more(name, rule) { return (name, rule) in said ? ": " said[name, rule] : "" }
    function line(name,   ends, late, kept) {
        ends = (name, 5) in no ? "**No:** " no[name, 5] : "Yes" more(name, 5)
        late = (name, 4) in ever ? "**Works as ever**" more(name, 4) : "Fails, and takes nothing"
        kept = (name, 1) in no ? tidy(no[name, 1]) : (name, 1) in said ? tidy(said[name, 1]) : "Nothing it took is lost"
        if (kept ~ /^It takes nothing: it waits for a state/) kept = "It takes nothing"
        return "| `" name_of(name) "` | " substr(tidy("x" ends), 2) " | " late " | " kept " |"
    }
    $1 == "row" && !($2 in row) { row[$2] = 1; order[++rows] = $2 }
    ($1 == "refused" || $1 == "remark") && NF > 3 && $3 ~ /^[1-5]$/ {
        text = $0; sub(/^[^ ]+ [^ ]+ [^ ]+ /, "", text)
        if ($1 == "refused") no[$2, $3] = text; else said[$2, $3] = text
    }
    $1 == "cell" && $4 == "ok" { for (i = 5; i <= NF; i++) if ($i == "as-ever") ever[$2, $3] = 1 }
    END {
        print "# What a cancel ends"
        print ""
        print "<!-- Written by tests/scripts/matrix.sh --table. Change the tests in tests/matrix/, not this file. -->"
        print ""
        print "Every public wait of the library, and what a cancel does to it. **This page is written by the tests.** Behind each row"
        print "stand up to five checks, each over 200 task orders, and a public wait without a row fails the tests."
        print ""
        print "| Column | Question |"
        print "|---|---|"
        print "| A cancel ends it | The task sleeps in the wait, nothing comes, and its scope is cancelled. Does the wait end? |"
        print "| In a cancelled scope | The scope was cancelled before the call, and what the call waits for is there. What does it do? |"
        print "| What it holds | The cancel comes while the wait takes or gives something. What becomes of that? |"
        print ""
        print "The [waits of the standard library](limits.md#waits-that-a-cancel-does-not-end) that go on are on the page about limits. How to stop work is on"
        print "the guide page about [`Cancel`](guide/03-cancel.md)."
        print ""
        for (pass = 1; pass <= 2; pass++) {
            print pass == 1 ? "## Waits that go on\n\nLook here first. A cancelled task stays in these until they are over.\n" : "\n## Waits that a cancel ends\n"
            print "| Wait | A cancel ends it | In a cancelled scope | What it holds |"
            print "|---|---|---|---|"
            for (i = 1; i <= rows; i++) if (((order[i], 5) in no) == (pass == 1)) print line(order[i])
        }
    }' "$logs"/run-orders.log; }

if [ -n "$page" ]; then
    [ $bad -eq 0 ] || { echo "$0: no page, because the matrix did not pass" >&2; exit 1; }
    page >&3
    exit
fi
# The page in the repository has to be the one that this run would write.
case " $* " in *" orders "*)
    if [ $bad -eq 0 ] && ! page | diff "$root/docs/cancel-table.md" -; then
        echo "docs/cancel-table.md (<) is not what the tests say (>): write it again with $0 --table"
        bad=1
    fi ;;
esac
exit $bad
