/******************************************************************************
 * TeraNova-FPGA  --  BOARD STEPS (branch teranova-steps): 50x50 matrix
 * multiplication on the PL, A/B/C in the PS DDR, on the ZCU102.
 *
 * ONE app for every board step. The step is set in tn_step.h (TN_STEP, changed
 * by every step commit; it must match hdl/core/STEP of the same commit, so
 * rebuild the app after every checkout). The first lines of the output show it.
 *   steps 4..8 : A, B, C are uint64_t, C = A x B modulo 2^64 (as the 64-bit
 *                integer data path of the ladder rungs 4..8)
 *   step 9     : A, B, C are int16_t signed Q8.8 (value = raw / 256); every
 *                result is rounded to nearest (ties up) and saturated to 16 bits
 *
 * Hardware (the same block design in every step, scripts/steps_bd.tcl):
 *   - A, B, C in the PS DDR high (not used by the linker script), 50x50, row major
 *         A 0x8_0000_0000   B 0x8_0000_5000   C 0x8_0000_A000
 *     (20000 bytes each in steps 4..8, 5000 bytes in step 9)
 *   - the PL reads A and B itself, in bursts (steps 4..7: both through
 *     S_AXI_HP0; steps 8, 9: A through HP0 and B through HP1 at the same time)
 *     and writes C through HP0
 *   - start = one toggle of AXI GPIO channel 1 (toggle2pulse makes the pulse),
 *     done  = pl_ps_irq0 (IRQ 121, rising edge) + AXI GPIO channel 2
 *
 * The HP ports are NOT cache coherent, so per run the CPU
 *   - FLUSHES A and B from its data cache before start
 *   - writes a POISON pattern into C and flushes it (so "never written" shows)
 *   - INVALIDATES C after done, then reads it
 * All ranges are whole 64-byte cache lines, and nothing else lives in them.
 *
 * Part 1, validation (Badr's 5-mode idea, consecutive runs without reset):
 *   steps 4..8: HELLO (twice), RANDOM, IDENTITY, ZERO, ONES
 *   step 9    : HELLO (twice), RANDOM, SATURATE, IDENTITY, ZERO
 *   Every run is checked bit for bit against a CPU reference that does exactly
 *   the hardware arithmetic. HELLO is the data set of the simulation: its
 *   checksum must equal the one the simulation produced (printed as SIM-MATCH).
 * Part 2, timing: N_TIMING_RUNS runs with RANDOM data; per run
 *   flush A+B | PL compute (start -> done interrupt) | invalidate C + read C,
 *   plus the CPU-only multiply of the same data (step 9: and the time the CPU
 *   needs to convert float <-> Q8.8, which real data would also need).
 *
 * Start is ONE toggle per run on purpose: toggle2pulse makes a pulse on EVERY
 * change of the GPIO level, so writing 0 and then 1 starts the PL at the 0
 * already (from the second run on) and the timer, started at the 1, misses the
 * first part of the run.
 *
 * Output: readable lines + "CSV,..." lines:
 *   CSV,step,<step>
 *   CSV,check,<run>,<mode>,<mismatches>,<poison>,<irq>,<pass>
 *   CSV,run,<run>,<flush_ns>,<compute_ns>,<readback_ns>,<total_ns>,<errors>,<polled>
 *   CSV,burst,<run>,<flush_ns>,<invalidate_ns>,<read_ns>
 *   CSV,cpu,<first_ns>,<best_ns>
 *   CSV,convert,<float_to_q88_A_B_ns>,<q88_to_float_C_ns>          (step 9)
 *   CSV,summary,<step>,<validation_passed>,<validation_runs>,<timing_passed>,<timing_runs>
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
#include "tn_step.h"                             /* TN_STEP                        */

#if !defined(TN_STEP) || TN_STEP < 4 || TN_STEP > 9
#error "tn_step.h must define TN_STEP as 4..9"
#endif
#define FIXED             (TN_STEP >= 9)         /* Q8.8 from step 9 on            */

/* ----------------------------------------------------------------------------
 * Configuration
 * ------------------------------------------------------------------------- */
#define N                 50
#define NN                (N * N)
#define FRAC              8                      /* Q8.8 (step 9)                  */
#define QMAX              32767
#define QMIN              (-32768)
#define N_TIMING_RUNS     10
#define N_CPU_REPEATS     5
#define TIMEOUT_US        1000000ULL             /* give up waiting after 1 s      */

