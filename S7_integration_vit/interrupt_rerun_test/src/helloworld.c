/******************************************************************************
 * TeraNova-FPGA  --  FINAL BRANCH (rung 9): 50x50 matrix multiplication on the PL
 * in signed Q8.8 fixed point, A/B/C in the PS DDR, on the ZCU102.
 *
 * Hardware (scripts/final_rung9_bd.tcl, hdl/rung9/teranova_core.vhd):
 *   - A, B and C are int16_t arrays (Q8.8: value = raw / 256) in the PS DDR at
 *         A 0x8_0000_0000   B 0x8_0000_5000   C 0x8_0000_A000   (DDR high,
 *     not used by the linker script), 50x50, row major, 5000 bytes each
 *   - the PL reads A through S_AXI_HP0 and B through S_AXI_HP1 itself, in bursts,
 *     multiplies with a new 5x5 block pair every clock cycle, rounds every result
 *     to nearest (ties up) and saturates it to 16 bits, and writes C through HP0
 *   - start = one toggle of AXI GPIO channel 1 (toggle2pulse makes the pulse),
 *     done  = pl_ps_irq0 (IRQ 121, rising edge) + AXI GPIO channel 2
 *
 * The HP ports are NOT cache coherent, so per run the CPU
 *   - FLUSHES A and B from its data cache before start
 *   - writes a POISON pattern into C and flushes it (so "never written" shows)
 *   - INVALIDATES C after done, then reads it
 * All ranges are whole 64-byte cache lines (5056 bytes), and nothing else lives
 * in those lines.
 *
 * Part 1, validation (Badr's 5-mode idea, consecutive runs without reset):
 *   HELLO (twice), RANDOM, SATURATE, IDENTITY, ZERO. Every run is checked bit
 *   for bit against a CPU reference that does exactly the hardware arithmetic
 *   (exact sum of the 16x16 products, + 1/2 LSB, floor(/256), saturate).
 *   HELLO is the data set of the simulation (sim/run_rtl_fx.py 'hello'): its
 *   checksum must equal the one the simulation produced (printed as SIM-MATCH).
 * Part 2, timing: N_TIMING_RUNS runs with RANDOM data; per run
 *   flush A+B | PL compute (start -> done interrupt) | invalidate C + read C,
 *   plus the CPU-only multiply of the same data, and (separately) the time the
 *   CPU needs to convert float <-> Q8.8, which real data would also need.
 *
 * Start is ONE toggle per run on purpose: toggle2pulse makes a pulse on EVERY
 * change of the GPIO level, so writing 0 and then 1 starts the PL at the 0
 * already (from the second run on) and the timer, started at the 1, misses the
 * first part of the run.
 *
 * Output: readable lines + "CSV,..." lines (see the end of this header).
 *   CSV,check,<run>,<mode>,<mismatches>,<poison>,<irq>,<pass>
 *   CSV,run,<run>,<flush_ns>,<compute_ns>,<readback_ns>,<total_ns>,<errors>,<polled>
 *   CSV,burst,<run>,<flush_ns>,<invalidate_ns>,<read_ns>
 *   CSV,cpu,<first_ns>,<best_ns>
 *   CSV,convert,<float_to_q88_A_B_ns>,<q88_to_float_C_ns>
 *   CSV,summary,<validation_passed>,<validation_runs>,<timing_passed>,<timing_runs>
 ******************************************************************************/

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include "platform.h"
#include "xil_printf.h"
#include "xparameters.h"
#include "xparameters_ps.h"
#include "xgpio.h"
#include "xscugic.h"
#include "xil_exception.h"
#include "xil_cache.h"
#include "xil_io.h"
#include "xstatus.h"
#include "sleep.h"
#include <xiltimer.h>
#include <xtimer_config.h>

/* ----------------------------------------------------------------------------
 * Configuration
 * ------------------------------------------------------------------------- */
