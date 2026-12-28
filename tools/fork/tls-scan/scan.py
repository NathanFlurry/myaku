"""Finds a thread's address that machine code uses after a call in which the task may have moved.

Reads `objdump -d -r` of x86-64 objects, archives and programs. run.sh says how to call it, README.md what it
sees and what it cannot.

For every function it follows, along all paths, which registers and stack slots hold an address made from the
thread pointer (`%fs:0`). A call to a function that may wait marks what is still held as kept. A kept address
that is then used is a finding. A kept address that is only overwritten is none.

A plain text search for a load of `%fs:0` near a call was the alternative. It cannot tell an address from an
offset (`mov x@gottpoff(%rip),%rbx` is the same on every thread), nor a kept value that is read again before use.
"""
import collections, re, subprocess, sys

PLAIN = ('F', 'O', 'S')
ARGS = ('rdi', 'rsi', 'rdx', 'rcx', 'r8', 'r9')
SAVED = ('rbx', 'rbp', 'r12', 'r13', 'r14', 'r15')
REG = {}
for full, names in {
    'rax': 'eax ax al ah', 'rbx': 'ebx bx bl bh', 'rcx': 'ecx cx cl ch', 'rdx': 'edx dx dl dh',
    'rsi': 'esi si sil', 'rdi': 'edi di dil', 'rbp': 'ebp bp bpl', 'rsp': 'esp sp spl'}.items():
    REG[full] = (full, 8)
    for n in names.split():
        REG[n] = (full, 4 if n[0] == 'e' else 1 if n[-1] in 'lh' else 2)
for i in range(8, 16):
    REG[f'r{i}'] = (f'r{i}', 8)
    for tail, size in (('d', 4), ('w', 2), ('b', 1)):
        REG[f'r{i}{tail}'] = (f'r{i}', size)
for i in range(32):
    for kind, size in (('x', 16), ('y', 32), ('z', 64)):
        REG[f'{kind}mm{i}'] = (f'v{i}', size)

PREFIX = {'lock', 'rep', 'repz', 'repnz', 'repe', 'repne', 'notrack', 'bnd', 'data16', 'cs', 'ds', 'es', 'ss', 'addr32', 'rex.W'}
STOP = {'ud2', 'hlt', 'int3', 'ud1'}
# Templates the compiler writes into the program, not into std's archive. A trap never comes back. The two state
# helpers are one load or store each.
NEVER_BACK = re.compile(r'^(__blood_trap_(?!guard_|code)\w+|__blood_rt_trap)$')
LEAVES = {'__blood_rt_state_get', '__blood_rt_state_set'}
C_ENDS = {'exit', '_exit', 'abort', 'longjmp', '_longjmp', 'siglongjmp', '__longjmp_chk', 'pthread_exit', '__stack_chk_fail'}
# Answers a task's own number, and a thread's address only where no task runs: the caller may keep it (std/rt/mem.blood).
STEADY = {'std.rt.lock_owner_id'}
# Its answer is 0 where no task runs, and the word at this offset of it is not 0 inside the scheduler itself (DET_TLS_TURN_ADDR
# in std/rt/fiber_det.blood). Both leave the thread as it is, so what is held there is no longer followed: std asks this before
# it takes the thread's id in place of a task's number (`fiber_self_id`), and the compiler copies that into its callers.
SLOT, TURN = 'std.rt.det_sched_slot', 0x20
UNNAMED = re.compile(r'^\.|[-+]0x[0-9a-f]+$')
# Results of these on an address are still the address, moved by an offset. Others (a shift, a product) are not.
KEEPS = {'add', 'sub', 'inc', 'dec', 'or', 'and', 'adc', 'sbb'}
NO_FLAGS = ('mov', 'lea', 'push', 'pop', 'nop', 'vmov', 'movabs', 'cmov', 'vzero')
ONLY_READS = {'cmp', 'test', 'bt', 'ucomisd', 'comisd', 'ptest', 'vptest'}
# Vector moves that store one lane: less than their register is wide. None of these writes the 16 bytes of an xmm.
LANE = re.compile(r'^v?mov(?:(q|sd|[lh]p[sd])|(ss|d))$')
MEM = re.compile(r'^(?:%(\w\w):)?(-?(?:0x)?[0-9a-f]+)?(?:\((?:%(\w+))?(?:,%(\w+)(?:,\d)?)?\))?$')
INSN = re.compile(r'^ *([0-9a-f]+):\t(.*?) *$')
RELOC = re.compile(r'^\t+ *([0-9a-f]+): (R_\S+)\t(\S+)')
HEAD = re.compile(r'^([0-9a-f]+) <(.*)>:$')
SYMBOL = re.compile(r'^([0-9a-f]+) .{7} (\S+)\t([0-9a-f]+) ')
BEFORE = 'code before '
HASH = re.compile(r'\$[0-9a-f]{20,}$')
INSTANCE = re.compile(r'_[0-9a-f]{16,}$')


