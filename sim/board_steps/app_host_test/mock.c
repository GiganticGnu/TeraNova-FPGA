/* Host mock of the board for helloworld.c (board steps, branch teranova-steps;
 * based on sim/final/app_host_test/mock.c of the final branch). Build with
 * -DTN_STEP=4..9: steps 4..8 use 64-bit integers, step 9 Q8.8.
 * - the PS DDR high is a real mapping at 0x8_0000_0000 (so the app's fixed
 *   addresses work unchanged)
 * - a fake timer (advances 10 ns per read), GPIO, GIC and a fake PL:
 *   a toggle of GPIO channel 1 starts a run (ignored while one is running);
 *   done goes low, and 14.02 us later the PL writes C (its own, independent
 *   fixed-point code), done goes high and the interrupt fires (or stays pending
 *   while it is disabled, like the GIC)
 * - checks the cache maintenance: at every start, A and B must have been
 *   flushed (whole range) since the CPU last wrote them; before the CPU reads C
 *   after a run, C must have been invalidated (whole range)
 * - fault injection: TN_FAULT_RUN=n corrupts C in PL run n; TN_STALE=1 leaves
 *   a pending done interrupt from before the GIC was set up
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include "xil_types.h"
#include "xiltimer.h"
#include "xgpio.h"
#include "xscugic.h"
#include "xil_cache.h"

#ifndef TN_STEP
#error "build with -DTN_STEP=4..9"
#endif
#define DDR 0x800000000ULL
#define A_OFF 0x0000
#define B_OFF 0x5000
#define C_OFF 0xA000
#if TN_STEP >= 9
#define BYTES 5000
#else
#define BYTES 20000
#endif

#ifndef TN_MOCK_PL_NS
#define TN_MOCK_PL_NS 20000                 /* time the fake PL takes */
#endif
static uint64_t now_ns;                  /* fake time */
static u32 gpio1, done_level;
static int running; static uint64_t done_at;
static int irq_enabled, irq_pending;
static Xil_InterruptHandler isr; static void *isr_ref;
static int pl_runs, fault_run, stale;
static int flushedA, flushedB, invalidatedC, c_needs_inval;
int mock_errors;