#define N                 50
#define NN                (N * N)
#define FRAC              8                      /* Q8.8                           */
#define QMAX              32767
#define QMIN              (-32768)
#define N_TIMING_RUNS     10
#define N_CPU_REPEATS     5
#define TIMEOUT_US        1000000ULL             /* give up waiting after 1 s      */

/* must match A_BASE / B_BASE / C_BASE in the block design (final_rung9_bd.tcl) */
#ifndef TN_DDR_BASE
#define TN_DDR_BASE       0x800000000ULL         /* PS DDR high                    */
#endif
#define A_ADDR            (TN_DDR_BASE + 0x0000ULL)
#define B_ADDR            (TN_DDR_BASE + 0x5000ULL)
#define C_ADDR            (TN_DDR_BASE + 0xA000ULL)

#define MAT_BYTES         (NN * sizeof(int16_t))                     /* 5000 */
#define CACHE_LINE        64U
#define MAT_BYTES_ALIGN   (((MAT_BYTES + CACHE_LINE - 1U) / CACHE_LINE) * CACHE_LINE) /* 5056 */
#define POISON            ((int16_t)0xDEAD)

#define GPIO_ADDRESS      XPAR_AXI_GPIO_0_BASEADDR   /* as in Badr's validated app */
#define GPIO_START_CH     1                           /* output: start toggle      */
#define GPIO_DONE_CH      2                           /* input : done level        */
#define DONE_IRQ_ID       XPS_FPGA0_INT_ID            /* pl_ps_irq0[0] = 121       */

/* HELLO data set: checksum of C from the simulation (sim/run_rtl_fx.py 'hello',
 * tb_teranova_core and ladder step 9 all give these values) */
#define SIM_HELLO_SUM      764
#define SIM_HELLO_WSUM     0x999C1845u
#define SIM_HELLO_C0       32
#define SIM_HELLO_CLAST    15

typedef enum { MODE_HELLO, MODE_RANDOM, MODE_SATURATE, MODE_IDENTITY, MODE_ZERO } mode_t_;

/* ----------------------------------------------------------------------------
 * Globals
 * ------------------------------------------------------------------------- */
static XGpio   Gpio;
static XScuGic Intc;
static volatile int   irq_received = 0;
static volatile XTime irq_time     = 0;
static u32 start_level = 0;

static int16_t *const A = (int16_t *)(UINTPTR)A_ADDR;    /* shared with the PL */
static int16_t *const B = (int16_t *)(UINTPTR)B_ADDR;
static int16_t *const C = (int16_t *)(UINTPTR)C_ADDR;
static int16_t *C_ref;                                    /* heap */
static int16_t  C_hw[NN];

/* wait until all memory accesses are complete (dsb sy); the #else is only for
 * the off-board test build (sim/final/app_host_test) */
static inline void barrier(void) {
#if defined(__aarch64__)
    __asm__ volatile("dsb sy" ::: "memory");
#else
    __asm__ volatile("" ::: "memory");
#endif
}

/* ----------------------------------------------------------------------------
 * Timing helpers
 * ------------------------------------------------------------------------- */
static uint64_t ticks_to_ns(XTime t) { return ((uint64_t)t * 1000000000ULL) / COUNTS_PER_SECOND; }
static uint64_t ticks_to_us(XTime t) { return ((uint64_t)t * 1000000ULL) / COUNTS_PER_SECOND; }
static void print_us(uint64_t ns) {                       /* 1234567 -> "1234.57" */
    uint64_t r = (ns + 5) / 10;
    printf("%7llu.%02llu", (unsigned long long)(r / 100), (unsigned long long)(r % 100));
}

typedef struct { uint64_t min, max, sum; int n; } stat_t;
static void stat_add(stat_t *s, uint64_t v) {
    if (s->n == 0 || v < s->min) s->min = v;
    if (s->n == 0 || v > s->max) s->max = v;
    s->sum += v; s->n++;
}
static void stat_print(const char *name, const stat_t *s) {
    printf("%-36s", name);
    if (s->n == 0) { printf("   (no valid runs)\n"); return; }
    print_us(s->min); printf("  "); print_us(s->sum / (uint64_t)s->n); printf("  "); print_us(s->max);
    printf("\n");
}