def nice(sym):
    """`blood$std.rt.f_31c8...$19057f...` as `std.rt.f`: no hash, so that an allow list outlives a build."""
    s = HASH.sub('', sym)
    return INSTANCE.sub('', s[6:] if s.startswith('blood$') else s)


def fail(why):
    print(f'tls-scan: {why}', file=sys.stderr)
    sys.exit(2)


class Ins:
    __slots__ = ('at', 'op', 'args', 'text', 'kind', 'goto', 'sym', 'rel')


class Fn:
    def __init__(self, name, obj, sec, start):
        self.name, self.obj, self.sec, self.start = name, obj, sec, start
        self.code, self.calls, self.callers = [], [], {}     # callers in a fixed order, for a fixed output
        self.source = False      # reads the thread pointer itself
        self.waits = None        # why a call to it may move the task: a text, or the callee that does
        self.args, self.gives = set(), set()


def split_args(s):
    out, depth, cur = [], 0, ''
    for ch in s:
        if ch == ',' and depth == 0:
            out.append(cur); cur = ''
            continue
        depth += (ch == '(') - (ch == ')')
        cur += ch
    return out + [cur] if cur else out


def parse_arg(a):
    a = a.strip()
    if a.startswith('%') and ':' not in a:
        r = REG.get(a[1:].split('{')[0])
        return ('reg', *r) if r else ('other',)
    if a.startswith('$'):
        try:
            return ('imm', int(a[1:], 16))
        except ValueError:
            return ('imm', 0)
    m = MEM.match(a.split('{')[0].lstrip('*'))
    if m and a:
        seg, disp, base, index = m.groups()
        base = REG[base][0] if base in REG else base
        index = REG[index][0] if index in REG else index
        return ('mem', seg, int(disp, 16) if disp else 0, base, index)
    return ('other',)


def decode(at, text):
    i = Ins()
    i.at, i.text, i.rel, i.sym, i.goto = at, text, None, None, None
    body, _, note = text.partition('#')
    words = body.split(None, 1)
    while words and words[0] in PREFIX:
        words = words[1].split(None, 1) if len(words) > 1 else []
    i.op = words[0] if words else 'nop'
    rest = words[1].strip() if len(words) > 1 else ''
    i.kind = 'op'
    if i.op in STOP:
        i.kind = 'stop'
    elif i.op in ('ret', 'retq'):
        i.kind = 'ret'
    elif i.op in ('call', 'callq') or i.op[0] == 'j' or i.op in ('loop', 'xbegin'):
        i.kind = 'call' if i.op.startswith('call') else 'jmp' if i.op in ('jmp', 'jmpq') else 'jcc'
        i.args = ()
        if rest.startswith('*'):
            i.args = (parse_arg(rest[1:]),)
            m = re.search(r'<([^>]+)>', note)
            i.sym = m.group(1) if m and '(%rip)' in rest and re.search(r'@(GLIBC|plt|Base)', m.group(1)) else None
        else:
            m = re.match(r'([0-9a-f]+)(?: <(.*)>)?', rest)
            if m:
                i.goto, i.sym = int(m.group(1), 16), m.group(2)
        return i
    i.args = tuple(parse_arg(a) for a in split_args(rest)) if rest else ()
    return i


def nameless(f, sizes, fns):
    """A function of a program, and apart from it the code behind its end that has no symbol: objdump shows both under
    the one name. That code is called after the next symbol, the only name near it that outlives a build."""
    size = sizes.get((f.obj, f.sec, f.start))
    rest = [i for i in f.code if size and i.at >= f.start + size and not i.op.startswith('nop') and i.op not in STOP and i.text != 'xchg   %ax,%ax']
    if not rest:
        return [f]
    after = min((g for g in fns if g.obj == f.obj and g.sec == f.sec and g.start > f.start), key=lambda g: g.start, default=None)
    g = Fn(BEFORE + (nice(after.name) if after else 'the end'), f.obj, f.sec, rest[0].at)
    g.code = [i for i in f.code if i.at >= rest[0].at]
    f.code = [i for i in f.code if i.at < f.start + size]
    return [f, g]