/* must match A_BASE / B_BASE / C_BASE in the block design (steps_bd.tcl) */
#ifndef TN_DDR_BASE
#define TN_DDR_BASE       0x800000000ULL         /* PS DDR high                    */
#endif
#define A_ADDR            (TN_DDR_BASE + 0x0000ULL)
#define B_ADDR            (TN_DDR_BASE + 0x5000ULL)
#define C_ADDR            (TN_DDR_BASE + 0xA000ULL)

#if FIXED
typedef int16_t elem_t;
#define POISON            ((int16_t)0xDEAD)
#else
typedef uint64_t elem_t;
#define POISON            0xDEADDEADDEADDEADULL
#endif
#define MAT_BYTES         (NN * sizeof(elem_t))                      /* 5000 / 20000 */
#define CACHE_LINE        64U
#define MAT_BYTES_ALIGN   (((MAT_BYTES + CACHE_LINE - 1U) / CACHE_LINE) * CACHE_LINE) /* 5056 / 20032 */
#define MAT_ELEMS_ALIGN   ((int)(MAT_BYTES_ALIGN / sizeof(elem_t)))

#define GPIO_ADDRESS      XPAR_AXI_GPIO_0_BASEADDR   /* as in Badr's validated app */
#define GPIO_START_CH     1                           /* output: start toggle      */
#define GPIO_DONE_CH      2                           /* input : done level        */
#define DONE_IRQ_ID       XPS_FPGA0_INT_ID            /* pl_ps_irq0[0] = 121       */

/* PL cycles of this step in the simulation of the board top (sim/board_steps,
 * GHDL, 100 MHz, memory latency 20 and 100 cycles), and of the baseline */
static const struct { int step; const char *name; unsigned cyc20, cyc100; } SIM_STEPS[] = {
    {4, "burst data path",             9777, 17857},
    {5, "writer v3: no wait per tile",  8577,  8737},
    {6, "pipelined compute",           5363,  6101},
    {7, "writer v4: 128-bit beats",    3925,  4420},
    {8, "parallel load of A and B",    2675,  3170},
    {9, "fixed point Q8.8",            1402,  1562},
};
#define SIM_BASELINE_CYC  101186U                     /* rung 0, 1011.86 us        */

/* HELLO data set: checksum of C from the simulation (same data as
 * sim/board_steps/run_board_step.py 'hello') */
#if FIXED
#define SIM_HELLO_SUM      764LL
#define SIM_HELLO_WSUM     0x999C1845ULL
#define SIM_HELLO_C0       32LL
#define SIM_HELLO_CLAST    15LL
#else
#define SIM_HELLO_SUM      0x0000002DD9BE4EFAULL
#define SIM_HELLO_WSUM     0x00012A12A8F5989AULL
#define SIM_HELLO_C0       2085050ULL
#define SIM_HELLO_CLAST    158457525ULL
#endif

typedef enum { MODE_HELLO, MODE_RANDOM, MODE_SATURATE, MODE_IDENTITY, MODE_ZERO, MODE_ONES } mode_t_;

/* ----------------------------------------------------------------------------
 * Globals
 * ------------------------------------------------------------------------- */
static XGpio   Gpio;
static XScuGic Intc;
static volatile int   irq_received = 0;
static volatile XTime irq_time     = 0;
static u32 start_level = 0;

static elem_t *const A = (elem_t *)(UINTPTR)A_ADDR;      /* shared with the PL */
static elem_t *const B = (elem_t *)(UINTPTR)B_ADDR;
static elem_t *const C = (elem_t *)(UINTPTR)C_ADDR;
static elem_t *C_ref;                                     /* heap */
static elem_t  C_hw[NN];

/* wait until all memory accesses are complete (dsb sy); the #else is only for
 * the off-board test build (sim/board_steps/app_host_test) */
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
#if FIXED
/* uniform integer in [lo, hi] */
static int16_t rnd(uint64_t *s, int lo, int hi) {
    return (int16_t)(lo + (int)((prng_next(s) >> 16) % (uint64_t)(hi - lo + 1)));
}
#endif

static const char *mode_name(mode_t_ m) {
    switch (m) {
#if FIXED
    case MODE_HELLO:    return "HELLO (simulation data)";
    case MODE_RANDOM:   return "RANDOM (-1 .. +1)";
    case MODE_SATURATE: return "SATURATE (-8 .. +8, ~40% saturate)";
    case MODE_IDENTITY: return "IDENTITY (A x I = A, full 16-bit A)";
    case MODE_ZERO:     return "ZERO (A = 0, C must be 0)";
#else
    case MODE_HELLO:    return "HELLO (simulation data: A = 1.., B = 2..)";
    case MODE_RANDOM:   return "RANDOM (full 64-bit values)";
    case MODE_IDENTITY: return "IDENTITY (A x I = A, full 64-bit A)";
    case MODE_ZERO:     return "ZERO (A = 0, C must be 0)";
    case MODE_ONES:     return "ONES (all bits 1: every product wraps, C = 50)";
#endif
    default:            return "?";
    }
}