/* ----------------------------------------------------------------------------
 * Interrupt (API calls as in Badr's hardware-validated app)
 * ------------------------------------------------------------------------- */
static void done_isr(void *ref) {
    (void)ref;
    XTime_GetTime((XTime *)&irq_time);
    irq_received = 1;
    XScuGic_Disable(&Intc, DONE_IRQ_ID);       /* one interrupt per run */
}

static int init_interrupts(void) {
    XScuGic_Config *cfg = XScuGic_LookupConfig(XPAR_SCUGIC_SINGLE_DEVICE_ID);
    if (cfg == NULL) return XST_FAILURE;
    if (XScuGic_CfgInitialize(&Intc, cfg, cfg->CpuBaseAddress) != XST_SUCCESS) return XST_FAILURE;
    Xil_ExceptionInit();
    Xil_ExceptionRegisterHandler(XIL_EXCEPTION_ID_INT,
                                 (Xil_ExceptionHandler)XScuGic_InterruptHandler, &Intc);
    if (XScuGic_Connect(&Intc, DONE_IRQ_ID, (Xil_ExceptionHandler)done_isr, NULL) != XST_SUCCESS)
        return XST_FAILURE;
    XScuGic_SetPriorityTriggerType(&Intc, DONE_IRQ_ID, 0xA0, 0x3);   /* rising edge */
    Xil_ExceptionEnable();
    return XST_SUCCESS;
}

/* ----------------------------------------------------------------------------
 * Data and the CPU reference
 * ------------------------------------------------------------------------- */
static uint64_t prng_next(uint64_t *s) {       /* xorshift64, reproducible */
    uint64_t x = *s; x ^= x << 13; x ^= x >> 7; x ^= x << 17; *s = x; return x;
}
/* uniform integer in [lo, hi] */
static int16_t rnd(uint64_t *s, int lo, int hi) {
    return (int16_t)(lo + (int)((prng_next(s) >> 16) % (uint64_t)(hi - lo + 1)));
}

static const char *mode_name(mode_t_ m) {
    switch (m) {
    case MODE_HELLO:    return "HELLO (simulation data)";
    case MODE_RANDOM:   return "RANDOM (-1 .. +1)";
    case MODE_SATURATE: return "SATURATE (-8 .. +8, ~40% saturate)";
    case MODE_IDENTITY: return "IDENTITY (A x I = A, full 16-bit A)";
    case MODE_ZERO:     return "ZERO (A = 0, C must be 0)";
    }
    return "?";
}

static void fill(mode_t_ m, uint64_t seed) {
    uint64_t s = seed ? seed : 0x1337CAFEULL;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            int k = i * N + j;
            switch (m) {
            case MODE_HELLO:    A[k] = (int16_t)(((k % 23) - 11) * 8);
                                B[k] = (int16_t)(((k % 19) - 9) * 12);           break;
            case MODE_RANDOM:   A[k] = rnd(&s, -256, 255);   B[k] = rnd(&s, -256, 255);   break;
            case MODE_SATURATE: A[k] = rnd(&s, -2048, 2047); B[k] = rnd(&s, -2048, 2047); break;
            case MODE_IDENTITY: A[k] = rnd(&s, QMIN, QMAX);  B[k] = (int16_t)(i == j ? 256 : 0); break;
            case MODE_ZERO:     A[k] = 0;                    B[k] = rnd(&s, -2048, 2047); break;
            }
        }
}

/* floor(x / 2^FRAC) for any sign (no reliance on >> of negative numbers) */
static int64_t floor_shift(int64_t x) {
    const int64_t d = (int64_t)1 << FRAC;
    return x >= 0 ? x / d : -((-x + d - 1) / d);
}

