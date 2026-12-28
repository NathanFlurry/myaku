/* Runs the functions of random_c.py and prints the name of each that used a wrong thread's address. See fuzz.sh. */
#include <stdio.h>
#include <string.h>
#define N 61
__thread long words[64] __attribute__((tls_model("initial-exec")));
volatile long cur = 0, bad;
long lk;                            /* the owner word of a lock */
volatile double sink, one = 1;
double real(void) { return one; }
static unsigned long fs[N];
extern void (*const all[])(long);
extern const int nall;
long leaf(long x) { return x * 3 + 1; }

/* Goes on with the next thread block. No function returns to one it has seen, so no kept address is right by luck. */
void blood$wait(void) {
    cur = (cur + 1) % N;
    __asm__ volatile("wrfsbase %0" ::"r"(fs[cur]));
}

int main() {
    static char blocks[N * 4096] __attribute__((aligned(4096)));
    static char hit[100000];
    __asm__("rdfsbase %0" : "=r"(fs[0]));
    long off = (char *)words - (char *)fs[0];
    for (int i = 0; i < 64; i++) words[i] = 0;
    for (int k = 1; k < N; k++) {
        fs[k] = (unsigned long)blocks + k * 4096 + 2048;
        memcpy((char *)fs[k] - 1024, (char *)fs[0] - 1024, 2048);
        *(unsigned long *)fs[k] = fs[k];
        for (int i = 0; i < 64; i++) ((long *)(fs[k] + off))[i] = k;
    }
    for (int f = 0; f < nall; f++)
        for (long x = 0; x < 64; x++) {
            bad = 0;
            all[f](x);
            while (cur) blood$wait();
            hit[f] |= bad;
        }
    for (int f = 0; f < nall; f++)
        if (hit[f]) printf("f%d\n", f);
}
