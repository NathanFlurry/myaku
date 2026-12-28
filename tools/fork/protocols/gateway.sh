#!/bin/sh
# Build examples/llm-gateway and run its self-test on both task layers: an upstream, the gateway and a client in one
# process, 1,024 streams at once.
#
#   gateway.sh <blood binary> <workspace holding std/>
#
# TIMES (3) runs for each layer, DURATION_MS (10000) and STREAMS (1024) for each run. RUN=<prefix command> wraps each.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
blood=$1
ws=$2
LOGS=${LOGS:-$ws/logs}
mkdir -p "$LOGS"
EXTRA_MEMBERS=examples/llm-gateway "$here/packages.sh" "$ws"
mkdir -p "$ws/examples"
rsync -a --delete "$here/../../../examples/llm-gateway" "$ws/examples/"
# The program provides PoolTasks, so BLOOD_TASKS picks the layer.
(cd "$ws" && ${RUN:-} "$blood" build --release llm_gateway.main -o "$ws/llm-gateway") >"$LOGS/gateway-build.log" 2>&1 || { tail -5 "$LOGS/gateway-build.log"; exit 1; }
ulimit -n 16384 2>/dev/null || ulimit -n "$(ulimit -Hn)"
status=0
for layer in "threads 1" "fibers 1" "fibers 4"; do
    set -- $layer
    i=0
    while [ $i -lt "${TIMES:-3}" ]; do
        i=$((i + 1))
        out=$(BLOOD_TASKS=$1 BLOOD_FIBER_WORKERS=$2 ${RUN:-} timeout 120 "$ws/llm-gateway" --streams "${STREAMS:-1024}" --duration-ms "${DURATION_MS:-10000}" --interval-ms 1000 2>&1) || status=1
        name=$1; [ "$1" = threads ] || name="$1, $2 scheduler(s)"
        echo "gateway, $name: $(printf '%s\n' "$out" | tail -1)"
    done
done
exit $status