static void fill(mode_t_ m, uint64_t seed) {
    uint64_t s = seed ? seed : 0x1337CAFEULL;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            int k = i * N + j;
#if FIXED
            switch (m) {
            case MODE_HELLO:    A[k] = (int16_t)(((k % 23) - 11) * 8);
                                B[k] = (int16_t)(((k % 19) - 9) * 12);           break;
            case MODE_RANDOM:   A[k] = rnd(&s, -256, 255);   B[k] = rnd(&s, -256, 255);   break;
            case MODE_SATURATE: A[k] = rnd(&s, -2048, 2047); B[k] = rnd(&s, -2048, 2047); break;
            case MODE_IDENTITY: A[k] = rnd(&s, QMIN, QMAX);  B[k] = (int16_t)(i == j ? 256 : 0); break;
            case MODE_ZERO:     A[k] = 0;                    B[k] = rnd(&s, -2048, 2047); break;
            default:            A[k] = 0;                    B[k] = 0;                    break;
            }
#else
            switch (m) {
            case MODE_HELLO:    A[k] = (uint64_t)k + 1;      B[k] = (uint64_t)k + 2;      break;
            case MODE_RANDOM:   A[k] = prng_next(&s);        B[k] = prng_next(&s);        break;
            case MODE_IDENTITY: A[k] = prng_next(&s);        B[k] = (i == j) ? 1u : 0u;   break;
            case MODE_ZERO:     A[k] = 0;                    B[k] = prng_next(&s);        break;
            case MODE_ONES:     A[k] = ~0ULL;                B[k] = ~0ULL;                break;
            default:            A[k] = 0;                    B[k] = 0;                    break;
            }
#endif
        }
}

#if FIXED
/* floor(x / 2^FRAC) for any sign (no reliance on >> of negative numbers) */
static int64_t floor_shift(int64_t x) {
    const int64_t d = (int64_t)1 << FRAC;
    return x >= 0 ? x / d : -((-x + d - 1) / d);
}
#endif

/* exactly the hardware arithmetic; returns the number of saturated results */
static int cpu_reference(const elem_t *a, const elem_t *b, elem_t *c) {
    int sat = 0;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
#if FIXED
            /* exact sum, + 1/2 LSB, floor, saturate */
            int64_t s = 0;
            for (int k = 0; k < N; k++) s += (int32_t)a[i * N + k] * (int32_t)b[k * N + j];
            int64_t v = floor_shift(s + ((int64_t)1 << (FRAC - 1)));
            if (v > QMAX)      { v = QMAX; sat++; }
            else if (v < QMIN) { v = QMIN; sat++; }
            c[i * N + j] = (int16_t)v;
#else
            /* sum of the products modulo 2^64 (uint64_t wraps exactly like the PL) */
            uint64_t s = 0;
            for (int k = 0; k < N; k++) s += a[i * N + k] * b[k * N + j];
            c[i * N + j] = s;
#endif
        }
    return sat;
}

/* checksums of the HELLO result, to compare with the simulation */
static void checksum(const elem_t *c, long long *sum, unsigned long long *wsum) {
#if FIXED
    int32_t s = 0; uint32_t w = 0;
    for (int k = 0; k < NN; k++) { s += c[k]; w += (uint32_t)(k + 1) * (uint32_t)(uint16_t)c[k]; }
    *sum = s; *wsum = w;
#else
    uint64_t s = 0, w = 0;
    for (int k = 0; k < NN; k++) { s += c[k]; w += (uint64_t)(k + 1) * c[k]; }
    *sum = (long long)s; *wsum = w;
#endif
}

/* The CPU can reach the three buffers and they are really in the DDR. */
static int check_buffers(void) {
    elem_t *buf[3] = {A, B, C};
    int bad = 0;
    for (int b = 0; b < 3; b++) {
        for (int k = 0; k < MAT_ELEMS_ALIGN; k++) buf[b][k] = (elem_t)(0x5A00 ^ (b << 12) ^ k);
        Xil_DCacheFlushRange((INTPTR)buf[b], MAT_BYTES_ALIGN);
        Xil_DCacheInvalidateRange((INTPTR)buf[b], MAT_BYTES_ALIGN);
        barrier();
        for (int k = 0; k < MAT_ELEMS_ALIGN; k++)
            if (buf[b][k] != (elem_t)(0x5A00 ^ (b << 12) ^ k)) bad++;
    }
    return bad;
}

