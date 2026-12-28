#!/bin/sh
# Check emitted LLVM text for a thread-local's address that is used after a call. A task may go on running on
# another OS thread after a call that waits, so such an address is the old thread's.
#
#   tls-reload-check.sh [--allow <file>] [--no-intrinsic] <.ll file or folder>...
#   tls-reload-check.sh --self-test
#
# The text comes from `blood build <entry> --emit ir -o <folder>`, which holds the entry and all of std it reaches.
# Prints one line per finding and exits 1 if there is one:
#   kept    the address, or a number or pointer made from it, is used after a call in its function. Followed
#           through pointer arithmetic, selects, phis, stack cells, copies from one stack cell to another, and
#           functions that return such an address.
#   merged  the function takes such an address and claims memory(none), so LLVM may make two calls of it one.
#   intrinsic (with --no-intrinsic) the address is read with @llvm.threadlocal.address, whose reads LLVM merges
#           across calls (compiler/llvm/runtime/tls_addr.blood). Without the option they are only counted.
# Not seen:
#   - an address passed to a function as an argument, or written into a stack cell by a function;
#   - an address stored in memory that is not a stack cell, or copied by way of such memory;
#   - a stack cell reached through a phi, a select or a number made from its address;
#   - assembly that waits or switches stacks itself: assembly does not count as a call.
#   - memory(none) that a function claims through an attribute group (`#7`) instead of on its own line.
# Reported too often: a phi reads its values on every way into its block, so an address that crossed a call on a
# way from which the phi takes another value is a finding.
# --allow: lines of `function<TAB>thread-local<TAB>reason`; a line without a reason is refused.
set -eu
exec python3 -I - "$@" <<'PY'
import os, re, sys

# C functions that cannot give way to another task.
LEAF = {'malloc', 'calloc', 'realloc', 'free', 'posix_memalign', 'memcpy', 'memmove', 'memset', 'memcmp', 'memchr', 'strlen', 'strcmp'}
NAME = r'%(?:"[^"]*"|[-\w.$]+)'
SYM = r'@(?:"[^"]*"|[-\w.$]+)'
names = re.compile(NAME)
define = re.compile(r'^define\b.*?(' + SYM + r')\(')
label = re.compile(r'^("[^"]*"|[-\w.$]+):')
assign = re.compile(r'^\s*(' + NAME + r')\s*=\s*(.*)$')
intrinsic = re.compile(r'call ptr @llvm\.threadlocal\.address\.p0\(ptr (?:nonnull )?(' + SYM + r')\)')
fresh = re.compile(r'call ptr asm "[^"]*%fs:0[^"]*", "[^"]*"\(ptr (' + SYM + r')\)')
called = re.compile(r'\b(?:call|invoke)\b.*?(?:(' + SYM + r')|(' + NAME + r'))\(')
DERIVE = ('getelementptr', 'ptrtoint', 'inttoptr', 'bitcast', 'add', 'sub', 'or', 'and', 'select', 'phi', 'freeze', 'insertvalue', 'extractvalue')


def functions(lines):
    head, body = None, []
    for no, line in enumerate(lines, 1):
        if head is None:
            m = define.match(line)
            if m:
                head, body = (m.group(1), line, no), []
        elif line.startswith('}'):
            yield head, body
            head = None
        else:
            body.append((no, line.split(' ;')[0].rstrip()))


def blocks_of(body):
    """[(name, instructions, successors)], a switch that spans lines joined into one instruction."""
    out, name, ins, held = [], '', [], None
    def close():
        last = ins[-1][1] if ins else ''
        out.append((name, ins, re.findall(r'label (' + NAME + ')', last)))
    for no, line in body:
        if held:
            held = (held[0], held[1] + ' ' + line.strip())
            if ']' in line:
                ins.append(held); held = None
            continue
        m = label.match(line)
        if m:
            if ins or out or name:
                close()
            name, ins = '%' + m.group(1), []
        elif ins and ins[-1][1] == 'unreachable':
            continue    # what the emitter writes behind it starts a block that nothing reaches
        elif line.strip():
            if line.strip().startswith('switch ') and ']' not in line:
                held = (no, line.strip())
            elif line.strip().startswith(('to label', 'catch', 'cleanup', 'filter')) and ins:
                ins[-1] = (ins[-1][0], ins[-1][1] + ' ' + line.strip())
            else:
                ins.append((no, line.strip()))
    close()
    return out