def read(paths, objdump):
    """Every function of every input. A stripped program is cut at the targets of its calls."""
    fns = []
    for path in paths:
        p = subprocess.Popen([objdump, '-d', '-r', '--no-show-raw-insn', path], stdout=subprocess.PIPE, text=True, errors='replace')
        obj, sec, fn, parts = path, '', None, 0
        for line in p.stdout:
            m = INSN.match(line)
            if m and fn is not None:
                if m.group(2):
                    fn.code.append(decode(int(m.group(1), 16), m.group(2)))
                continue
            m = RELOC.match(line)
            if m:
                if fn is not None and fn.code:
                    fn.code[-1].rel = (m.group(2), m.group(3))
                    fn.code[-1].goto = None     # not linked yet: objdump shows the next instruction as the target
                continue
            m = HEAD.match(line)
            if m:
                fn = Fn(m.group(2), obj, sec, int(m.group(1), 16))
                fns.append(fn)
            elif line.startswith('Disassembly of section '):
                sec, fn = line[23:].rstrip(':\n'), None
            elif 'file format elf64-x86-64' in line:
                parts += 1
                obj, sec, fn = f'{path}({line.split(":")[0]})' if path.endswith('.a') else path, '', None
        if p.wait() != 0 or parts == 0:
            fail(f'{objdump} cannot read {path} as x86-64 ELF')
    sizes = {}
    for path in paths:
        if path.endswith('.a'):
            continue                            # there nothing is linked and each function has a section of its own
        for line in subprocess.run([objdump, '-t', path], stdout=subprocess.PIPE, text=True, errors='replace').stdout.splitlines():
            m = SYMBOL.match(line)
            if m and int(m.group(3), 16):
                sizes[(path, m.group(2), int(m.group(1), 16))] = int(m.group(3), 16)
    out = []
    targets = collections.defaultdict(set)
    for f in fns:
        for i in f.code:
            if i.kind == 'call' and i.goto is not None and i.rel is None:
                targets[f.obj].add(i.goto)
    fns = [g for f in fns for g in nameless(f, sizes, fns)]
    for f in fns:
        cur, inside = f, targets[f.obj]
        code, f.code = f.code, []
        out.append(f)
        for i in code:
            if (UNNAMED.search(f.name) or f.name.startswith(BEFORE)) and i.at in inside and i.at != cur.start:
                cur = Fn(f.name if f.name.startswith(BEFORE) else f'at 0x{i.at:x}', f.obj, f.sec, i.at)
                out.append(cur)
            cur.code.append(i)
    return [f for f in out if f.code]


class Scan:
    def __init__(self, fns, every):
        self.fns, self.every = fns, every
        self.by_name, self.local, self.by_at = {}, {}, {}
        for f in fns:
            self.by_name.setdefault(f.name, f)
            self.local[(f.obj, f.name)] = f
            self.by_at[(f.obj, f.sec, f.start)] = f
        self.linked = {(f.obj, f.start): f for f in fns if '(' not in f.obj and not any(i.rel for i in f.code)}
        for f in fns:
            for i in f.code:
                if i.kind == 'call' or i.kind in ('jmp', 'jcc') and self.leaves(f, i):
                    to = self.target(f, i)
                    f.calls.append(to)
                    if isinstance(to, Fn):
                        to.callers[f] = True
                    i.sym = to
                elif i.kind == 'op':
                    f.source |= any(a[0] == 'mem' and a[1] == 'fs' and a[2] == 0 and a[3] is None and a[4] is None for a in i.args) or i.op == 'rdfsbase'
        self.find_ends()
        self.find_waits()

    @staticmethod
    def leaves(f, i):
        if i.rel is not None:
            return True
        return i.goto is not None and not f.code[0].at <= i.goto <= f.code[-1].at

    def target(self, f, i):
        """The function a call goes to, `C name` for one outside the input, or None when nobody can say."""
        name = None
        if i.rel is not None:
            m = re.match(r'(.*?)([-+]0x[0-9a-f]+)?$', i.rel[1])
            name = m.group(1)
            if name.startswith('.text') or name.startswith('.ltext'):
                return self.by_at.get((f.obj, name, int(m.group(2) or '0', 16) + 4))
        elif i.goto is not None:
            hit = self.by_at.get((f.obj, f.sec, i.goto)) or self.linked.get((f.obj, i.goto))
            if hit is not None and '@plt' not in hit.name:
                return hit
            name = i.sym
        else:
            name = i.sym
        if not name:
            return None
        name = name.split('@')[0]
        if NEVER_BACK.match(name):
            return f'trap {name}'
        hit = self.local.get((f.obj, name)) or self.by_name.get(name)
        if hit is not None:
            return hit
        # A C function never switches tasks, and a task with a C frame below it is held on its thread. Of a
        # Blood function that is not in the input nobody knows.
        if name in LEAVES:
            return f'C {name}'
        if '$' in name or 'blood' in name or '+0x' in name or '-0x' in name:
            return f'unknown {name}'
        return f'C {name}'

    def comes_back(self, t):
        if isinstance(t, Fn):
            return t.back and not NEVER_BACK.match(t.name)
        return not (isinstance(t, str) and (t.startswith('trap ') or t[2:] in C_ENDS))

    def find_ends(self):
        """A function without a `ret` never comes back, unless it ends in a jump to one that does: a trap, also
        in a program without names. A call to it ends the path, and nothing is used after it."""
        todo = []
        for f in self.fns:
            f.back = any(i.kind == 'ret' or i.kind == 'jmp' and i.goto is None and i.rel is None for i in f.code)
            if f.back:
                todo.append(f)
            f.exits = [i.sym for i in f.code if i.kind in ('jmp', 'jcc') and self.leaves(f, i)]
            if not f.back and any(not isinstance(t, Fn) and self.comes_back(t) for t in f.exits):
                f.back = True
                todo.append(f)
        while todo:
            t = todo.pop()
            for f in t.callers:
                if not f.back and t in f.exits:
                    f.back = True
                    todo.append(f)
        for f in self.fns:
            for i in f.code:
                if i.kind == 'call' and not self.comes_back(i.sym):
                    i.kind = 'stop'
            f.calls = [t for t in f.calls if self.comes_back(t)]

    def find_waits(self):
        """A function may wait when it calls through a pointer (the switch itself is one, and so is every
        service of a test layer), calls a Blood function that is not in the input, or calls one that may."""
        todo = collections.deque()
        for f in self.fns:
            for t in f.calls:
                if t is None:
                    f.waits = 'a call through a pointer'
                elif isinstance(t, str) and t.startswith('unknown '):
                    f.waits = f'{nice(t[8:])}, which is not in the input'
            for i in f.code:
                if i.kind == 'jmp' and i.goto is None and i.rel is None and f.waits is None and not self.has_table(f):
                    f.waits = 'a jump through a pointer'
            if f.waits:
                todo.append(f)
        while todo:
            t = todo.popleft()
            for f in t.callers:
                if f.waits is None and t in f.calls:
                    f.waits = t
                    todo.append(f)

    def has_table(self, f):
        return bool(self.orphans(f))

    def orphans(self, f):
        """Code nobody in the function jumps to: the cases of a jump table, or a function without a name."""
        jumped = {i.goto for i in f.code if i.kind in ('jmp', 'jcc')}
        out, after = [], False
        for i in f.code:
            if after and i.at not in jumped and not i.op.startswith('nop') and i.op not in STOP and i.text != 'xchg   %ax,%ax':
                out.append(i.at)
                after = False
            elif after and i.at in jumped:
                after = False
            if i.kind in ('ret', 'jmp', 'stop'):
                after = True
        return out

    def may_wait(self, target):
        if target is None:
            return 'a call through a pointer'
        if isinstance(target, str):
            return None if target.startswith(('C ', 'trap ')) else f'{nice(target[8:])}, which is not in the input'
        return target.waits

    def returns_address(self, t):
        return isinstance(t, Fn) and 'fresh' in t.gives

    def run(self):
        todo = collections.deque(f for f in self.fns if f.source or any(isinstance(t, str) and '__tls_get_addr' in t for t in f.calls))
        queued, found = set(todo), {}
        self.queue = lambda f: (f not in queued) and (queued.add(f) or todo.append(f))
        self.done = 0
        while todo:
            f = todo.popleft()
            queued.discard(f)
            self.done += 1
            found[f] = Walk(self, f).run()
        self.reached = len(found)
        return [x for f in self.fns if f in found for x in found[f]]