/* exactly the hardware arithmetic: exact sum, + 1/2 LSB, floor, saturate */
static int cpu_reference(const int16_t *a, const int16_t *b, int16_t *c) {
    int sat = 0;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            int64_t s = 0;
            for (int k = 0; k < N; k++) s += (int32_t)a[i * N + k] * (int32_t)b[k * N + j];
            int64_t v = floor_shift(s + ((int64_t)1 << (FRAC - 1)));
            if (v > QMAX)      { v = QMAX; sat++; }
            else if (v < QMIN) { v = QMIN; sat++; }
            c[i * N + j] = (int16_t)v;
        }
    return sat;
}

/* checksums of the HELLO result, to compare with the simulation */
static void checksum(const int16_t *c, int32_t *sum, uint32_t *wsum) {
    int32_t s = 0; uint32_t w = 0;
    for (int k = 0; k < NN; k++) { s += c[k]; w += (uint32_t)(k + 1) * (uint32_t)(uint16_t)c[k]; }
    *sum = s; *wsum = w;
}

/* The CPU can reach the three buffers and they are really in the DDR. */
static int check_buffers(void) {
    int16_t *buf[3] = {A, B, C};
    int bad = 0;
    for (int b = 0; b < 3; b++) {
        for (int k = 0; k < (int)(MAT_BYTES_ALIGN / 2); k++) buf[b][k] = (int16_t)(0x5A00 ^ (b << 12) ^ k);
        Xil_DCacheFlushRange((INTPTR)buf[b], MAT_BYTES_ALIGN);
        Xil_DCacheInvalidateRange((INTPTR)buf[b], MAT_BYTES_ALIGN);
        barrier();
        for (int k = 0; k < (int)(MAT_BYTES_ALIGN / 2); k++)
            if (buf[b][k] != (int16_t)(0x5A00 ^ (b << 12) ^ k)) bad++;
    }
    return bad;
}

/* ----------------------------------------------------------------------------
 * One run on the PL with the data that is in A and B now (CPU side, cached).
 * Returns the number of mismatches against C_ref (or -1 if done never came).
 * ------------------------------------------------------------------------- */
enum { PH_LOAD, PH_COMPUTE, PH_READBACK, PH_TOTAL, PH_COUNT };
typedef struct { uint64_t t_ns[PH_COUNT], part_ns[3]; int polled, poison, irq; } run_info_t;

