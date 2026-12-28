#!/bin/sh
# Runs the cancel-safety matrix: every public wait of the library against five rules (tests/matrix/table.blood says
# which), and prints the table.
#
#   tests/scripts/matrix.sh        all five runs: 200 seeded orders on one scheduler, 200 orders in real time on 1, 4 and
#                                  8 schedulers, where a task goes on at another scheduler after every wait, and 200 on
#                                  8 schedulers that take tasks from each other, as programs run by default
#   tests/scripts/matrix.sh 4      only the named runs, of: orders 1 4 8 steal
#
# BLOOD and RUN are those of test.sh. LOGS is a folder that keeps the output of each run.
#
# Exits 1 if a public wait has no row, a cell failed, or a cell is empty: neither tested in every run nor refused with a
# reason.
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
[ $# -gt 0 ] || set -- orders 1 4 8 steal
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
exit $bad