Finding = collections.namedtuple('Finding', 'fn origin where call use how var')


class Walk:
    """One function: a held value is `(origin, crossed)`, the instruction that made it and the first call it
    was kept across, or None. Three more kinds are no thread address: `F` is an address in this function's own frame,
    for the stack slots, `O` the offset of a thread-local variable, which is the same on every thread, and `S` the answer of `SLOT`."""

    def __init__(self, scan, fn):
        self.scan, self.fn, self.found, self.names = scan, fn, {}, {}
        self.index = {i.at: n for n, i in enumerate(fn.code)}

    def run(self):
        code, fn = self.fn.code, self.fn
        orphans = self.scan.orphans(fn)
        self.jumped = sorted({self.index[i.goto] for i in code if i.goto in self.index})
        table = any(i.kind == 'jmp' and i.goto is None and i.rel is None for i in code)
        first = {'rsp': ('F', 'in', 0)}
        first.update({r: (r, None) for r in fn.args})
        states, todo = {0: first}, [0]
        for at in orphans:
            if not table:
                states[self.index[at]] = {'rsp': ('F', at, 0)}
                todo.append(self.index[at])
        heads = {0} | {self.index[i.goto] for i in code if i.goto in self.index} | {self.index[a] for a in orphans}
        self.report = False
        while todo:
            n = todo.pop()
            s = dict(states[n])
            while True:
                i = code[n]
                self.other = None
                for m in self.after(n, i, s, orphans if table else ()):
                    if self.join(states, m, s if self.other is None else self.other):
                        todo.append(m)
                if i.kind in ('jmp', 'ret', 'stop'):
                    break
                n += 1
                if n >= len(code):
                    break
                if n in heads:
                    if self.join(states, n, s):
                        todo.append(n)
                    break
        self.report = True
        for n in sorted(states):
            s = dict(states[n])
            while True:
                i = code[n]
                self.after(n, i, s, ())
                n += 1
                if i.kind in ('jmp', 'ret', 'stop') or n >= len(code) or n in heads:
                    break
        return [x._replace(var=self.names.get(x.origin)) for x in self.found.values()]

    @staticmethod
    def join(states, n, s):
        old = states.get(n)
        if old is None:
            states[n] = dict(s)
            return True
        changed = False
        for k in list(old):
            if old[k][0] in PLAIN and s.get(k) != old[k]:
                if k in s and s[k][0] not in PLAIN:
                    old[k] = s[k]
                else:
                    del old[k]
                changed = True
        for k, v in s.items():
            if v[0] in PLAIN:
                continue
            o = old.get(k)
            if o is None or Walk.rank(v) < Walk.rank(o):
                old[k] = v
                changed = True
        return changed

    @staticmethod
    def rank(v):
        # A kept value wins over a fresh one, a read here over an argument: that is the one to report.
        return (v[1] is None, isinstance(v[0], str), v[1] or 0, str(v[0]))

    def label(self, name, a, b):
        """Remembers which variable an address is of: thread pointer plus the offset of `name`."""
        for v, o in ((a, b), (b, a)):
            if self.addr(v):
                if o and o[0] == 'O':
                    name = o[1]
                if isinstance(name, str):
                    self.names[v[0]] = name

    def slot(self, a, s):
        """The key of a memory operand in this function's own frame, or None."""
        if a[0] != 'mem' or a[1] or a[4] or a[3] is None:
            return None
        b = s.get(a[3])
        return ('F', b[1], b[2] + a[2]) if b and b[0] == 'F' else None

    @staticmethod
    def addr(v):
        return v is not None and v[0] not in PLAIN

    def use(self, v, where, i, how):
        if self.report and v[1] is not None:
            key = (v[0], v[1])
            if key not in self.found:
                self.found[key] = Finding(self.fn, v[0], where, v[1], i.at, how, None)

    def value(self, a, s):
        """What an operand holds, when that is an address this scan follows."""
        if a[0] == 'reg':
            v = s.get(a[1])
            return v if v and (a[2] >= 8) else None
        if a[0] == 'mem':
            k = self.slot(a, s)
            return s.get(k) if k else None
        return None

    def name(self, a, s):
        if a[0] == 'reg':
            return f'%{a[1]}'
        k = self.slot(a, s)
        return f'{a[2]:#x}(%{a[3]})' if k else 'memory'

    def put(self, a, v, s, width):
        if a[0] == 'reg':
            if v:
                s[a[1]] = v
            else:
                s.pop(a[1], None)
            return
        k = self.slot(a, s)
        if k is None:
            return
        for old in [o for o in s if isinstance(o, tuple) and o[1] == k[1] and o[2] < k[2] + width and k[2] < o[2] + 8]:
            del s[old]
        if v and width >= 8:
            for at in range(0, width, 8):
                s[('F', k[1], k[2] + at)] = v

    def after(self, n, i, s, cases):
        """Carries `s` over instruction `i`, and answers where else it may go on."""
        if i.kind in ('call', 'jmp', 'jcc'):
            for a in i.args:
                self.deref(a, s, i)
            goes_out = i.kind == 'call' or i.goto not in self.index and not (i.kind == 'jmp' and i.goto is None and i.rel is None and cases)
            if i.rel is not None and i.kind != 'call':
                goes_out = True
            if not goes_out:
                # A jump table may also lead to a place that a plain jump names, so those count as cases too.
                if i.kind == 'jcc' and s.get('flags') and i.op in ('je', 'jne', 'jz', 'jnz'):
                    # A question to the task slot: on one of the two ways no task runs, so nothing held can go stale.
                    here = (i.op in ('je', 'jz')) == (s['flags'][1] == 'none')
                    there = {k: v for k, v in s.items() if not self.addr(v)}
                    if here and i.goto in self.index:
                        self.other = there
                    elif not here:
                        old = dict(s)
                        s.clear(); s.update(there)
                        self.other = old
                return [self.index[i.goto]] if i.goto is not None else [self.index[c] for c in cases] + self.jumped
            self.call(i, s)
            return []
        if i.kind == 'ret':
            v = s.get('rax')
            if self.addr(v):
                self.use(v, '%rax', i, 'returned')
                self.gives(v)
            return []
        if i.kind == 'op':
            self.op(i, s)
        return []

    def gives(self, v):
        if nice(self.fn.name) in STEADY:
            return
        what = v[0] if isinstance(v[0], str) else 'fresh'
        if what not in self.fn.gives:
            self.fn.gives.add(what)
            for c in self.fn.callers:
                self.scan.queue(c)

    def call(self, i, s):
        t = i.sym if isinstance(i.sym, Fn) or (isinstance(i.sym, str) and i.sym.startswith(('C ', 'unknown '))) else None
        held = {r: s[r] for r in ARGS if self.addr(s.get(r))}
        for r, v in held.items():
            self.use(v, f'%{r}', i, f'passed to {show(t)}')
            # A kept address is a finding here, once for all that is done with it. Followed into the callee it would show
            # up again in every function below, also where the reason in the allow list has settled it.
            if isinstance(t, Fn) and v[1] is None and r not in t.args:
                t.args.add(r)
                self.scan.queue(t)
        result = None
        if isinstance(t, str) and '__tls_get_addr' in t:
            result = (i.at, None)
        elif isinstance(t, Fn) and nice(t.name) == SLOT and i.kind == 'call':
            result = ('S', None)
        elif isinstance(t, Fn) and t.gives:
            from_arg = [held[r] for r in ARGS if r in t.gives and r in held]
            if from_arg:
                result = min(from_arg, key=self.rank)
            elif 'fresh' in t.gives:
                result = (i.at, None)
        if i.kind != 'call':
            if result:
                self.gives(result)
            if i.kind == 'jcc':
                return
        moves = self.scan.may_wait(t) is not None or self.scan.every and not self.scan.returns_address(t)
        for k in list(s):
            if isinstance(k, str) and k not in SAVED and k != 'rsp':
                del s[k]
            elif moves and self.addr(s[k]) and s[k][1] is None:
                s[k] = (s[k][0], i.at)
            elif moves and s[k][0] == 'S':
                del s[k]                          # the slot of the thread before
        if result:
            s['rax'] = result

    def deref(self, a, s, i):
        """An operand in memory whose address is made from a kept one."""
        if a[0] != 'mem' or a[1] == 'fs' and a[2] == 0 and a[3] is None:
            return
        for r in (a[3], a[4]):
            if r and self.addr(s.get(r)):
                self.use(s[r], f'%{r}', i, 'memory behind it')

    def store(self, v, to, s, i):
        """An address written to memory. In this function's own frame it is only put aside."""
        if self.addr(v) and to[0] == 'mem' and self.slot(to, s) is None:
            self.use(v, next((self.name(a, s) for a in i.args if a != to), 'memory'), i, 'stored')

    def compare_and_swap(self, i, s, width):
        """How a lock takes and gives back an owner word that holds a thread's address: %rax is compared with the
        memory, and the register goes there if they are the same. The 16 byte form has its values in four registers."""
        dst = i.args[-1]
        if len(i.args) == 2:
            new, wanted = [i.args[0]], ['rax']
        else:
            new, wanted = [('reg', 'rbx', 8), ('reg', 'rcx', 8)], ['rax', 'rdx']
            width = 8 if i.op.startswith('cmpxchg16b') else 4
        old = self.value(dst, s) if width >= 8 else None
        for r in wanted:
            for v, where in ((s.get(r), f'%{r}'), (old, self.name(dst, s))):
                if self.addr(v) and width >= 8:
                    self.use(v, where, i, 'compared')
            if self.addr(old):                    # what the memory held comes back in %rax
                s[r] = min(old, s[r], key=self.rank) if self.addr(s.get(r)) else old
            elif not self.addr(s.get(r)) or width < 8:
                s.pop(r, None)
        for a in new:
            v, k = self.value(a, s) if width >= 8 else None, self.slot(dst, s)
            if self.addr(v) and self.slot(dst, s) is None:
                self.use(v, self.name(a, s), i, 'stored')
            elif self.addr(v):                    # swapped or not: the slot may hold either
                s[k] = min(v, old, key=self.rank) if self.addr(old) else v

    def op(self, i, s):
        op, args = i.op, i.args
        if not op.startswith(NO_FLAGS):
            s.pop('flags', None)
            kind = None
            if op in ('test', 'testq') and args[0] == args[1] and args[0][0] == 'reg' and args[0][2] == 8 or op in ('cmp', 'cmpq') and args[0] == ('imm', 0) and args[1][0] == 'reg' and args[1][2] == 8:
                kind = (s.get(args[1][1]) or ' ')[0] == 'S' and 'none'
            elif op == 'cmpq' and args[0] == ('imm', 0) and args[1][0] == 'mem' and args[1][2] == TURN and args[1][3] and not args[1][1] and not args[1][4]:
                kind = (s.get(args[1][3]) or ' ')[0] == 'S' and 'turn'
            if kind:
                s['flags'] = ('S', kind)
        if op.startswith(('nop', 'endbr')) or op == 'xchg' and args[0] == args[1]:
            return
        if op == 'rdfsbase':
            s[args[0][1]] = (i.at, None)
            return
        if op.startswith('push'):
            v = self.value(args[0], s) if args else None
            sp = s.get('rsp')
            if sp:
                s['rsp'] = ('F', sp[1], sp[2] - 8)
                self.put(('mem', None, 0, 'rsp', None), v, s, 8)
            return
        if op.startswith('pop') and op != 'popcnt':
            sp, top = s.get('rsp'), ('mem', None, 0, 'rsp', None)
            v = self.value(top, s) if sp else None
            if sp:
                s.pop(self.slot(top, s), None)
                s['rsp'] = ('F', sp[1], sp[2] + 8)
            if args and args[0][0] == 'reg':
                self.put(args[0], v, s, 8)
            return
        if op == 'leave':
            bp = s.get('rbp')
            v = s.get(('F', bp[1], bp[2])) if bp and bp[0] == 'F' else None
            if bp and bp[0] == 'F':
                s['rsp'] = ('F', bp[1], bp[2] + 8)
            self.put(('reg', 'rbp', 8), v, s, 8)
            return
        if not args:
            return
        if op != 'lea':
            for a in args:
                self.deref(a, s, i)
        stem = op[:-1] if op[-1] in 'qlwb' and op[:-1] in KEEPS | ONLY_READS | {'mov', 'xchg'} else op
        dst = args[-1]
        if stem in ONLY_READS:
            # A test against zero asks nothing about the thread; a comparison with another address does.
            if len(args) == 2 and args[0] != args[1] and args[0][0] != 'imm':
                for a in args:
                    v = self.value(a, s)
                    if self.addr(v):
                        self.use(v, self.name(a, s), i, 'compared')
            return
        if op == 'lea':
            a, v = args[0], None
            if a[0] == 'mem' and dst[0] == 'reg' and dst[2] == 8:
                held = [s[r] for r in (a[3], a[4]) if r and r in s]
                if len(held) == 2:
                    self.label(None, *held)
                near = [h for h in held if self.addr(h)]
                if near:
                    v = min(near, key=self.rank)
                elif held and a[4] is None and held[0][0] == 'F':
                    v = ('F', held[0][1], held[0][2] + a[2])
            self.put(dst, v, s, 8)
            return
        fresh = any(a[0] == 'mem' and a[1] == 'fs' and a[2] == 0 and a[3] is None and a[4] is None for a in args[:-1])
        width = max([a[2] for a in args if a[0] == 'reg'] or [{'q': 8, 'l': 4, 'w': 2, 'b': 1}.get(op[-1], 8)])
        lane = LANE.match(op)
        if lane and dst[0] == 'mem' and args[0][0] == 'reg' and args[0][1][0] == 'v':
            width = 8 if lane.group(1) else 4
        offset = i.rel is not None and 'TPOFF' in i.rel[0] and i.rel[1].split('-')[0].split('+')[0]
        if stem in ('mov', 'movabs') or op.startswith(('vmov', 'mov')):
            if offset and dst[0] == 'reg':
                s[dst[1]] = ('O', offset)
                return
            v = (i.at, None) if fresh else self.value(args[0], s)
            if width < 8:
                v = None
            self.store(v, dst, s, i)
            self.put(dst, v, s, width)
            return
        if stem == 'xchg' and len(args) == 2:
            a, b = (self.value(x, s) if width >= 8 else None for x in args)
            for v, to in ((a, args[1]), (b, args[0])):
                self.store(v, to, s, i)
            self.put(args[0], b, s, width)
            self.put(args[1], a, s, width)
            return
        if op.startswith('cmpxchg'):
            self.compare_and_swap(i, s, width)
            return
        if dst[0] == 'mem' and len(args) == 2 and self.addr(self.value(args[0], s)):
            # The old value stays a part of the new one (add, or, xadd), so the slot keeps what it held as well.
            v, old, k = self.value(args[0], s), self.value(dst, s), self.slot(dst, s)
            self.store(v, dst, s, i)
            if k and stem in ('add', 'or', 'xadd'):
                s[k] = min(v, old, key=self.rank) if self.addr(old) else v
        if op == 'xadd':
            self.put(args[0], self.value(dst, s), s, width)
            return
        if op.startswith('cmov'):
            v = (i.at, None) if fresh else self.value(args[0], s)
            if self.addr(v) and dst[2] == 8:
                old = s.get(dst[1])
                s[dst[1]] = min(v, old, key=self.rank) if self.addr(old) else v
            return
        if stem in KEEPS:
            if dst[0] != 'reg':
                return
            if dst[2] < 8:
                s.pop(dst[1], None)
                return
            if (s.get(dst[1]) or ' ')[0] == 'S':
                s.pop(dst[1])
            old = s.get(dst[1])
            src = (i.at, None) if fresh else self.value(args[0], s) if len(args) > 1 else None
            if stem == 'add':
                self.label(offset, src, old)
            if old and old[0] == 'F':
                if args[0][0] == 'imm' and stem in ('add', 'sub'):
                    s[dst[1]] = ('F', old[1], old[2] + (args[0][1] if stem == 'add' else -args[0][1]))
                elif stem == 'and' and dst[1] == 'rsp':
                    s['rsp'] = ('F', i.at, 0)     # aligned: a base of its own
                else:
                    s.pop(dst[1])
                return
            if stem == 'sub' and self.addr(src) and self.addr(old):
                if (src[1] is None) != (old[1] is None):
                    self.use(old if src[1] is None else src, self.name(dst if src[1] is None else args[0], s), i, 'subtracted')
                s.pop(dst[1])                     # a distance
            elif stem == 'sub' and self.addr(src):
                self.use(src, self.name(args[0], s), i, 'subtracted')     # how a range is tested
                s.pop(dst[1], None)
            elif stem == 'and' and args[0][0] == 'imm' and args[0][1] < 0xFFFF:
                s.pop(dst[1], None)               # the low bits
            elif stem != 'sub' and self.addr(src):
                s[dst[1]] = min(src, old, key=self.rank) if self.addr(old) else src
            elif old and old[0] == 'O' and not self.addr(src):
                s.pop(dst[1])
            return
        if dst[0] == 'reg':
            v = None
            if dst[2] >= 16:                      # a vector: whole or not at all, lanes are not told apart
                near = [w for w in ((i.at, None) if fresh else None, *(self.value(a, s) for a in args)) if self.addr(w)]
                v = min(near, key=self.rank) if near else None
                if op in ('vpxor', 'vxorps', 'pxor', 'xorps', 'vzeroupper'):
                    v = None
            self.put(dst, v, s, width)


