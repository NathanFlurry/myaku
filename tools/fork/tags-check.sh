#!/bin/sh
# Check that every change the fork makes in an upstream file of std carries `// fork:fiber` on one of its
# lines, so a merge from upstream shows what is ours. Files the fork created carry no tags.
#
#   tags-check.sh <upstream commit>
#
# Prints the changes without a tag and fails if there is one. Needs a git checkout.
set -eu
cd "$(dirname "$0")/../.."
git diff "$1" --diff-filter=M --unified=0 -- std | awk '
    function close_hunk() { if (open && !tagged) { print file " " at; bad = 1 } open = 0 }
    /^diff / { close_hunk(); next }
    /^\+\+\+ / { file = substr($2, 3); next }
    /^@@ / { close_hunk(); at = $3; open = 1; tagged = 0; n++; next }
    /fork:fiber/ { tagged = 1 }
    END { close_hunk(); if (!bad) print n " changes in upstream files, all tagged"; exit bad }'
