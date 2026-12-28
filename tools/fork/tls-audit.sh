#!/bin/sh
# Hold tls-audit.txt against the source: every template and every std function that reads a thread-local's address
# or makes a thread id from one has a line there, and no line is left over.
#
#   tls-audit.sh                              source against the list
#   tls-audit.sh --text <.ll file or folder>...   also runs tls-reload-check.sh over emitted text, with the lines that
#                                             name an emitted function as its allow list
#   tls-audit.sh --self-test
#
# Exit 0: the list is whole, nothing in it is open (and the text is clean). 1: findings. 2: the input or the list is no good.
#
# tls-reload-check.sh wants the exact name of an emitted function, which ends in a hash that changes with its source.
# The list has the name without the hash, and this script looks the hash up in the text.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
exec python3 -I - "$here" "$@" <<'PY'
import os, re, subprocess, sys, tempfile

here, args = sys.argv[1], sys.argv[2:]
root = os.path.join(here, '..', '..')
VERDICTS = {
    'fresh': 'every use comes before the next call that can wait, or after another read',
    'held': 'kept across a call that can wait, by a task that stays on its thread there',
    'leaf': 'kept across calls that cannot wait',
    'never': 'not on x86-64 Linux, or not in a program: tasks do not change threads there',
    'open': 'kept across a call that can wait, not settled',
    'text': 'no code: a declaration, a pattern, or the form itself',
}
# What reads an address, per folder.
READS = [
    ('compiler/llvm', re.compile(r'@llvm\.threadlocal\.address|\btls_addr_call\(|\btls_local\(|%fs:0')),
    ('compiler/check', re.compile(r'"rt_tls_addr"')),
    ('std', re.compile(r'\brt_tls_addr[<(]|@intrinsic\("current_tid"\)')),
]
HEAD = re.compile(r'^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:pub(?:\([^)]*\))?\s+|priv\s+)?(?:fn|const)\s+([\w.]+)')


def readers(text, rx):
    """The functions and constants of one source file that read an address, in order."""
    out, name = [], '(top)'
    for line in text.split('\n'):
        m = HEAD.match(line)
        if m:
            name = m.group(1)
        if not line.lstrip().startswith('//') and rx.search(line) and name not in out:
            out.append(name)
    return out


def source():
    found = set()
    for folder, rx in READS:
        for at, _, files in os.walk(os.path.join(root, folder)):
            for f in files:
                if f.endswith('.blood') and not f.endswith('_tests.blood'):
                    path = os.path.join(at, f)
                    with open(path) as h:
                        found |= {(os.path.relpath(path, root), n) for n in readers(h.read(), rx)}
    if not found:
        raise ValueError('no source found')
    return found


def rows(text):
    """({(file, function)}, [(emitted function, thread-local, reason)], [what is open])"""
    have, kept, still = set(), [], []
    for no, line in enumerate(text.split('\n'), 1):
        if not line.strip() or line.startswith('#'):
            continue
        cols = line.split('\t')
        if len(cols) != 5 or not all(c.strip() for c in cols):
            raise ValueError(f'line {no}: needs file, function, verdict, emitted, reason')
        file, name, verdict, emitted, reason = cols
        if verdict not in VERDICTS:
            raise ValueError(f'line {no}: no verdict {verdict}')
        if emitted != '-' and verdict not in ('held', 'leaf', 'open'):
            raise ValueError(f'line {no}: only held, leaf and open name an emitted function')
        have.add((file, name))
        if verdict == 'open':
            still.append(f'{file}: {name} is not settled: {emitted}')
            continue
        for one in emitted.split() if emitted != '-' else []:
            fn, _, local = one.partition(':')
            if not fn or not local:
                raise ValueError(f'line {no}: {one} is not function:thread-local')
            kept.append((fn, '@' + local, reason))
    return have, kept, still


def compare(have, want):
    return [f'{f}: {n} reads a thread address and has no line' for f, n in sorted(want - have)] + \
        [f'{f}: {n} has a line and reads no thread address' for f, n in sorted(have - want)]


