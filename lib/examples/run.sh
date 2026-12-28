#!/bin/sh
# Builds and runs the example programs and compares what they print, and checks that an example that is
# also shown in a doc comment is the same code there. The examples' tests run with `blood test`.
#
# BLOOD is the compiler to use (default: the one on PATH). RUN is put in front of it and of the programs,
# for a resource limit for example.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$root" <<'END'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
example = (root / "examples/send_unless/send_unless.blood").read_text()
for path, name in ("myaku/queue.blood", "fn send_unless"), ("myaku/body.blood", "fn write_unless"):
    text = (root / path).read_text()
    code = ["".join(line[4:] or "\n" for line in block.splitlines(True)) for block in re.findall(r"^/// ```blood\n(.*?)^/// ```$", text, re.S | re.M)]
    shown = [c for c in code if name in c]
    if len(shown) != 1 or shown[0].replace("\nfn ", "\npub fn ") not in example:
        sys.exit(f"{path}: the example with `{name}` is not the code in examples/send_unless")
END
cd "$root"
mkdir -p target/examples
# shellcheck disable=SC2086
${RUN:-} "${BLOOD:-blood}" build send_unless.main -o target/examples/send_unless
# shellcheck disable=SC2086
${RUN:-} target/examples/send_unless > target/examples/printed.txt
printf 'sent: 200\narms left behind: 0\n' | diff - target/examples/printed.txt
echo "examples: ok"