def join(into, other):
    grew = False
    for var, sites in other.items():
        mine = into.setdefault(var, {})
        for site, crossed in sites.items():
            if site not in mine or (mine[site] is None and crossed is not None):
                mine[site] = crossed; grew = True
    return grew


def worst(sites, other):
    """Adds `other` to `sites`. An address that crossed a call on one way stays crossed when it meets a fresh one
    from the same line, as in a loop that chooses between this round's address and the last round's."""
    join({0: sites}, {0: other})


def copied(op):
    """(to, from) of a memcpy or memmove between two named pointers"""
    m = re.search(r'@(?:llvm\.)?mem(?:cpy|move)[.\w]*\(ptr [^%@,]*(' + NAME + r'), ptr [^%@,]*(' + NAME + r')', op)
    return m.groups() if m else (None, None)


def check(head, body, returning):
    """(findings, returns an address, intrinsic reads)"""
    sym, line, _ = head
    text = '\n'.join(l for _, l in body)
    reads = len(intrinsic.findall(text))
    if not reads and not fresh.search(text) and not any(r + '(' in text for r in returning):
        return [], False, 0
    found, returns = {}, False
    blocks = blocks_of(body)
    at = {b[0]: i for i, b in enumerate(blocks)}
    # A stack cell, and every pointer into it.
    cell = {}
    for _, ins, _ in blocks:
        for _, l in ins:
            m = assign.match(l)
            if m and m.group(2).startswith('alloca'):
                cell[m.group(1)] = m.group(1)
    for _, ins, _ in blocks:
        for _, l in ins:
            m = assign.match(l)
            if m and m.group(2).startswith('getelementptr'):
                base = names.search(m.group(2))
                if base and base.group(0) in cell:
                    cell[m.group(1)] = cell[base.group(0)]
    state = [None] * len(blocks)
    state[0] = {}
    work = [0]
    while work:
        i = work.pop()
        here = {v: dict(s) for v, s in state[i].items()}
        for no, l in blocks[i][1]:
            m = assign.match(l)
            dst, op = (m.group(1), m.group(2)) if m else (None, l)
            head_op = op.split(' ', 1)[0]
            used = [n for n in names.findall(op) if n in here and n not in cell]
            got = {}
            src = intrinsic.search(op) or fresh.search(op)
            is_call = bool(re.search(r'\b(?:call|invoke)\b', op)) and not re.search(r'\basm\b', op)
            if src:
                got = {(no, src.group(1)): None}
            elif head_op == 'store':
                m2 = re.match(r'store (?:atomic )?(?:volatile )?\S+ (.*?), ptr (' + NAME + r')', op)
                value = names.findall(m2.group(1)) if m2 else []
                target = m2.group(2) if m2 else None
                if target in cell:
                    put = {}
                    for v in value:
                        worst(put, here.get(v, {}))
                    key = cell[target]
                    if target == key:
                        here.pop(key, None)
                    if put:
                        join(here, {key: put})
                    used = []
            elif head_op == 'load':
                m2 = re.search(r', ptr (' + NAME + r')', op)
                if m2 and m2.group(1) in cell:
                    got = dict(here.get(cell[m2.group(1)], {}))
            elif head_op in DERIVE:
                for v in used:
                    worst(got, here[v])
                used = []
            to, source = copied(op)
            if to in cell and source in cell:
                # The copy may be of a part, so what the cell held before stays.
                join(here, {cell[to]: dict(here.get(cell[source], {}))})
            for v in used:
                for site, crossed in here[v].items():
                    if crossed is not None:
                        found.setdefault(site, (no, crossed))
            if head_op == 'ret' and used:
                returns = True
            if is_call:
                m2 = called.search(op)
                who = (m2.group(1) or m2.group(2)) if m2 else '?'
                bare = who.lstrip('@')
                if not bare.startswith('llvm.') and bare not in LEAF:
                    for v in here:
                        here[v] = {s: (c if c is not None else (no, who)) for s, c in here[v].items()}
                if who in returning:
                    got = {(no, returning[who]): None}
            if dst:
                if got:
                    here[dst] = got
                else:
                    here.pop(dst, None)
        for name in blocks[i][2]:
            j = at.get(name)
            if j is None:
                continue
            if state[j] is None:
                state[j] = {}
                grew = join(state[j], here) or True
            else:
                grew = join(state[j], here)
            if grew:
                work.append(j)
    out = [('kept', sym, site[1], f'taken in line {site[0]}, used in line {no} after the call of {crossed[1]} in line {crossed[0]}') for site, (no, crossed) in sorted(found.items())]
    if re.search(r'\bmemory\(none\)|\breadnone\b', line.split(sym, 1)[1]):
        out.append(('merged', sym, '-', 'takes a thread address and claims memory(none)'))
    return out, returns, reads


