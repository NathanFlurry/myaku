#!/bin/sh
# Compiles every example in Myaku's doc comments. BLOOD and RUN work as in test.sh.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
python3 "$root/tests/scripts/audit.py" --examples "$root/target/doc_examples"
cd "$root/target/doc_examples"
# shellcheck disable=SC2086
exec ${RUN:-} "${BLOOD:-blood}" check