static int pl_run(int run, run_info_t *ri) {
    XTime t0, t1, t2, t3, t4, t5, t6;
    memset(ri, 0, sizeof(*ri));

    /* C: poison, then push to the DDR and drop from the cache (not timed) */
    for (int k = 0; k < (int)(MAT_BYTES_ALIGN / 2); k++) C[k] = POISON;
    barrier();
    Xil_DCacheFlushRange((INTPTR)C, MAT_BYTES_ALIGN);
    barrier();

    /* 1. "load": push A and B from the cache to the DDR */
    XTime_GetTime(&t0);
    Xil_DCacheFlushRange((INTPTR)A, MAT_BYTES_ALIGN);
    Xil_DCacheFlushRange((INTPTR)B, MAT_BYTES_ALIGN);
    barrier();
    XTime_GetTime(&t1);

    /* 2. start: ONE toggle of the start GPIO. Enable the interrupt first and
     * give a stale pending edge (e.g. from a run before the GIC was set up)
     * 2 us to be taken; such an interrupt is thrown away. */
    irq_received = 0;
    XScuGic_Enable(&Intc, DONE_IRQ_ID);
    XTime w0, w1;
    XTime_GetTime(&w0);
    do { XTime_GetTime(&w1); } while (ticks_to_ns(w1 - w0) < 2000);
    if (irq_received) {
        printf("        (an old pending done interrupt was thrown away)\n");
        irq_received = 0;
        XScuGic_Enable(&Intc, DONE_IRQ_ID);
    }
    int seen_low = ((XGpio_DiscreteRead(&Gpio, GPIO_DONE_CH) & 1u) == 0);
    start_level ^= 1u;
    barrier();
    XTime_GetTime(&t2);
    XGpio_DiscreteWrite(&Gpio, GPIO_START_CH, start_level);

    /* 3. wait for done: interrupt (exact) and GPIO poll (cross-check) */
    XTime now, t_poll = 0;
    do {
        XTime_GetTime(&now);
        if (!t_poll) {
            u32 d = XGpio_DiscreteRead(&Gpio, GPIO_DONE_CH) & 1u;
            if (!d)            seen_low = 1;
            else if (seen_low) t_poll = now;
        }
        if (t_poll && ticks_to_us(now - t_poll) > 100) break;
    } while (!irq_received && ticks_to_us(now - t2) < TIMEOUT_US);

    if (irq_received) {
        t3 = irq_time; ri->irq = 1;
    } else if (t_poll) {
        t3 = t_poll; ri->polled = 1;
    } else {
        u32 done_level = XGpio_DiscreteRead(&Gpio, GPIO_DONE_CH) & 1u;
        printf("Run %2d: no done after %llu us (no interrupt, no rise on GPIO2), done = %u\n", run,
               (unsigned long long)ticks_to_us(now - t2), (unsigned)done_level);
        XScuGic_Disable(&Intc, DONE_IRQ_ID);
        if (!done_level) return -1;
        printf("        done is high but its rise was not seen; checking C, compute time not valid.\n");
        t3 = now; ri->polled = 2;
    }

    /* 4. read-back: drop C from the cache, then read it from the DDR */
    barrier();
    XTime_GetTime(&t4);
    Xil_DCacheInvalidateRange((INTPTR)C, MAT_BYTES_ALIGN);
    barrier();
    XTime_GetTime(&t5);
    for (int k = 0; k < NN; k++) C_hw[k] = C[k];
    XTime_GetTime(&t6);

    int errors = 0;
    for (int k = 0; k < NN; k++) {
        if (C_hw[k] != C_ref[k]) {
            if (C_hw[k] == POISON) ri->poison++;
            if (errors < 5)
                printf("        mismatch C[%d][%d]: got %d expected %d%s\n", k / N, k % N,
                       C_hw[k], C_ref[k], C_hw[k] == POISON ? " (never written)" : "");
            errors++;
        }
    }
    /* the 28 bytes after C in the last cache line must still hold the poison
     * (the PL's last beat covers 8 of them with byte strobes off) */
    for (int k = NN; k < (int)(MAT_BYTES_ALIGN / 2); k++)
        if (C[k] != POISON) {
            if (errors < 5) printf("        bytes after C were overwritten (index %d = %d)\n", k, C[k]);
            errors++;
        }

    ri->part_ns[0] = ticks_to_ns(t1 - t0);
    ri->part_ns[1] = ticks_to_ns(t5 - t4);
    ri->part_ns[2] = ticks_to_ns(t6 - t5);
    ri->t_ns[PH_LOAD]     = ri->part_ns[0];
    ri->t_ns[PH_COMPUTE]  = ticks_to_ns(t3 - t2);
    ri->t_ns[PH_READBACK] = ri->part_ns[1] + ri->part_ns[2];
    ri->t_ns[PH_TOTAL]    = ri->t_ns[PH_LOAD] + ri->t_ns[PH_COMPUTE] + ri->t_ns[PH_READBACK];
    if (t_poll && ri->irq)
        printf("        (GPIO poll saw done %lld ns %s the interrupt)\n",
               (long long)(t_poll > t3 ? ticks_to_ns(t_poll - t3) : ticks_to_ns(t3 - t_poll)),
               t_poll > t3 ? "after" : "before");
    return errors;
}