def allow_lines(lines):
    """{(function, thread-local): reason}"""
    allowed = {}
    for line in lines:
        if line.strip() and not line.startswith('#'):
            row = line.rstrip('\n').split('\t')
            if len(row) != 3 or not row[2].strip():
                raise ValueError('allow line needs function, thread-local and reason: ' + line.strip())
            allowed[(row[0], row[1])] = row[2]
    return allowed


def run(texts, allowed, strict):
    all_fns, returning, bad, reads, readers = [], {}, [], 0, 0
    for path, text in texts:
        all_fns += [(path, h, b) for h, b in functions(text.split('\n'))]
    # Functions that hand an address to their caller, until no more are found.
    while True:
        new = {}
        for _, h, b in all_fns:
            if h[0] not in returning and check(h, b, returning)[1]:
                new[h[0]] = '(from ' + h[0] + ')'
        if not new:
            break
        returning.update(new)
    unused, seen = dict(allowed), set()
    for path, h, b in all_fns:
        found, _, n = check(h, b, returning)
        reads += n
        readers += n > 0
        if strict and n:
            found.append(('intrinsic', h[0], '-', f'{n} reads'))
        for kind, fn, var, why in found:
            if (fn, var) in allowed:
                unused.pop((fn, var), None)
            elif (kind, fn, var, why) not in seen:
                seen.add((kind, fn, var, why))
                bad.append(f'{kind}\t{fn}\t{var}\t{path}:{h[2]}: {why}')
    return bad, len(all_fns), reads, readers, unused


