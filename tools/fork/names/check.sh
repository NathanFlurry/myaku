#!/bin/sh
# Look up every name on the page NAMES.md that starts with `std.`, and fail if std does not have one.
#
#   names/check.sh <blood binary> <workspace holding std/> [page]
#
# RUN=<prefix command> wraps the command. A name that is written as a wish has no `std.` in front of it.
set -eu
blood=$1
ws=$2
page=${3:-$(cd "$(dirname "$0")" && pwd)/NAMES.md}
names=$(grep -oE '\bstd\.[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*' "$page" | sort -u)
[ -n "$names" ] || { echo "names page: no name found in $page"; exit 1; }
cd "$ws"
# One call for all names: it says each that is missing.
# shellcheck disable=SC2086
if out=$(${RUN:-} "$blood" show --sig $names 2>&1 >/dev/null); then
    echo "names page: $(echo "$names" | wc -l) names, all in std"
    exit 0
fi
echo "$out" | grep '^error' | cut -c1-200
echo "names page: failed"
exit 1
