#!/bin/sh
# Does what the README's example tells a reader to do, and compares the output.
#
# BLOOD is the compiler to use (default: the one on PATH). RUN is put in front of it, for a resource
# limit for example.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
ws="$root/target/readme"
rm -rf "$ws"
mkdir -p "$ws"
# Each file is the first code block after a line that holds only its name in backticks.
python3 - "$root/README.md" "$ws" <<'END'
import pathlib, re, sys
text, out = pathlib.Path(sys.argv[1]).read_text(), pathlib.Path(sys.argv[2])
files = re.findall(r"^`([\w./-]+)`\n\n```blood\n(.*?)^```$", text, re.S | re.M)
assert len(files) == 3, f"the README should have three files, found {[name for name, _ in files]}"
for name, body in files:
    (out / name).parent.mkdir(parents=True, exist_ok=True)
    (out / name).write_text(body)
example = text[text.index("## Example"):text.index("## Three rules")]
(out / "commands.sh").write_text(re.search(r"^```sh\n(.*?)^```$", example, re.S | re.M)[1])
(out / "expected.txt").write_text(re.search(r"^```text\n(.*?)^```$", example, re.S | re.M)[1])
END
cp -R "$root/myaku" "$ws/myaku"
cd "$ws"
# The commands say `blood`; this puts the chosen one there.
mkdir bin
printf '#!/bin/sh\nexec %s "%s" "$@"\n' "${RUN:-}" "$(command -v "${BLOOD:-blood}")" > bin/blood
chmod +x bin/blood
PATH="$ws/bin:$PATH" sh -eu commands.sh > printed.txt
# The build prints a line of its own first.
tail -n "$(wc -l < expected.txt)" printed.txt | diff expected.txt -
echo "readme: ok"
