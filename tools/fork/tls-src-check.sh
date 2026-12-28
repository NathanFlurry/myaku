#!/bin/sh
# Find a thread's address that std's source keeps in a local across a call that can wait.
# Usage: tls-src-check.sh [--ids] [folder or file]...    without one: std/ of this checkout
#   --ids    also thread ids (`current_tid`): the compiler makes one from the address of a thread-local variable.
#            Without the functions tls-scan/allow.txt lists, which run on a thread's own stack
# Exit 0: nothing found. 1: findings. 2: the input is no good.
#
# `rt_tls_addr` answers a plain number, so no compiler rule can read it again: the reload rule covers the reads the
# compiler makes, tls-scan/ the machine code, and this the lines somebody has to change.
# Read as text, function by function. A call can wait when it reaches the task switch, a job run through a pointer or
# a scheduler hook, by the names of the functions on the way. Names are matched, types are not: where two functions
# share a name either may be meant, so the check says too much rather than too little.
set -eu
ids=
if [ "${1:-}" = --ids ]; then ids=--ids; shift; fi
allow=$(cd "$(dirname "$0")" && pwd)/tls-scan/allow.txt
if [ $# -eq 0 ]; then cd "$(dirname "$0")/../.."; set -- std; fi
exec python3 -I - "$ids" "$allow" "$@" <<'PY'
import collections, os, re, sys, traceback


def broken(*what):            # 1 means findings, so a fault of the check must not end in it
    traceback.print_exception(*what)
    sys.stderr.flush()
    os._exit(2)


sys.excepthook = broken
ids, roots = sys.argv[1], sys.argv[3:]
allowed = {line.split('\t')[0] for line in open(sys.argv[2]) if line.strip() and line[0] != '#'}
# Where a task leaves its thread, or runs code nobody knows here.
WAITS = {'FiberSys.switch_to', 'JobSys.run', 'DetHookCall.call', 'PoolHookCall.call'}
CALL = re.compile(r'(?<![\w#])((?:[A-Za-z_]\w*\.)*[A-Za-z_]\w*)\s*(<[\w\s.,<>?:&()\[\]]*?>)?\(')
WORDS = {'if', 'while', 'match', 'for', 'loop', 'return', 'fail', 'continue', 'break', 'fn', 'in', 'let', 'else', 'defer', 'is', 'mut', 'move', 'catch'}
FN = re.compile(r'\bfn\s+((?:\w+\.)*\w+)\s*(?:<[^({]*?>)?\(')


def blank(text):
    """The text without comments and strings, at the same length."""
    def out(m):
        return re.sub(r'[^\n]', ' ', m.group(0))
    return re.sub(r'"""(?:.|\n)*?"""|r"[^"\n]*"|"(?:\\.|[^"\\\n])*"|//[^\n]*|\'(?:\\.[^\'\n]*|[^\'\\\n])\'', out, text)


def close(text, at, pair='()'):
    depth = 0
    for n in range(at, len(text)):
        depth += (text[n] == pair[0]) - (text[n] == pair[1])
        if depth == 0:
            return n
    return len(text) - 1


def top(expr):
    """The parts of an expression that are its value: arguments of calls left out."""
    out, n = '', 0
    while n < len(expr):
        if expr[n] == '(' and re.search(r'[\w>]\s*$', expr[:n]) and not re.search(r'\b(if|match|while|return)\s*$', expr[:n]):
            out, n = out + '()', close(expr, n) + 1
        elif expr[n] == '[':
            n = close(expr, n, '[]') + 1
        else:
            out, n = out + expr[n], n + 1
    # A condition is no value, nor is a comparison.
    out = re.sub(r'\b(if|while|match)\b[^{]*\{', '{', out)
    return re.sub(r'[^{};]*(==|!=|<=|>=|&&|\|\|)[^{};]*', ' ', out)


def split(s):
    out, depth, cur = [], 0, ''
    for ch in s:
        if ch == ',' and depth == 0:
            out.append(cur); cur = ''
            continue
        depth += (ch in '([{') - (ch in ')]}')
        cur += ch
    return out + [cur] if cur.strip() else out


class Fn:
    pass


fns, files = [], []
for root in roots:
    if os.path.isfile(root):
        files.append(root)
    for folder, _, names in os.walk(root):
        files += [os.path.join(folder, n) for n in names if n.endswith('.blood') and not n.endswith('_tests.blood')]
if not files:
    print(f'tls-src-check: no .blood file in {" ".join(roots)}', file=sys.stderr)
    sys.exit(2)
for path in sorted(files):
    raw = open(path).read()
    text = blank(raw)
    space = re.search(r'^\s*namespace\s+([\w.]+)', text, re.M)
    for m in FN.finditer(text):
        f = Fn()
        f.path, f.name, f.space = path, m.group(1), space.group(1) if space else ''
        f.short = f.name.split('.')[-1]
        f.full = f.name if f.name.startswith('std.') or not f.space else f'{f.space}.{f.name}'
        end = close(text, m.end() - 1)
        f.params = [re.sub(r'^(?:mut|move)\s+', '', p.strip()).split(':')[0].strip() for p in split(text[m.end():end])]
        body = re.compile(r'[{;=]|\n\s*\n').search(text, end + 1)
        f.from_, f.to, f.raw = end, end, raw
        f.makes = None
        if body and body.group(0) == '{':
            f.from_, f.to = body.start(), close(text, body.start(), '{}')
        elif body and body.group(0) == '=':
            line = raw[body.start():raw.find('\n', body.start())]
            f.makes = 'address' if '"rt_tls_addr"' in line else 'id' if '"current_tid"' in line else None
        f.text = text
        f.defers = []
        for d in re.finditer(r'\b(?:err)?defer\b[^\n{]*(\{)?', text[f.from_:f.to]):
            f.defers.append((f.from_ + d.start(), close(text, f.from_ + d.end() - 1, '{}') if d.group(1) else f.from_ + d.end()))
        f.calls = []
        for c in CALL.finditer(text, f.from_, f.to):
            name = c.group(1)
            if name.split('.')[0] in WORDS or re.search(r'\bfn\s+$', text[max(0, c.start() - 8):c.start()]):
                continue
            f.calls.append((c.start(), c.end() - 1, close(text, c.end() - 1), name))
        fns.append(f)

by_short, by_full = collections.defaultdict(list), collections.defaultdict(list)
for f in fns:
    by_short[f.short].append(f)
    by_full[f.full].append(f)


def meant(f, name):
    """The functions a call may mean. `x.push(..)` on a value may be any type's method of that name."""
    last = name.split('.')[-1]
    if '.' not in name:
        near = [g for g in by_short[last] if '.' not in g.name.removeprefix(g.space + '.')]
        return [g for g in near if g.space == f.space] or near
    if name.startswith('std.'):
        return by_full.get(name) or [g for g in by_short[last] if g.full.endswith('.'.join(name.split('.')[-2:]))]
    if name.split('.')[-2][0].isupper():
        return [g for g in by_short[last] if ('.' + g.full).endswith('.' + name)]
    return [g for g in by_short[last] if '.' in g.name]


callers = collections.defaultdict(dict)       # a dict for its fixed order
for f in fns:
    f.waits = None
    for _, _, _, name in f.calls:
        if any(name == w or name.endswith('.' + w) for w in WAITS):
            f.waits = f.waits or name
        for g in meant(f, name):
            callers[g][f] = True
todo = [f for f in fns if f.waits]
while todo:
    g = todo.pop()
    for f in callers[g]:
        if f.waits is None:
            f.waits = g
            todo.append(f)


def kinds(f, expr, held, at):
    """What address the value of an expression is, if one."""
    e = top(expr)
    for name in re.findall(r'((?:\w+\.)*\w+)\s*(?:<[\w.]*>)?\(\)', e):
        if re.search(re.escape(name) + r'\s*(?:<[\w.]*>)?\(\)\s*\.', e):
            continue
        for g in meant(f, name):
            if g.makes:
                return g.makes
    for name in re.findall(r'(?<![\w.])[A-Za-z_]\w*(?![\w(.])', e):
        if name in held and any(b <= at <= t for b, t in held[name][1]):
            return held[name][0]
    return None


def block(f, at):
    """The innermost braces around a place."""
    depth = 0
    for n in range(at - 1, f.from_ - 1, -1):
        if f.text[n] == '}':
            depth += 1
        elif f.text[n] == '{':
            if depth == 0:
                return n, close(f.text, n, '{}')
            depth -= 1
    return f.from_, f.to


def analyse(f):
    """Locals that hold an address: name, kind, from where, to where. And what the callees get from them."""
    held = collections.OrderedDict()
    f.sets = collections.defaultdict(list)
    for n, p in enumerate(f.params):
        if n in f.given:
            held[p] = (f.given[n], [(f.from_, f.to)], f'argument `{p}`')
    for m in re.compile(r'(?:\blet\s+(?:mut\s+)?)?(?<![\w.])([A-Za-z_]\w*)\s*(?::\s*[\w.<>]+\s*)?=(?![=>])\s*').finditer(f.text, f.from_, f.to):
        depth, n = 0, m.end()
        while n < f.to:                       # to the end of the statement
            c = f.text[n]
            depth += (c in '([{') - (c in ')]}')
            if depth < 0 or depth == 0 and c in ';,' or depth == 0 and c == '\n' and not re.match(r'\s*(else|[-+*/&|^.])', f.text[n:n + 40]) and not re.search(r'[-+*/&|^=]\s*$', f.text[m.end():n]):
                break
            n += 1
        kind = kinds(f, f.text[m.end():n], held, m.start())
        name = m.group(1)
        declared = f.text[m.start():m.start() + 4] == 'let '
        if kind:
            lo, hi = block(f, m.start())
            if not declared:                  # `x = ..` lives where `let x` stands
                d = [x for x in re.finditer(r'\blet\s+' + name + r'\b', f.text[f.from_:m.start()])]
                if d:
                    hi = block(f, f.from_ + d[-1].start())[1]
            if name in held and held[name][2].startswith('argument'):
                continue
            if name in held and held[name][0] == kind:
                held[name][1].append((n, hi))
            else:
                held[name] = (kind, [(n, hi)], f'`{name}`')
        f.sets[name].append(n)                # whatever it holds now, it is no longer what it held before
    return held


ENDS = re.compile(r'\b(return|fail)\b|\brt_trap\s*\(')


def goes_on(text, stops=()):
    """Whether the rest of a block can come to its end. `x ?? return` ends only sometimes, and behind a `=>` stands
    another arm of the `match`. `stops` are more words that leave it."""
    depth = 0
    for n, ch in enumerate(text):
        depth += (ch == '{') - (ch == '}')
        if depth:
            continue
        if text.startswith('=>', n):
            return True
        m = ENDS.match(text, n) or next((w for w in stops if re.compile(r'\b' + w + r'\b').match(text, n)), None)
        if m and not re.search(r'\?\?\s*$', text[:n]):
            return False
    return True


JUMPS = ('break', 'continue')


def comes_round(f, q, shut):
    """Whether what runs after a call at `q` can come to the end `shut` of the innermost loop around it."""
    lo, hi = block(f, q)
    at = q
    while hi <= shut:
        if not goes_on(f.text[at:hi], JUMPS):
            return False
        if hi == shut or lo <= f.from_:
            return True
        at = hi + 1
        lo, hi = block(f, lo)
    return True


WHILE = re.compile(r'\bwhile\b[^{};]*(?=\{)')


def loops(f, at):
    """The loops around a place, the innermost first: where the head starts, and the braces."""
    b, out = block(f, at), []
    for m in WHILE.finditer(f.text, b[0], b[1]):      # in a head: it runs again in each round
        if m.start() < at < m.end():
            out.append((m.start(), m.end(), close(f.text, m.end(), '{}')))
    while b[0] > f.from_:
        head = re.search(r'\b(loop|while|for)\b[^{};]*$', f.text[f.from_:b[0]])
        if head:
            out.append((f.from_ + head.start(), *b))
        b = block(f, b[0])
    return out


def reaches(f, q, r, stops=()):
    """Whether what runs after a call at `q` can come to `r`, going by the braces. `stops` as in `goes_on`."""
    lo, hi = block(f, q)
    at = q
    while not lo <= r <= hi:
        if not goes_on(f.text[at:hi], stops): # a `return` further down in the same block
            return False
        after = hi + 1
        while True:                           # the other branches of this `if`
            m = re.compile(r'\s*else\b[^{;]*').match(f.text, after)
            if not m or m.end() >= f.to or f.text[m.end()] != '{':
                break
            end = close(f.text, m.end(), '{}')
            if m.start() < r <= end:
                return False
            after = end + 1
        at = hi + 1
        if lo <= f.from_:
            break
        lo, hi = block(f, lo)
    return True


def within(f, at, place):
    lo, hi = block(f, at)
    return lo <= place <= hi


def set_again(f, name, q, r):
    """Whether the local gets a new value on every way from `q` to `r`: in a block around either of them."""
    return any(q < a <= r and (within(f, a, q) or within(f, a, r)) for a in f.sets[name])


def used_after(f, name, q, hi, every):
    """The first use of what the local holds when a call at `q` returns, or None. Goes from place to place: within the
    innermost loop straight on, then to where that loop leads, its next round or the code behind it. A `return` at the
    end of a loop stops neither a `break` nor a `continue` before it."""
    places, seen = [q], set()
    while places:
        p = places.pop(0)
        if p in seen or p > hi:
            continue
        seen.add(p)
        top_, start, end = next(iter(loops(f, p)), (f.from_, f.from_, f.to))
        def comes(r):
            return p < r <= end and reaches(f, p, r, JUMPS) and not set_again(f, name, p, r)
        for u in every:
            if comes(u):
                return u
        if end >= hi:                         # no loop, or one that makes the local anew in each round
            continue
        jumps = [(m.group(), m.start()) for m in re.compile(r'\b(?:break|continue)\b').finditer(f.text, p, end)
                 if loops(f, m.start())[0][1:] == (start, end)]
        again = comes_round(f, p, end) and not set_again(f, name, p, end) or any(w == 'continue' and comes(n) for w, n in jumps)
        if again:
            for u in every:
                if top_ < u < start:
                    return u
            places.append(start + 1)
        if again and not f.text.startswith('loop', top_) or any(w == 'break' and comes(n) for w, n in jumps):
            places.append(end + 1)
    return None


def chain(f):
    out = []
    while isinstance(f, Fn) and len(out) < 6:
        out.append(f.short)
        f = f.waits
    return ' -> '.join(out + ([f] if isinstance(f, str) else ['...']))


for f in fns:
    f.given = {}
work = collections.deque(fns)
# Functions whose value is an address: a body that ends in one.
again = True
while again:
    again = False
    for f in fns:
        if f.makes is None and f.to > f.from_:
            last = re.split(r'[;\n]', f.text[f.from_ + 1:f.to].strip())[-1].strip()
            kind = kinds(f, last, {}, 0) if re.search(r'\(\)', last) else None
            if kind and not last.startswith('let '):
                f.makes = kind
                again = True

found, sources = {}, 0
queued = set(fns)
while work:
    f = work.popleft()
    queued.discard(f)
    if f.to <= f.from_:
        continue
    held = analyse(f)
    found[f] = []
    for at, opened, shut, callee in f.calls:
        args = split(f.text[opened + 1:shut])
        for n, a in enumerate(args):
            kind = kinds(f, a, held, at)
            for g in meant(f, callee) if kind else ():
                n += len(g.params) > len(args) and g.params[0] == 'self'
                if n not in g.given:
                    g.given[n] = kind
                    if g not in queued:
                        queued.add(g); work.append(g)
    for name, (kind, spans, what) in held.items():
        for lo, hi in spans:
            every = [m.start() for m in re.compile(r'(?<![\w.])' + re.escape(name) + r'(?!\w|\s*:|\s*=[^=])').finditer(f.text, f.from_, hi)]
            for at, opened, shut, callee in f.calls:
                # In a loop that the local outlives, also an address made behind the call: the next round brings it there.
                if not (lo <= at <= hi or any(l[1] < lo < l[2] < hi for l in loops(f, at))):
                    continue
                is_wait = any(callee == w or callee.endswith('.' + w) for w in WAITS)
                why = callee if is_wait else next((chain(g) for g in meant(f, callee) if g.waits), None)
                if why is None:
                    continue
                # A `defer` before the call runs after it.
                use = next((u for u in every if lo <= u < at and any(a < u < b and within(f, a, at) for a, b in f.defers)), None)
                if use is None:
                    use = used_after(f, name, shut, hi, every)
                if use is not None:
                    line = lambda n: f.text.count('\n', 0, n) + 1
                    found[f].append((kind, what, line(lo), line(at), callee, line(use), why))
                    break

left = 0
for f in fns:
    for kind, what, made, at, callee, use, why in found.get(f, []):
        if kind == 'id' and (not ids or f.full in allowed):
            continue
        left += 1
        print(f'{f.path}:{made}: {f.full} keeps a thread {kind} in {what} across {callee} (line {at}) and uses it in line {use}; it waits: {why}')
makers = sum('rt_tls_addr' in f.text[f.from_:f.to] for f in fns)
print(f'tls-src-check: {len(files)} files, {len(fns)} functions, {makers} read the thread address, {sum(f.waits is not None for f in fns)} can wait; {left} kept')
sys.exit(bool(left))
PY