HEAD = 'declare void @wait()\ndeclare i64 @work(i64)\n@w = external thread_local global i64\n'
ADDR = 'call ptr asm "movq ${1:c}@GOTTPOFF(%rip), $0\\0Aaddq %fs:0, $0", "=r,s"(ptr @w) nounwind memory(read)'
OLD = 'call ptr @llvm.threadlocal.address.p0(ptr @w)'
SEEDS = [  # (name, what must be found, body)
    ('kept across a call', ['kept'], f'define i64 @a() {{\nentry:\n  %p = {ADDR}\n  call void @wait()\n  %v = load i64, ptr %p\n  ret i64 %v\n}}\n'),
    ('kept with the intrinsic', ['kept'], f'define i64 @a() {{\nentry:\n  %p = {OLD}\n  call void @wait()\n  %v = load i64, ptr %p\n  ret i64 %v\n}}\n'),
    ('kept as a number in a stack cell', ['kept'], f'define i64 @a() {{\nentry:\n  %s = alloca i64\n  %p = {ADDR}\n  %n = ptrtoint ptr %p to i64\n  store i64 %n, ptr %s\n  call void @wait()\n  %m = load i64, ptr %s\n  %q = inttoptr i64 %m to ptr\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
    ('kept around a loop', ['kept'], f'define void @a(i1 %c) {{\nentry:\n  %p = {ADDR}\n  br label %top\ntop:\n  store i64 1, ptr %p\n  call void @wait()\n  br i1 %c, label %top, label %out\nout:\n  ret void\n}}\n'),
    ('crossed on one path and read by a phi', ['kept'], f'define i64 @a(i1 %c) {{\nentry:\n  %p = {ADDR}\n  br i1 %c, label %l, label %r\nl:\n  call void @wait()\n  br label %j\nr:\n  br label %j\nj:\n  %q = phi ptr [ %p, %l ], [ %p, %r ]\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
    ('kept through a phi before the call', ['kept'], f'define i64 @a(i1 %c, ptr %x) {{\nentry:\n  br i1 %c, label %l, label %j\nl:\n  %p = {ADDR}\n  br label %j\nj:\n  %q = phi ptr [ %p, %l ], [ %x, %entry ]\n  call void @wait()\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
    ('the address of the last round or a fresh one', ['kept'], f'define void @a(i1 %c, i1 %d) {{\nentry:\n  br label %top\ntop:\n  %q = phi ptr [ null, %entry ], [ %p, %top ]\n  %p = {ADDR}\n  %r = select i1 %d, ptr %q, ptr %p\n  store i64 1, ptr %r\n  call void @wait()\n  br i1 %c, label %top, label %out\nout:\n  ret void\n}}\n'),
    ('kept in a field of a stack record', ['kept'], f'define i64 @a() {{\nentry:\n  %s = alloca {{ i64, ptr }}\n  %f = getelementptr inbounds {{ i64, ptr }}, ptr %s, i64 0, i32 1\n  %p = {ADDR}\n  store ptr %p, ptr %f, align 8\n  call void @wait()\n  %q = load ptr, ptr %f, align 8\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
    ('kept in a copy of a stack cell', ['kept'], f'define i64 @a() {{\nentry:\n  %s = alloca ptr\n  %t = alloca ptr\n  %p = {ADDR}\n  store ptr %p, ptr %s, align 8\n  call void @llvm.memcpy.p0.p0.i64(ptr align 8 %t, ptr align 8 %s, i64 8, i1 false)\n  call void @wait()\n  %q = load ptr, ptr %t, align 8\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
    ('kept in a moved copy, taken after the call', ['kept'], f'define i64 @a() {{\nentry:\n  %s = alloca ptr\n  %t = alloca ptr\n  %p = {ADDR}\n  store ptr %p, ptr %s, align 8\n  call void @wait()\n  call void @llvm.memmove.p0.p0.i64(ptr %t, ptr %s, i64 8, i1 false)\n  %q = load ptr, ptr %t, align 8\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
    ('kept across a call in one case of a switch', ['kept'], f'define i64 @a(i32 %k) {{\nentry:\n  %p = {ADDR}\n  switch i32 %k, label %d [\n    i32 1, label %x\n    i32 2, label %y\n  ]\nx:\n  call void @wait()\n  br label %d\ny:\n  br label %d\nd:\n  %v = load i64, ptr %p\n  ret i64 %v\n}}\n'),
    ('kept across an invoke', ['kept'], f'define i64 @a() personality ptr null {{\nentry:\n  %p = {ADDR}\n  invoke void @wait()\n          to label %ok unwind label %bad\nok:\n  %v = load i64, ptr %p\n  ret i64 %v\nbad:\n  %l = landingpad {{ ptr, i32 }}\n          cleanup\n  resume {{ ptr, i32 }} %l\n}}\n'),
    ('kept from a function that returns it', ['kept'], f'define i64 @tls() {{\nentry:\n  %p = {ADDR}\n  %n = ptrtoint ptr %p to i64\n  ret i64 %n\n}}\ndefine i64 @a() {{\nentry:\n  %n = call i64 @tls()\n  call void @wait()\n  %v = call i64 @work(i64 %n)\n  ret i64 %v\n}}\n'),
    ('claims memory(none)', ['merged'], f'define i64 @a() memory(none) {{\nentry:\n  %p = {ADDR}\n  %n = ptrtoint ptr %p to i64\n  ret i64 %n\n}}\n'),
    ('taken again after the call', [], f'define i64 @a() {{\nentry:\n  %p = {ADDR}\n  %u = load i64, ptr %p\n  call void @wait()\n  %q = {ADDR}\n  %v = load i64, ptr %q\n  %s = add i64 %u, %v\n  ret i64 %s\n}}\n'),
    ('taken again in every round of a loop', [], f'define void @a(i1 %c) {{\nentry:\n  br label %top\ntop:\n  %p = {ADDR}\n  store i64 1, ptr %p\n  call void @wait()\n  br i1 %c, label %top, label %out\nout:\n  ret void\n}}\n'),
    ('a call that cannot wait', [], f'declare void @free(ptr)\ndefine void @a(ptr %x) {{\nentry:\n  %p = {ADDR}\n  call void @free(ptr %x)\n  store i64 1, ptr %p\n  ret void\n}}\n'),
    ('the cell is written again', [], f'define i64 @a() {{\nentry:\n  %s = alloca ptr\n  %p = {ADDR}\n  store ptr %p, ptr %s\n  call void @wait()\n  %q = {ADDR}\n  store ptr %q, ptr %s\n  %r = load ptr, ptr %s\n  %v = load i64, ptr %r\n  ret i64 %v\n}}\n'),
    ('used behind a call that does not return', [], f'define i64 @a(i1 %c) {{\nentry:\n  %p = {ADDR}\n  br i1 %c, label %bad, label %ok\nbad:\n  call void @wait()\n  unreachable\n  br label %ok\nok:\n  %v = load i64, ptr %p\n  ret i64 %v\n}}\n'),
    ('a fresh address copied from cell to cell', [], f'define i64 @a() {{\nentry:\n  %s = alloca ptr\n  %t = alloca ptr\n  call void @wait()\n  %p = {ADDR}\n  store ptr %p, ptr %s\n  call void @llvm.memcpy.p0.p0.i64(ptr %t, ptr %s, i64 8, i1 false)\n  %q = load ptr, ptr %t\n  %v = load i64, ptr %q\n  ret i64 %v\n}}\n'),
]


def self_test():
    wrong = 0
    for name, want, text in SEEDS:
        got = [f.split('\t')[0] for f in run([('seed', HEAD + text)], {}, False)[0]]
        if got != want:
            wrong += 1
            print(f'seed "{name}": wanted {want}, got {got}')
    if run([('seed', HEAD + SEEDS[0][2])], {('@a', '@w'): 'x'}, False)[0]:
        wrong += 1
        print('the allow list does not hold')
    if len(run([('seed', HEAD + SEEDS[1][2])], {}, True)[0]) != 2:
        wrong += 1
        print('--no-intrinsic does not report the intrinsic')
    if allow_lines(['# a comment\n', '\n', '@a\t@w\tits reason\n']) != {('@a', '@w'): 'its reason'}:
        wrong += 1
        print('an allow line with a reason is not read')
    for line in ('@a\t@w\n', '@a\t@w\t\n', '@a\t@w\t  \n'):
        try:
            allow_lines([line])
            wrong += 1
            print(f'the allow line {line!r} has no reason and is taken')
        except ValueError:
            pass
    print(f'self-test: {len(SEEDS) + 6} seeds, {wrong} wrong')
    return 1 if wrong else 0


def main(args):
    allowed, strict, paths = {}, False, []
    if args == ['--self-test']:
        return self_test()
    while args:
        a = args.pop(0)
        if a == '--allow' and args:
            try:
                allowed.update(allow_lines(open(args.pop(0))))
            except ValueError as e:
                print(f'tls-reload-check: {e}', file=sys.stderr)
                return 2
        elif a == '--no-intrinsic':
            strict = True
        elif a.startswith('-'):
            print(f'tls-reload-check: no option {a}', file=sys.stderr)
            return 2
        else:
            paths.append(a)
    files = []
    for p in paths:
        if os.path.isdir(p):
            files += sorted(os.path.join(d, f) for d, _, fs in os.walk(p) for f in fs if f.endswith('.ll'))
        else:
            files.append(p)
    if not files:
        print('tls-reload-check: no .ll file named', file=sys.stderr)
        return 2
    bad, fns, reads, readers, unused = run([(f, open(f, errors='replace').read()) for f in files], allowed, strict)
    for line in bad:
        print(line)
    for fn, var in unused:
        print(f'note: the allow line of {fn} {var} matches nothing')
    if not fns:
        print('tls-reload-check: no function in these files', file=sys.stderr)
        return 2
    print(f'{len(files)} files, {fns} functions, {len(bad)} findings; {reads} reads in {readers} functions use the intrinsic')
    return 1 if bad else 0


sys.exit(main(sys.argv[1:]))
PY
