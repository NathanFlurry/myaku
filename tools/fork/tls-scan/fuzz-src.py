#!/usr/bin/env python3
"""tls-src-check.sh against random functions: branches, loops and jumps around a wait. The truth comes from following
every path through the tree a function was made from. Usage: fuzz-src.py <scratch folder> [first seed] [last seed]
Exit 1 when the check misses one. An extra one is no fault: the check does not see that a place is never reached."""
import os, random, re, subprocess, sys

check = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tls-src-check.sh')
first = int(sys.argv[2]) if len(sys.argv) > 2 else 0
seeds = range(first, int(sys.argv[3]) + 1 if len(sys.argv) > 3 else first + 1000)


def gen(r, depth, inloop):
    out = []
    for _ in range(r.randint(1, 3)):
        k = r.choice(['use','wait','set','if','if','ifelse','loop','while','end','maybe','match'] if depth < 3 else ['use','wait','set'])
        if k in ('if','ifelse','match'):
            out.append((k, gen(r, depth+1, inloop), gen(r, depth+1, inloop) if k != 'if' else []))
        elif k in ('loop','while'): out.append((k, gen(r, depth+1, True)))
        elif k in ('end','maybe'):
            w = r.choice(['return','break','continue'] if inloop else ['return'])
            out.append((k, w))
            if k == 'end': break
        else: out.append((k,))
    return out

def text(b, ind):
    p = '    '*ind; o = []
    for s in b:
        k = s[0]
        if k == 'use': o.append(p+'rt_store_u64(tls, 0u64, 1u64)')
        elif k == 'wait': o.append(p+'seed_waits()')
        elif k == 'set': o.append(p+'tls = rt_tls_addr<RtTls>()')
        elif k == 'nop': o.append(p+'seed_leaf(1u64)')
        elif k == 'end': o.append(p+s[1])
        elif k == 'maybe': o.append(p+f'let k: u64 = n ?? {s[1]}')
        elif k == 'if': o += [p+'if c() {', *text(s[1], ind+1), p+'}']
        elif k == 'ifelse': o += [p+'if c() {', *text(s[1], ind+1), p+'} else {', *text(s[2], ind+1), p+'}']
        elif k == 'match': o += [p+'match c2() {', p+'    0u64 => {', *text(s[1], ind+2), p+'    }', p+'    _ => {', *text(s[2], ind+2), p+'    }', p+'}']
        else: o += [p+('loop {' if k == 'loop' else 'while c() {'), *text(s[1], ind+1), p+'}']
    return o

def thin(r, b):
    # Mostly one use, one or two waits, now and then one new read, in a frame of loops and branches.
    if r.random() < 0.3: return b
    b = [('loop', b + [('end', r.choice(['return','break']))])] if r.random() < 0.5 else b
    leaves = []
    def walk(b):
        for i, s in enumerate(b):
            if s[0] in ('use','wait','set'): leaves.append((b, i))
            for x in s[1:]:
                if isinstance(x, list): walk(x)
    walk(b); r.shuffle(leaves)
    kinds = ['use','wait'] + r.choice([[],['wait'],['set'],['use']])
    for n, (l, i) in enumerate(leaves): l[i] = (kinds[n] if n < len(kinds) else 'nop',)
    return b

def retry(r, d):
    # A loop that uses, waits in a branch, jumps, and leaves at its end; loops of the same kind inside it.
    def branch(k):
        b = [r.choice([('wait',),('wait',),('use',),('nop',),('set',)]) for _ in range(r.randint(0, 1))]
        if d < 1 and r.random() < 0.15: b += retry(r, d+1)
        if r.random() < 0.7: b.append((r.choice(['end','end','maybe']), r.choice(['continue','continue','break','return'])))
        return b or [('nop',)]
    body = [('use',)] if r.random() < 0.5 else []
    for _ in range(r.randint(1, 3)):
        k = r.choice(['if','if','ifelse','match','wait','maybe'])
        body.append((k,) if k == 'wait' else (k, r.choice(['continue','break','return'])) if k == 'maybe' else (k, branch(k), branch(k) if k != 'if' else []))
    if r.random() < 0.2: body.append(('set',))
    if r.random() < 0.7: body.append(('end', r.choice(['return','break'])))
    return [(r.choice(['loop','while']), body)] + ([('use',)] if r.random() < 0.15 else [])
# state: set of {fresh, stale}; returns dict of exits

def run(b, st, bad):
    ex = {'break': set(), 'continue': set()}
    st = set(st)
    for s in b:
        if not st: break
        k = s[0]
        if k == 'use': bad[0] |= 'stale' in st
        elif k == 'wait': st = {'stale'}
        elif k == 'set': st = {'fresh'}
        elif k == 'nop': pass
        elif k in ('end','maybe'):
            if s[1] in ex: ex[s[1]] |= st
            if k == 'end': st = set()
        elif k in ('if','ifelse','match'):
            a, ea = run(s[1], st, bad); c, ec = run(s[2], st, bad)
            st = a | c
            for w in ex: ex[w] |= ea[w] | ec[w]
        else:
            head, brk = set(st), set()
            while True:
                a, e = run(s[1], head, bad)
                brk |= e['break']; new = head | a | e['continue']
                if new == head: break
                head = new
            st = brk | (head if k == 'while' else set())
    return st, ex
prog, truth = ['namespace std.rt;','priv fn rt_tls_addr<T>() -> u64 = @intrinsic("rt_tls_addr");','priv fn seed_waits() { provide { FiberSys } { FiberSys.switch_to(0u64, 0u64, 0u64) } }'], {}
for sd in seeds:
    r = random.Random(sd); b = retry(r, 0) if sd % 2 else thin(r, gen(r, 0, False)); bad = [False]
    run(b, {'fresh'}, bad); truth[f'std.rt.f{sd}'] = bad[0]
    prog += [f'fn f{sd}(n: Option<u64>) {{', '    let tls = rt_tls_addr<RtTls>()', *text(b, 1), '}']
name = os.path.join(sys.argv[1], 'random.blood'); open(name, 'w').write('\n'.join(prog)+'\n')
out = subprocess.run([check, name], capture_output=True, text=True)
assert out.returncode in (0, 1), out.stderr
got = set(re.findall(r': (std\.rt\.f\d+) keeps', out.stdout))
miss = [n for n in truth if truth[n] and n not in got]; extra = [n for n in truth if not truth[n] and n in got]
for n in miss[:8]:
    print(f'MISSED {n}, see {name}')
print(f'fuzz-src: {len(truth)} functions, {sum(truth.values())} keep an address, {len(miss)} missed, {len(extra)} extra')
sys.exit(bool(miss))