def show(t):
    return 'a pointer' if t is None else nice(t.name) if isinstance(t, Fn) else nice(t.split(' ', 1)[1])


def why(scan, t):
    steps, w = [], scan.may_wait(t)
    while isinstance(w, Fn):
        steps.append(nice(w.name))
        w = w.waits
    return ' -> '.join(steps[:4] + (['...'] if len(steps) > 4 else []) + [str(w or 'no, it cannot')])


def allowed(path):
    """`function<TAB>how many<TAB>reason`, at most 10 lines. The count keeps a second kept address in the same
    function from hiding behind the first."""
    rows, bad = {}, []
    for n, line in enumerate(open(path), 1):
        if line.startswith('#') or not line.strip():
            continue
        cells = line.rstrip('\n').split('\t')
        if len(cells) != 3 or not cells[1].isdigit() or int(cells[1]) == 0 or len(cells[2].split()) < 3:
            bad.append(f'{path}:{n}: needs a function, a count and a reason, with tabs between')
        elif cells[0] in rows:
            bad.append(f'{path}:{n}: {cells[0]} is listed twice')
        else:
            rows[cells[0]] = int(cells[1])
    if len(rows) > 10:
        bad.append(f'{path}: {len(rows)} entries, at most 10 are allowed')
    if bad:
        print('\n'.join(bad))
        sys.exit(2)
    return rows


