"""Random C functions around a thread-local array, for fuzz.sh. Usage: random_c.py <seed> <functions>"""
import random, sys
r, count = random.Random(int(sys.argv[1])), int(sys.argv[2])
# `cur` is the number of the thread block in use, and every word of a block holds that number.
print('''extern __thread long words[64] __attribute__((tls_model("initial-exec")));
extern volatile long cur, bad; extern void blood$wait(void); extern long leaf(long);
extern double real(void); extern volatile double sink; extern long lk;
#define T(v) do { if ((v) != cur) bad = 1; } while (0)
static __attribute__((noinline)) void reads(long *p) { T(*p); }
/* The wrong read after its own wait is this function's fault, not the caller's. */
static __attribute__((noinline)) void waits_then_reads(long *p) { T(p[0]); blood$wait(); long b = bad; T(p[0]); bad = b; }
static __attribute__((noinline)) long *addr(int k) { return &words[k & 63]; }
/* A lock whose owner word holds an address of the thread: taken, given back, and stored by an exchange. */
static __attribute__((noinline)) long owner(void) { return (long)words; }
#define OWNED if (((lk - owner()) & ~511) != 0) bad = 1
#define TAKE(p) do { long z = 0; lk = 0; __atomic_compare_exchange_n(&lk, &z, (long)(p), 0, 5, 5); OWNED; } while (0)
#define GIVE(me) do { long z = (me); lk = owner(); if (!__atomic_compare_exchange_n(&lk, &z, 0, 0, 5, 5)) bad = 1; } while (0)
#define SET(p) do { __atomic_exchange_n(&lk, (long)(p), 5); OWNED; } while (0)
static __attribute__((noinline)) void deep(void) { blood$wait(); if (cur == 77) leaf(0); }
''')


def stmt(depth):
    k = r.randrange(22)
    if k == 17: return f'TAKE(p{r.randrange(3)});'
    if k == 18: return 'GIVE(me);'
    if k == 19: return 'me = (long)words;'
    if k == 20: return f'SET(p{r.randrange(3)});'
    if k == 21: return f'd{r.randrange(3)} = real();'
    if k < 4: return 'blood$wait();' if r.random() < .7 else 'deep();'
    if k < 6: return f'p{r.randrange(3)} = &words[{r.randrange(64)}];'
    if k == 6: return f'p{r.randrange(3)} = addr(x + {r.randrange(9)});'
    if k < 9: return f'T(*p{r.randrange(3)});'
    if k < 11: return f'T(words[{r.randrange(64)}]);'
    if k == 11: return f'reads(p{r.randrange(3)});'
    if k == 12: return f'waits_then_reads(p{r.randrange(3)});' if r.random() < .3 else 'x += leaf(x);'
    if depth == 0: return f'T(words[(x + {r.randrange(9)}) & 63]);'
    if k < 15:
        other = f' else {{ {body(depth - 1)} }}' if r.random() < .5 else ''
        return f'if (x & {1 << r.randrange(6)}) {{ {body(depth - 1)} }}{other}'
    if k == 15: return f'for (int i = 0; i < (x & 3); i++) {{ {body(depth - 1)} }}'
    return 'switch (x & 7) { ' + ' '.join(f'case {c}: {body(depth - 1)}' + (' break;' if r.random() < .8 else '') for c in range(6)) + ' }'


def body(depth):
    return ' '.join(stmt(depth) for _ in range(r.randrange(1, 5)))


for f in range(count):
    # Numbers alive across the waits: they are spilled beside the addresses.
    print(f'void f{f}(long x) {{ long *p0 = &words[1], *p1 = p0 + 3, *p2 = p1; long me = (long)words; '
          f'double d0 = real(), d1 = real(), d2 = real(); {body(2)} {body(2)} sink = d0; sink = d1; sink = d2; }}')
print('void (*const all[])(long) = {' + ', '.join(f'f{f}' for f in range(count)) + f'}}; const int nall = {count};')