/* ------------------------------------------------------------------------- */
int main(void) {
    init_platform();
    printf("\n==============================================================\n");
    printf(" TeraNova-FPGA final branch (rung 9): 50x50 Q8.8 on the PL\n");
#if defined(__OPTIMIZE__)
    printf(" Build: optimised\n");
#else
    printf(" Build: NOT optimised (-O0)\n");
#endif
    printf(" Timer: %llu ticks per second\n", (unsigned long long)COUNTS_PER_SECOND);
    printf(" Buffers (PS DDR): A 0x%llx  B 0x%llx  C 0x%llx  (%u bytes, %u with cache lines)\n",
           (unsigned long long)A_ADDR, (unsigned long long)B_ADDR, (unsigned long long)C_ADDR,
           (unsigned)MAT_BYTES, (unsigned)MAT_BYTES_ALIGN);
    printf(" Simulation: PL 1402 cycles = 14.0 us at 100 MHz (baseline 101186 = 1011.9 us)\n");
    printf("==============================================================\n");

    if (XGpio_Initialize(&Gpio, GPIO_ADDRESS) != XST_SUCCESS) {
        printf("FATAL: AXI GPIO init failed\n"); cleanup_platform(); return XST_FAILURE;
    }
    XGpio_SetDataDirection(&Gpio, GPIO_START_CH, 0x0);   /* output */
    XGpio_SetDataDirection(&Gpio, GPIO_DONE_CH, 0x1);    /* input  */
    /* Known start level 0. If an earlier program left it at 1, this write is a
     * toggle and starts one PL run; it is over long before the 1 ms wait ends,
     * and the buffers are filled only afterwards. */
    XGpio_DiscreteWrite(&Gpio, GPIO_START_CH, 0);
    start_level = 0;
    usleep(1000);

    int bad = check_buffers();
    if (bad) {
        printf("FATAL: buffer check failed (%d values wrong) - is the PS DDR high mapped?\n", bad);
        cleanup_platform(); return XST_FAILURE;
    }
    printf("Buffer check: CPU can write, flush, invalidate and read A, B and C (ok)\n");

    if (init_interrupts() != XST_SUCCESS) {
        printf("FATAL: interrupt init failed\n"); cleanup_platform(); return XST_FAILURE;
    }
    printf("GIC: IRQ %d, rising edge\n", DONE_IRQ_ID);

    C_ref = (int16_t *)malloc(MAT_BYTES);
    float *Af = (float *)malloc(NN * sizeof(float));
    float *Bf = (float *)malloc(NN * sizeof(float));
    float *Cf = (float *)malloc(NN * sizeof(float));
    int16_t *cpu_c = (int16_t *)malloc(MAT_BYTES);
    if (!C_ref || !Af || !Bf || !Cf || !cpu_c) {
        printf("FATAL: malloc failed\n"); cleanup_platform(); return XST_FAILURE;
    }

    /* ---------------- Part 1: validation, consecutive runs, no reset ---------- */
    const mode_t_ modes[] = {MODE_HELLO, MODE_HELLO, MODE_RANDOM, MODE_SATURATE, MODE_IDENTITY, MODE_ZERO};
    const uint64_t seeds[] = {0, 0, 101, 202, 303, 404};
    const int n_val = (int)(sizeof(modes) / sizeof(modes[0]));
    int val_pass = 0, sim_match = -1;
    printf("\n--- Part 1: validation (%d consecutive runs without reset) ---\n", n_val);
    for (int r = 0; r < n_val; r++) {
        run_info_t ri;
        fill(modes[r], seeds[r]);
        int nsat = cpu_reference(A, B, C_ref);
        printf("Run %d: %s, %d of 2500 results saturate\n", r + 1, mode_name(modes[r]), nsat);
        int e = pl_run(r + 1, &ri);
        int ok = (e == 0) && ri.irq;
        if (modes[r] == MODE_HELLO && e == 0) {
            int32_t s; uint32_t w;
            checksum(C_hw, &s, &w);
            int m = (s == SIM_HELLO_SUM && w == SIM_HELLO_WSUM &&
                     C_hw[0] == SIM_HELLO_C0 && C_hw[NN - 1] == SIM_HELLO_CLAST);
            printf("        checksum %ld / 0x%08lx, C[0][0] = %d, C[49][49] = %d -> SIM-MATCH: %s\n",
                   (long)s, (unsigned long)w, C_hw[0], C_hw[NN - 1], m ? "YES" : "NO");
            if (sim_match != 0) sim_match = m;
            ok = ok && m;
        }
        printf("        compute "); print_us(ri.t_ns[PH_COMPUTE]);
        printf(" us%s | mismatches %d (never written %d) | IRQ %s -> %s\n",
               ri.polled == 1 ? " (GPIO)" : ri.polled == 2 ? " (n/a)" : "",
               e < 0 ? NN : e, ri.poison, ri.irq ? "yes" : "NO", ok ? "PASS" : "FAIL");
        printf("CSV,check,%d,%d,%d,%d,%d,%d\n", r + 1, (int)modes[r], e < 0 ? NN : e, ri.poison, ri.irq, ok);
        val_pass += ok;
    }

    /* ---------------- Part 2: timing --------------------------------------------- */
    printf("\n--- Part 2: timing, %d runs with RANDOM data (times in us) ---\n", N_TIMING_RUNS);
    fill(MODE_RANDOM, 4242);
    cpu_reference(A, B, C_ref);

    /* CPU-only multiply of the same data (same arithmetic, results in cpu_c) */
    stat_t cpu = {0};
    uint64_t cpu_first = 0;
    for (int r = 0; r < N_CPU_REPEATS; r++) {
        XTime c0, c1;
        XTime_GetTime(&c0);
        cpu_reference(A, B, cpu_c);
        XTime_GetTime(&c1);
        uint64_t ns = ticks_to_ns(c1 - c0);
        if (r == 0) cpu_first = ns;
        stat_add(&cpu, ns);
    }

    /* what real (float) data would cost extra on the CPU: float -> Q8.8 for A, B
     * and Q8.8 -> float for C (not part of the PL check, measured once) */
    for (int k = 0; k < NN; k++) { Af[k] = A[k] / 256.0f; Bf[k] = B[k] / 256.0f; }
    XTime v0, v1, v2;
    XTime_GetTime(&v0);
    for (int k = 0; k < NN; k++) {
        float a = Af[k] * 256.0f, b = Bf[k] * 256.0f;
        int32_t qa = (int32_t)(a >= 0 ? a + 0.5f : a - 0.5f), qb = (int32_t)(b >= 0 ? b + 0.5f : b - 0.5f);
        A[k] = (int16_t)(qa > QMAX ? QMAX : qa < QMIN ? QMIN : qa);
        B[k] = (int16_t)(qb > QMAX ? QMAX : qb < QMIN ? QMIN : qb);
    }
    XTime_GetTime(&v1);
    for (int k = 0; k < NN; k++) Cf[k] = C_ref[k] * (1.0f / 256.0f);
    XTime_GetTime(&v2);
    uint64_t conv_in = ticks_to_ns(v1 - v0), conv_out = ticks_to_ns(v2 - v1);
    volatile float sink = Cf[NN - 1]; (void)sink;

    /* keep a copy: before every timed run the CPU writes A and B again (not
     * timed), so the flush always has dirty lines, like freshly produced data */
    int16_t *A_src = (int16_t *)malloc(MAT_BYTES), *B_src = (int16_t *)malloc(MAT_BYTES);
    if (!A_src || !B_src) { printf("FATAL: malloc failed\n"); cleanup_platform(); return XST_FAILURE; }
    memcpy(A_src, A, MAT_BYTES); memcpy(B_src, B, MAT_BYTES);

    stat_t st[PH_COUNT] = {{0}}, sp[3] = {{0}};
    int tim_pass = 0;
    for (int r = 1; r <= N_TIMING_RUNS; r++) {
        run_info_t ri;
        memcpy(A, A_src, MAT_BYTES); memcpy(B, B_src, MAT_BYTES);
        int e = pl_run(r, &ri);
        int ok = (e == 0);
        printf("Run %2d: flush ", r);     print_us(ri.t_ns[PH_LOAD]);
        printf("  compute ");             print_us(ri.t_ns[PH_COMPUTE]);
        printf("%s", ri.polled == 1 ? " (GPIO)" : ri.polled == 2 ? " (n/a) " : "");
        printf("  inval+read ");          print_us(ri.t_ns[PH_READBACK]);
        printf("  total ");               print_us(ri.t_ns[PH_TOTAL]);
        printf("  %s\n", ok ? "PASSED" : "FAILED");
        printf("CSV,run,%d,%llu,%llu,%llu,%llu,%d,%d\n", r,
               (unsigned long long)ri.t_ns[PH_LOAD], (unsigned long long)ri.t_ns[PH_COMPUTE],
               (unsigned long long)ri.t_ns[PH_READBACK], (unsigned long long)ri.t_ns[PH_TOTAL],
               e < 0 ? NN : e, ri.polled);
        printf("CSV,burst,%d,%llu,%llu,%llu\n", r, (unsigned long long)ri.part_ns[0],
               (unsigned long long)ri.part_ns[1], (unsigned long long)ri.part_ns[2]);
        if (!ok) continue;
        tim_pass++;
        stat_add(&st[PH_LOAD], ri.t_ns[PH_LOAD]);
        stat_add(&st[PH_READBACK], ri.t_ns[PH_READBACK]);
        for (int p = 0; p < 3; p++) stat_add(&sp[p], ri.part_ns[p]);
        if (ri.polled != 2) {
            stat_add(&st[PH_COMPUTE], ri.t_ns[PH_COMPUTE]);
            stat_add(&st[PH_TOTAL], ri.t_ns[PH_TOTAL]);
        }
    }

    printf("\n--- Summary over passing runs (us) ---\n");
    printf("%-36s%10s  %10s  %10s\n", "", "min", "avg", "max");
    stat_print("Cache flush A+B (2 x 5 KB)",        &st[PH_LOAD]);
    stat_print("PL compute (start -> done IRQ)",    &st[PH_COMPUTE]);
    stat_print("Invalidate C + read C",             &st[PH_READBACK]);
    stat_print("  of which invalidate (5 KB)",      &sp[1]);
    stat_print("  of which read (2500 x 16 bit)",   &sp[2]);
    stat_print("Accelerator end-to-end",            &st[PH_TOTAL]);
    stat_print("CPU-only multiply (same Q8.8 data)", &cpu);
    printf("%-36s", "CPU float -> Q8.8 (A and B)");  print_us(conv_in);  printf("\n");
    printf("%-36s", "CPU Q8.8 -> float (C)");        print_us(conv_out); printf("\n");
    printf("CSV,cpu,%llu,%llu\n", (unsigned long long)cpu_first, (unsigned long long)cpu.min);
    printf("CSV,convert,%llu,%llu\n", (unsigned long long)conv_in, (unsigned long long)conv_out);
    if (st[PH_COMPUTE].n > 0) {
        uint64_t pl_avg = st[PH_COMPUTE].sum / (uint64_t)st[PH_COMPUTE].n;
        uint64_t f10 = (10118600ULL + pl_avg / 2) / pl_avg;     /* 1011.86 us / avg, x10 */
        printf("PL compute, average                 : "); print_us(pl_avg);
        printf(" us   (simulation: 14.02 us at L = 20)\n");
        printf("Simulated baseline PL time / this   : %llu.%llu x   (1011.86 us; compare with the\n",
               (unsigned long long)(f10 / 10), (unsigned long long)(f10 % 10));
        printf("                                      MEASURED baseline for the real factor)\n");
    }

    printf("\nValidation runs passed: %d of %d | HELLO matches the simulation: %s\n",
           val_pass, n_val, sim_match == 1 ? "YES" : "NO");
    printf("Timing runs passed    : %d of %d\n", tim_pass, N_TIMING_RUNS);
    printf("CSV,summary,%d,%d,%d,%d\n", val_pass, n_val, tim_pass, N_TIMING_RUNS);
    int all_ok = (val_pass == n_val) && (tim_pass == N_TIMING_RUNS) && (sim_match == 1);
    printf("\n*** OVERALL: %s ***\n", all_ok ? "PASS" : "FAIL");

    free(C_ref); free(Af); free(Bf); free(Cf); free(cpu_c); free(A_src); free(B_src);
    cleanup_platform();
    return all_ok ? XST_SUCCESS : XST_FAILURE;
}
