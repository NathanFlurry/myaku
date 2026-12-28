#!/bin/sh
# Turn the offsets (+0x1a2b3) that a list of tasks, a stall line or the backtrace of a trap gives into names.
#
# A program without a symbol table prints offsets from the start of its code. Build the same source once more, with the
# same compiler and flags and BLOOD_KEEP_SYMS=1 set: only the last step of the link differs, so the code is the same, and
# that build has the names. After any change to the source or the flags the code is another, and the names would be wrong
# without a sign of it. `--symbols` is such a flag: it compiles the program in another way. A program built with it names
# its frames itself and is refused here.
#
# Usage: symbolize.sh <program built with BLOOD_KEEP_SYMS=1> [file]     reads standard input without a file
set -eu
prog=${1:?usage: symbolize.sh <program built with BLOOD_KEEP_SYMS=1> [file]}
[ -r "$prog" ] || { echo "symbolize.sh: cannot read $prog" >&2; exit 2; }
exec python3 -I - "$prog" "${2:-/dev/stdin}" 3<&0 <<'PY'
import bisect, re, struct, subprocess, sys

prog, path = sys.argv[1:]
data = open(prog, 'rb').read()
if data[:6] != b'\x7fELF\x02\x01':
    sys.exit(f'symbolize.sh: {prog} is no 64-bit program')
info = subprocess.run(['readelf', '--debug-dump=info', '--dwarf-depth=1', prog], capture_output=True, text=True, errors='replace')
if re.search(r'DW_AT_producer.*: blood\s*$', info.stdout, re.M):
    sys.exit(f'symbolize.sh: {prog} was built with --symbols, so its code is not that of the program that printed the offsets: '
             'build it with BLOOD_KEEP_SYMS=1 in the environment and without --symbols')
phoff, = struct.unpack_from('<Q', data, 32)
size, count = struct.unpack_from('<HH', data, 54)
# The code: the first PT_LOAD that may run.
segments = (struct.unpack_from('<IIQQ', data, phoff + i * size) for i in range(count))
code = next(vaddr for kind, flags, _, vaddr in segments if kind == 1 and flags & 1)
starts, names, digests = [], [], {}
out = subprocess.run(['nm', '--defined-only', '-n', prog], capture_output=True, text=True)
for line in out.stdout.splitlines():
    addr, kind, name = line.split(' ', 2)
    if kind not in 'tT':
        continue
    starts.append(int(addr, 16))
    names.append(name)
    # A closure is called through a thunk: the two share the digest their names end in.
    if '$' in name and not name.startswith('qfnthunk_'):
        digests[name.rsplit('$', 1)[1]] = name
if not starts:
    sys.exit(f'symbolize.sh: {prog} has no symbols: build it with BLOOD_KEEP_SYMS=1 in the environment')

def plain(name):
    if name.startswith('qfnthunk_'):
        name = digests.get(name[len('qfnthunk_'):], name)
    if not name.startswith('blood$'):
        return name
    name = name[len('blood$'):].rsplit('$', 1)[0]
    return re.sub(r'_[0-9a-f]{16,}$', '', name)

def named(m):
    at = bisect.bisect_right(starts, code + int(m[1], 16)) - 1
    return plain(names[at]) if at >= 0 else m[0]

for line in open(3 if path == '/dev/stdin' else path, errors='replace'):
    sys.stdout.write(re.sub(r'\+0x([0-9a-f]+)', named, line))
PY