__attribute__((constructor)) static void mock_init(void) {
    void *p = mmap((void *)DDR, 0x10000, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
    if (p != (void *)DDR) { perror("mmap DDR"); exit(2); }
    char *f = getenv("TN_FAULT_RUN"); fault_run = f ? atoi(f) : 0;
    char *s = getenv("TN_STALE"); stale = s ? atoi(s) : 0;
}

static void pl_finish(void) {
#if TN_STEP >= 9
    /* independent fixed-point multiply: exact sum, +128, floor(/256), saturate */
    int16_t *A = (int16_t *)(DDR + A_OFF), *B = (int16_t *)(DDR + B_OFF), *C = (int16_t *)(DDR + C_OFF);
    for (int i = 0; i < 50; i++)
        for (int j = 0; j < 50; j++) {
            long long s = 128;
            for (int k = 0; k < 50; k++) s += (long long)A[i * 50 + k] * B[k * 50 + j];
            long long q = s >> 8;                /* gcc: arithmetic = floor */
            if (q > 32767) q = 32767;
            if (q < -32768) q = -32768;
            C[i * 50 + j] = (int16_t)q;
        }
#else
    /* independent 64-bit multiply: 128-bit products, keep the low 64 bits */
    uint64_t *A = (uint64_t *)(DDR + A_OFF), *B = (uint64_t *)(DDR + B_OFF), *C = (uint64_t *)(DDR + C_OFF);
    for (int i = 0; i < 50; i++)
        for (int j = 0; j < 50; j++) {
            unsigned __int128 s = 0;
            for (int k = 0; k < 50; k++) s += (unsigned __int128)A[i * 50 + k] * B[k * 50 + j];
            C[i * 50 + j] = (uint64_t)s;
        }
#endif
    if (pl_runs == fault_run) C[1234] ^= 0x0100;
    running = 0; done_level = 1; c_needs_inval = 1; invalidatedC = 0;
    if (irq_enabled && isr) isr(isr_ref); else irq_pending = 1;
}

void XTime_GetTime(XTime *t) {
    now_ns += 10;
    if (running && now_ns >= done_at) pl_finish();
    *t = (now_ns * 9999ULL) / 100000ULL;     /* 99.99 MHz ticks */
}
int usleep(unsigned long us) { XTime t; now_ns += us * 1000ULL; XTime_GetTime(&t); return 0; }
void init_platform(void) {}
void cleanup_platform(void) {}

int XGpio_Initialize(XGpio *p, UINTPTR b) { p->BaseAddress = b; return 0; }
void XGpio_SetDataDirection(XGpio *p, unsigned ch, u32 d) { (void)p; (void)ch; (void)d; }
u32 XGpio_DiscreteRead(XGpio *p, unsigned ch) {
    (void)p; XTime t; XTime_GetTime(&t);
    return ch == 1 ? gpio1 : done_level;
}
void XGpio_DiscreteWrite(XGpio *p, unsigned ch, u32 v) {
    (void)p;
    if (ch != 1) return;
    if ((v & 1) != gpio1) {                  /* toggle -> start pulse */
        gpio1 = v & 1;
        if (!running) {
            pl_runs++;
            if (pl_runs > 1 || !stale) {     /* (the stale-test run happens before data exist) */
                if (!(flushedA && flushedB)) { printf("MOCK ERROR: PL started, A/B not flushed\n"); mock_errors++; }
            }
            if (c_needs_inval) { printf("MOCK ERROR: new run, but C of the last run was never invalidated\n"); mock_errors++; }
            flushedA = flushedB = 0;
            running = 1; done_level = 0; done_at = now_ns + TN_MOCK_PL_NS;
        }
    }
}

XScuGic_Config cfg;
XScuGic_Config *XScuGic_LookupConfig(UINTPTR id) { (void)id; return &cfg; }
int XScuGic_CfgInitialize(XScuGic *p, XScuGic_Config *c, UINTPTR b) {
    (void)p; (void)c; (void)b;
    if (stale) irq_pending = 1;              /* an edge from before the GIC was set up */
    return 0;
}
int XScuGic_Connect(XScuGic *p, u32 id, Xil_InterruptHandler h, void *r) { (void)p; (void)id; isr = h; isr_ref = r; return 0; }
void XScuGic_SetPriorityTriggerType(XScuGic *p, u32 id, u8 a, u8 b) { (void)p; (void)id; (void)a; (void)b; }
void XScuGic_Enable(XScuGic *p, u32 id) {
    (void)p; (void)id; irq_enabled = 1;
    if (irq_pending && isr) { irq_pending = 0; isr(isr_ref); }
}
void XScuGic_Disable(XScuGic *p, u32 id) { (void)p; (void)id; irq_enabled = 0; }
void XScuGic_InterruptHandler(void *p) { (void)p; }
void Xil_ExceptionInit(void) {}
void Xil_ExceptionRegisterHandler(u32 id, Xil_ExceptionHandler h, void *d) { (void)id; (void)h; (void)d; }
void Xil_ExceptionEnable(void) {}

static int covers(INTPTR a, INTPTR len, uint64_t off) {
    return (uint64_t)a <= DDR + off && (uint64_t)a + (uint64_t)len >= DDR + off + BYTES;
}
void Xil_DCacheFlushRange(INTPTR a, INTPTR len) {
    if (a % 64 || len % 64) { printf("MOCK ERROR: flush not on whole cache lines\n"); mock_errors++; }
    if (covers(a, len, A_OFF)) flushedA = 1;
    if (covers(a, len, B_OFF)) flushedB = 1;
}
void Xil_DCacheInvalidateRange(INTPTR a, INTPTR len) {
    if (a % 64 || len % 64) { printf("MOCK ERROR: invalidate not on whole cache lines\n"); mock_errors++; }
    if (covers(a, len, C_OFF)) { invalidatedC = 1; c_needs_inval = 0; }
}
void mock_check_end(void) {
    if (c_needs_inval) { printf("MOCK ERROR: C of the last run was never invalidated\n"); mock_errors++; }
}
int mock_pl_runs(void) { return pl_runs; }