static void print_val(elem_t v) {
#if FIXED
    printf("%d", (int)v);
#else
    printf("0x%016llx", (unsigned long long)v);
#endif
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
    for (int k = 0; k < MAT_ELEMS_ALIGN; k++) C[k] = POISON;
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
            if (errors < 5) {
                printf("        mismatch C[%d][%d]: got ", k / N, k % N); print_val(C_hw[k]);
                printf(" expected "); print_val(C_ref[k]);
                printf("%s\n", C_hw[k] == POISON ? " (never written)" : "");
            }
            errors++;
        }
    }
    /* the bytes after C in its last cache line must still hold the poison
     * (the PL must not write past C) */
    for (int k = NN; k < MAT_ELEMS_ALIGN; k++)
        if (C[k] != POISON) {
            if (errors < 5) { printf("        bytes after C were overwritten (index %d = ", k); print_val(C[k]); printf(")\n"); }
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
    int si = 0;
    while (SIM_STEPS[si].step != TN_STEP) si++;
    const unsigned sim20 = SIM_STEPS[si].cyc20, sim100 = SIM_STEPS[si].cyc100;

    printf("\n==============================================================\n");
    printf(" TeraNova-FPGA board STEP %d: %s\n", TN_STEP, SIM_STEPS[si].name);
#if FIXED
    printf(" 50x50 signed Q8.8 on the PL (branch teranova-steps)\n");
#else
    printf(" 50x50 64-bit integers on the PL, C = A x B mod 2^64 (branch teranova-steps)\n");
#endif
#if defined(__OPTIMIZE__)
    printf(" Build: optimised\n");
#else
    printf(" Build: NOT optimised (-O0)\n");
#endif
    printf(" Timer: %llu ticks per second\n", (unsigned long long)COUNTS_PER_SECOND);
    printf(" Buffers (PS DDR): A 0x%llx  B 0x%llx  C 0x%llx  (%u bytes, %u with cache lines)\n",
           (unsigned long long)A_ADDR, (unsigned long long)B_ADDR, (unsigned long long)C_ADDR,
           (unsigned)MAT_BYTES, (unsigned)MAT_BYTES_ALIGN);
    printf(" Simulation of this step: PL %u cycles = %u.%02u us at 100 MHz (memory latency 20),\n",
           sim20, sim20 / 100, sim20 % 100);
    printf("                          %u cycles = %u.%02u us at latency 100. Baseline %u = 1011.86 us\n",
           sim100, sim100 / 100, sim100 % 100, SIM_BASELINE_CYC);
    printf("==============================================================\n");
    printf("CSV,step,%d\n", TN_STEP);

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

    C_ref = (elem_t *)malloc(MAT_BYTES);
    elem_t *cpu_c = (elem_t *)malloc(MAT_BYTES);
#if FIXED
    float *Af = (float *)malloc(NN * sizeof(float));
    float *Bf = (float *)malloc(NN * sizeof(float));
    float *Cf = (float *)malloc(NN * sizeof(float));
    if (!Af || !Bf || !Cf) { printf("FATAL: malloc failed\n"); cleanup_platform(); return XST_FAILURE; }
#endif
    if (!C_ref || !cpu_c) {
        printf("FATAL: malloc failed\n"); cleanup_platform(); return XST_FAILURE;
    }

    /* ---------------- Part 1: validation, consecutive runs, no reset ---------- */
#if FIXED
    const mode_t_ modes[] = {MODE_HELLO, MODE_HELLO, MODE_RANDOM, MODE_SATURATE, MODE_IDENTITY, MODE_ZERO};
#else
    const mode_t_ modes[] = {MODE_HELLO, MODE_HELLO, MODE_RANDOM, MODE_IDENTITY, MODE_ZERO, MODE_ONES};
#endif
    const uint64_t seeds[] = {0, 0, 101, 202, 303, 404};
    const int n_val = (int)(sizeof(modes) / sizeof(modes[0]));
    int val_pass = 0, sim_match = -1;
    printf("\n--- Part 1: validation (%d consecutive runs without reset) ---\n", n_val);
    for (int r = 0; r < n_val; r++) {
        run_info_t ri;
        fill(modes[r], seeds[r]);
        int nsat = cpu_reference(A, B, C_ref);
#if FIXED
        printf("Run %d: %s, %d of 2500 results saturate\n", r + 1, mode_name(modes[r]), nsat);
#else
        (void)nsat;
        printf("Run %d: %s\n", r + 1, mode_name(modes[r]));
#endif
        int e = pl_run(r + 1, &ri);
        int ok = (e == 0) && ri.irq;
        if (modes[r] == MODE_HELLO && e == 0) {
            long long s; unsigned long long w;
            checksum(C_hw, &s, &w);
            int m = (s == (long long)SIM_HELLO_SUM && w == (unsigned long long)SIM_HELLO_WSUM &&
                     C_hw[0] == (elem_t)SIM_HELLO_C0 && C_hw[NN - 1] == (elem_t)SIM_HELLO_CLAST);
            printf("        checksum 0x%llx / 0x%llx, C[0][0] = ", (unsigned long long)s, w);
            print_val(C_hw[0]); printf(", C[49][49] = "); print_val(C_hw[NN - 1]);
            printf(" -> SIM-MATCH: %s\n", m ? "YES" : "NO");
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

#if FIXED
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
#endif

    /* keep a copy: before every timed run the CPU writes A and B again (not
     * timed), so the flush always has dirty lines, like freshly produced data */
    elem_t *A_src = (elem_t *)malloc(MAT_BYTES), *B_src = (elem_t *)malloc(MAT_BYTES);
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

    printf("\n--- Summary over passing runs (us), board step %d ---\n", TN_STEP);
    printf("%-36s%10s  %10s  %10s\n", "", "min", "avg", "max");
#if FIXED
    stat_print("Cache flush A+B (2 x 5 KB)",        &st[PH_LOAD]);
#else
    stat_print("Cache flush A+B (2 x 20 KB)",       &st[PH_LOAD]);
#endif
    stat_print("PL compute (start -> done IRQ)",    &st[PH_COMPUTE]);
    stat_print("Invalidate C + read C",             &st[PH_READBACK]);
    stat_print("  of which invalidate",             &sp[1]);
    stat_print("  of which read (2500 values)",     &sp[2]);
    stat_print("Accelerator end-to-end",            &st[PH_TOTAL]);
    stat_print("CPU-only multiply (same data)",     &cpu);
    printf("CSV,cpu,%llu,%llu\n", (unsigned long long)cpu_first, (unsigned long long)cpu.min);
#if FIXED
    printf("%-36s", "CPU float -> Q8.8 (A and B)");  print_us(conv_in);  printf("\n");
    printf("%-36s", "CPU Q8.8 -> float (C)");        print_us(conv_out); printf("\n");
    printf("CSV,convert,%llu,%llu\n", (unsigned long long)conv_in, (unsigned long long)conv_out);
#endif
    if (st[PH_COMPUTE].n > 0) {
        uint64_t pl_avg = st[PH_COMPUTE].sum / (uint64_t)st[PH_COMPUTE].n;
        uint64_t f10 = (10118600ULL + pl_avg / 2) / pl_avg;     /* 1011.86 us / avg, x10 */
        printf("PL compute, average                 : "); print_us(pl_avg);
        printf(" us   (simulation: %u.%02u us at L = 20, %u.%02u us at L = 100)\n",
               sim20 / 100, sim20 % 100, sim100 / 100, sim100 % 100);
        printf("Simulated baseline PL time / this   : %llu.%llu x   (1011.86 us; compare with the\n",
               (unsigned long long)(f10 / 10), (unsigned long long)(f10 % 10));
        printf("                                      MEASURED baseline for the real factor)\n");
    }

    printf("\nValidation runs passed: %d of %d | HELLO matches the simulation: %s\n",
           val_pass, n_val, sim_match == 1 ? "YES" : "NO");
    printf("Timing runs passed    : %d of %d\n", tim_pass, N_TIMING_RUNS);
    printf("CSV,summary,%d,%d,%d,%d,%d\n", TN_STEP, val_pass, n_val, tim_pass, N_TIMING_RUNS);
    int all_ok = (val_pass == n_val) && (tim_pass == N_TIMING_RUNS) && (sim_match == 1);
    printf("\n*** STEP %d OVERALL: %s ***\n", TN_STEP, all_ok ? "PASS" : "FAIL");

    free(C_ref); free(cpu_c); free(A_src); free(B_src);
#if FIXED
    free(Af); free(Bf); free(Cf);
#endif
    cleanup_platform();
    return all_ok ? XST_SUCCESS : XST_FAILURE;
}