def main(argv):
    allow, also, objdump, every, paths = None, None, 'objdump', False, []
    it = iter(argv)
    for a in it:
        if a == '--allow':
            allow = next(it)
        elif a == '--also':
            also = next(it)
        elif a == '--objdump':
            objdump = next(it)
        elif a == '--every-call':
            every = True
        else:
            paths.append(a)
    rows = {**(allowed(also) if also else {}), **(allowed(allow) if allow else {})}
    scan = Scan(read(paths, objdump), every)
    found = scan.run()
    per = collections.defaultdict(list)
    for x in found:
        per[nice(x.fn.name)].append(x)
    left = 0
    for name, xs in sorted(per.items()):
        # Copies of one function (a generic, or the same one in several inputs) are counted alone.
        most = max(collections.Counter(id(x.fn) for x in xs).values())
        if rows.get(name, 0) >= most:
            print(f'allowed  {name}: {most}')
            continue
        for x in xs:
            left += 1
            f = x.fn
            t = next(i.sym for i in f.code if i.at == x.call)
            t = t if isinstance(t, (Fn, str)) and not (isinstance(t, str) and not t.startswith(('C ', 'unknown '))) else None
            made = f'argument %{x.origin}' if isinstance(x.origin, str) else f'address{" of " + x.var if x.var else ""} made at +{x.origin - f.start:#x}'
            print(f'KEPT  {name}: {made}, kept across the call at +{x.call - f.start:#x} to {show(t)}, then at +{x.use - f.start:#x} {x.how}, from {x.where}')
            print(f'      may wait: {show(t)} -> {why(scan, t)}' if isinstance(t, Fn) else f'      may wait: {why(scan, t)}')
            print(f'      in {f.obj} {f.name}')
    for name in sorted(set(rows) - set(per)):
        print(f'note  {name} is allowed and was not found here')
    waits = sum(f.waits is not None for f in scan.fns)
    sources = sum(f.source or any(isinstance(t, str) and '__tls_get_addr' in t for t in f.calls) for f in scan.fns)
    print(f'tls-scan: {len(scan.fns)} functions, {sources} make a thread address, {waits} may wait; '
          f'{left} kept in {len({id(x.fn) for n, xs in per.items() for x in xs if rows.get(n, 0) < max(collections.Counter(id(y.fn) for y in xs).values())})} functions, '
          f'{sum(len(xs) for n, xs in per.items()) - left} allowed')
    if sources == 0:
        # Nothing to find is no proof: a stripped or a foreign file looks the same.
        print('tls-scan: no thread address anywhere in the input: is this Blood code for x86-64?')
        sys.exit(2)
    sys.exit(bool(left))


try:
    main(sys.argv[1:])
except Exception as e:       # 1 means findings, so a fault of the scan must not end in it
    import traceback
    traceback.print_exc()
    fail(f'the scan itself failed: {e!r}')
