#!/bin/sh
# Build the program in names/ against a workspace's std and check that every public name of the fork is
# there: they work and answer the same on both layers, and those about the schedulers answer without one.
#
#   names.sh <blood binary> <workspace holding std/>
#
# The workspace must list "names" among its members. RUN=<prefix command> wraps each command.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
blood=$1
ws=$2
rm -rf "$ws/names"
cp -R "$here/names" "$ws/names"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cd "$ws"
${RUN:-} "$blood" build names.main -o "$out/names" >"$out/build" 2>&1 || { cat "$out/build"; exit 1; }

status=0
want='sets=107 blocks=true waits=true values=true chan_source=true'
got=$(${RUN:-} "$out/names")
if [ "$got" = "config: true TaskLayer.Fibers TaskLayer.Threads
threads: $want
fibers:  $want
test mode: true" ]; then echo "working names: ok on both layers"; else echo "working names: got $got"; status=1; fi

for name in runtime_stats dump_tasks; do
    # `dump_tasks` before the first scope says that no cheap task has run, `runtime_stats` that nothing was counted.
    case $(${RUN:-} "$out/names" "$name" 2>&1) in
        *"schedulers: []"* | *"no cheap task has run"*) echo "$name: ok" ;;
        *) echo "$name: failed"; status=1 ;;
    esac
done

# The page of names: every name on it is in std, and the forms it promises work.
RUN=${RUN:-} "$here/names/check.sh" "$blood" "$ws" || status=1
${RUN:-} "$out/names" page || status=1
exit $status