def bare(sym):
    """`@blood$std.rt.tls_set$<hash>` as `std.rt.tls_set`, `@__blood_dead_drain` as `__blood_dead_drain`"""
    sym = sym.strip('@').strip('"')
    m = re.match(r'(?:blood\$)?(.*?)(?:\$[0-9a-f]{32})?$', sym)
    return m.group(1)


def allow_list(names, kept):
    by = {}
    for sym in names:
        by.setdefault(bare(sym), []).append(sym)
    return [f'{sym}\t{local}\t{reason}' for fn, local, reason in kept for sym in by.get(fn, [])]


def defined(paths):
    names, files = set(), []
    for p in paths:
        files += [os.path.join(d, f) for d, _, fs in os.walk(p) for f in fs if f.endswith('.ll')] if os.path.isdir(p) else [p]
    for f in files:
        with open(f, errors='replace') as h:
            for line in h:
                if line.startswith('define'):
                    m = re.search(r'(@(?:"[^"]*"|[-\w.$]+))\(', line)
                    if m:
                        names.add(m.group(1))
    return names


def self_test():
    wrong = 0

    def want(name, got, right):
        nonlocal wrong
        if got != right:
            wrong += 1
            print(f'seed "{name}": wanted {right}, got {got}')

    rx = READS[2][1]
    text = 'pub fn a() {\n    let t = rt_tls_addr<RtTls>()\n}\n// rt_tls_addr<T>()\n@cold\npriv fn b() { 1 }\n@inline pub fn c() { rt_tls_addr<T>() }\n'
    want('functions that read', readers(text, rx), ['a', 'c'])
    have, kept, still = rows('# x\nf\ta\theld\tn.a:w n.b:v\twhy\n')
    want('a row', (have, kept), ({('f', 'a')}, [('n.a', '@w', 'why'), ('n.b', '@v', 'why')]))
    want('no line', len(compare(have, {('f', 'a'), ('f', 'c')})), 1)
    want('a line left over', len(compare(have, set())), 1)
    want('a whole list', compare(have, {('f', 'a')}), [])
    h = '0123456789abcdef0123456789abcdef'
    want('the hash', allow_list({f'@blood$n.a${h}', '@other'}, kept), [f'@blood$n.a${h}\t@w\twhy'])
    want('an open row', rows('f\ta\topen\tn.a:w\twhy\n')[1:], ([], ['f: a is not settled: n.a:w']))
    for bad in ('f\ta\theld\t-\n', 'f\ta\tgood\t-\twhy\n', 'f\ta\tfresh\tn:w\twhy\n', 'f\ta\theld\tn\twhy\n', 'f\ta\theld\t-\t \n'):
        try:
            rows(bad)
            want(f'the bad row {bad!r}', 'taken', 'refused')
        except ValueError:
            pass
    print(f'self-test: 12 seeds, {wrong} wrong')
    return 1 if wrong else 0


def main():
    if args == ['--self-test']:
        return self_test()
    if args and (args[0] != '--text' or len(args) < 2):
        print('usage: tls-audit.sh [--text <.ll file or folder>... | --self-test]', file=sys.stderr)
        return 2
    try:
        with open(os.path.join(here, 'tls-audit.txt')) as h:
            have, kept, still = rows(h.read())
        want = source()
        bad = compare(have, want) + still
        for line in bad:
            print(line)
        print(f'tls-audit: {len(want)} readers of a thread address, {len(have)} lines, {len(bad)} findings')
        code = 1 if bad else 0
        if args:
            with tempfile.NamedTemporaryFile('w', suffix='.txt') as h:
                h.write('\n'.join(allow_list(defined(args[1:]), kept)) + '\n')
                h.flush()
                code = max(code, subprocess.run([os.path.join(here, 'tls-reload-check.sh'), '--allow', h.name, *args[1:]]).returncode)
        return code
    except (OSError, ValueError) as e:
        print(f'tls-audit: {e}', file=sys.stderr)
        return 2


sys.exit(main())
PY
