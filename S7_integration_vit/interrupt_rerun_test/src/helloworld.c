/******************************************************************************
 * TeraNova-FPGA: 50x50 64-bit Matrix Multiplication Validation Application
 *
 * Features:
 *   - Full 2500-element BRAM A & B write and readback verification
 *   - Independent 64-bit CPU golden reference calculation
 *   - PL DDR4 output buffer poisoning (0xDEADBEEFDEADBEEF) before each run
 *   - 64-byte cache-line aligned DCache flush/invalidate + DSB SY barriers
 *   - Strict pass criterion: GIC IRQ 121 received AND 0/2500 mismatches
 *   - Test modes: ALL_ONES, INCREMENTAL, ZERO, IDENTITY, SEEDED_RANDOM
 *   - Consecutive multi-run execution without global reset
 ******************************************************************************/

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include "platform.h"
#include "xil_printf.h"
#include "xparameters.h"
#include "bram_write.h"
#include "xgpio.h"
#include "sleep.h"
#include "xstatus.h"
#include <xiltimer.h>
#include <xtimer_config.h>
#include "xscugic.h"
#include "xil_exception.h"
#include "xparameters_ps.h"
#include "xil_io.h"
#include "xil_cache.h"

/* --------------------------------------------------------------------------
 * Build-time Configuration
 * -------------------------------------------------------------------------- */
#define TOP_MATRIX_SIZE    50U
#define TOTAL_ELEMENTS     (TOP_MATRIX_SIZE * TOP_MATRIX_SIZE)
#define RESULT_BYTES       (TOTAL_ELEMENTS * sizeof(uint64_t)) /* 20,000 bytes */
#define CACHE_LINE_BYTES   64U
#define RESULT_BYTES_ALIGN (((RESULT_BYTES + CACHE_LINE_BYTES - 1U) / CACHE_LINE_BYTES) * CACHE_LINE_BYTES) /* 20,032 bytes */
#define POISON_VALUE       0xDEADBEEFDEADBEEFULL

typedef enum {
    MODE_ALL_ONES    = 0,
    MODE_INCREMENTAL = 1, /* A[idx]=idx+1, B[idx]=idx+7 -> C[0][0]=2,091,425 */
    MODE_ZERO        = 2, /* A=0, B=nonzero -> C=0 (verifies poison overwrite) */
    MODE_IDENTITY    = 3, /* A=non-trivial 64-bit, B=I_50 -> C==A */
    MODE_RANDOM      = 4  /* Seeded 28-bit positive random (< 2^28, sum < 2^62) */
} MatrixTestMode;

/* Default build mode: override via -DBUILD_PRIMARY_MODE=0 (All-Ones) or 1 (Incremental) */
#ifndef BUILD_PRIMARY_MODE
#define BUILD_PRIMARY_MODE 0
#endif

/* Set to 1 to run a consecutive multi-mode suite back-to-back without global reset */
#ifndef RUN_CONSECUTIVE_SUITE
#define RUN_CONSECUTIVE_SUITE 1
#endif

/* --------------------------------------------------------------------------
 * Peripheral Addresses (from xparameters.h)
 *   On ZynqMP A53 standalone BSP (translation_table.S), 0x04_0000_0000 to
 *   0x07_FFFF_FFFF is mapped as Device (Strongly Ordered / nGnRnE). Aligned
 *   DCache maintenance + DSB barriers are retained for portability if PL DDR4
 *   is remapped to Normal Cacheable memory.
 * -------------------------------------------------------------------------- */
#define BRAM_MATRIX_A_BASEADDR XPAR_AXI_BRAM_CTRL_1_BASEADDR /* 0x500010000 */
#define BRAM_MATRIX_B_BASEADDR XPAR_AXI_BRAM_CTRL_3_BASEADDR /* 0x500000000 */
#define DRAM_RETURN_BASEADDR   XPAR_DDR4_0_BASEADDRESS       /* 0x400000000 */
#define GPIO_ADDRESS           XPAR_AXI_GPIO_0_BASEADDR      /* 0xB0000000  */

static XGpio Gpio;
static XScuGic IntcInstance;
static volatile int interrupt_received = 0;

static uint64_t *test_MatrixA = NULL;
static uint64_t *test_MatrixB = NULL;
static uint64_t *test_MatrixC = NULL;
static uint64_t *reconstructed_MatrixA = NULL;
static uint64_t *reconstructed_MatrixB = NULL;

/* Deterministic 64-bit xorshift PRNG for reproducible random matrix tests */
static uint64_t prng_next(uint64_t *state)
{
    uint64_t x = *state;
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    *state = x;
    return x;
}

static const char *mode_name(MatrixTestMode mode)
{
    switch (mode) {
        case MODE_ALL_ONES:    return "ALL_ONES";
        case MODE_INCREMENTAL: return "INCREMENTAL (A=idx+1, B=idx+7)";
        case MODE_ZERO:        return "ZERO (A=0, B=nonzero)";
        case MODE_IDENTITY:    return "IDENTITY (A x I_50 = A)";
        case MODE_RANDOM:      return "SEEDED_RANDOM (28-bit positive)";
        default:               return "UNKNOWN";
    }
}

static void DoneISR(void *CallbackRef)
{
    (void)CallbackRef;
    interrupt_received = 1;
}

static int SetupInterruptSystem(void)
{
    int Status;
    XScuGic_Config *IntcConfig = XScuGic_LookupConfig(XPAR_SCUGIC_SINGLE_DEVICE_ID);
    if (IntcConfig == NULL) {
        xil_printf("FATAL: GIC config lookup failed\n\r");
        return XST_FAILURE;
    }

    Status = XScuGic_CfgInitialize(&IntcInstance, IntcConfig, IntcConfig->CpuBaseAddress);
    if (Status != XST_SUCCESS) {
        xil_printf("FATAL: GIC initialization failed\n\r");
        return XST_FAILURE;
    }

    Xil_ExceptionInit();
    Xil_ExceptionRegisterHandler(XIL_EXCEPTION_ID_INT,
                                 (Xil_ExceptionHandler)XScuGic_InterruptHandler,
                                 &IntcInstance);

    Status = XScuGic_Connect(&IntcInstance, XPS_FPGA0_INT_ID,
                             (Xil_ExceptionHandler)DoneISR, NULL);
    if (Status != XST_SUCCESS) {
        xil_printf("FATAL: Interrupt connect failed\n\r");
        return XST_FAILURE;
    }

    /* DONE is a rising-edge interrupt from PL RAM_INTERFACE */
    XScuGic_SetPriorityTriggerType(&IntcInstance, XPS_FPGA0_INT_ID, 0xA0, 0x3);
    XScuGic_Enable(&IntcInstance, XPS_FPGA0_INT_ID);
    Xil_ExceptionEnable();

    xil_printf("GIC initialized (IRQ %d, Rising-Edge)\n\r", XPS_FPGA0_INT_ID);
    return XST_SUCCESS;
}

static void populate_matrices(MatrixTestMode mode, uint64_t seed)
{
    uint64_t rng = (seed == 0ULL) ? 0x1337CAFEULL : seed;
    for (size_t i = 0; i < TOP_MATRIX_SIZE; i++) {
        for (size_t j = 0; j < TOP_MATRIX_SIZE; j++) {
            size_t idx = i * TOP_MATRIX_SIZE + j;
            switch (mode) {
                case MODE_ALL_ONES:
                    test_MatrixA[idx] = 1ULL;
                    test_MatrixB[idx] = 1ULL;
                    break;
                case MODE_INCREMENTAL:
                    test_MatrixA[idx] = (uint64_t)(idx + 1U);
                    test_MatrixB[idx] = (uint64_t)(idx + 7U);
                    break;
                case MODE_ZERO:
                    test_MatrixA[idx] = 0ULL;
                    test_MatrixB[idx] = (prng_next(&rng) & 0x00FFFFFFULL) + 1ULL;
                    break;
                case MODE_IDENTITY:
                    test_MatrixA[idx] = (((uint64_t)(idx + 1U)) << 20) + (uint64_t)(idx * 13U + 7U);
                    test_MatrixB[idx] = (i == j) ? 1ULL : 0ULL;
                    break;
                case MODE_RANDOM:
                    /* 28-bit non-negative integers -> max sum 50*2^56 < 2^62 < 2^63 */
                    test_MatrixA[idx] = prng_next(&rng) & 0x0FFFFFFFULL;
                    test_MatrixB[idx] = prng_next(&rng) & 0x0FFFFFFFULL;
                    break;
            }
        }
    }
}

static int run_single_test(int run_num, MatrixTestMode mode, uint64_t seed)
{
    xil_printf("\n\r--------------------------------------------------------\n\r");
    xil_printf("RUN %d: Mode = %s (seed = %llu)\n\r",
               run_num, mode_name(mode), (unsigned long long)seed);
    xil_printf("--------------------------------------------------------\n\r");

    /* 1. Poison PL DDR4 result buffer + flush aligned cache lines */
    for (size_t i = 0; i < TOTAL_ELEMENTS; i++) {
        Xil_Out64(DRAM_RETURN_BASEADDR + i * sizeof(uint64_t), POISON_VALUE);
    }
    __asm__ volatile("dsb sy" ::: "memory");
    Xil_DCacheFlushRange((INTPTR)DRAM_RETURN_BASEADDR, RESULT_BYTES_ALIGN);
    __asm__ volatile("dsb sy" ::: "memory");

    u64 before_val = Xil_In64(DRAM_RETURN_BASEADDR);
    if (before_val != POISON_VALUE) {
        xil_printf("WARNING: DDR base poison check mismatch (got 0x%016llx)\n\r",
                   (unsigned long long)before_val);
    }

    /* 2. Populate matrices & write to BRAM A and BRAM B */
    populate_matrices(mode, seed);
    for (size_t idx = 0; idx < TOTAL_ELEMENTS; idx++) {
        bram_write_64(BRAM_MATRIX_A_BASEADDR, idx, test_MatrixA[idx]);
        bram_write_64(BRAM_MATRIX_B_BASEADDR, idx, test_MatrixB[idx]);
    }
    __asm__ volatile("dsb sy" ::: "memory");

    /* 3. Full 2500-element BRAM A & B readback verification */
    int err_a = 0, err_b = 0;
    for (size_t idx = 0; idx < TOTAL_ELEMENTS; idx++) {
        reconstructed_MatrixA[idx] = bram_read_64(BRAM_MATRIX_A_BASEADDR, idx);
        reconstructed_MatrixB[idx] = bram_read_64(BRAM_MATRIX_B_BASEADDR, idx);
        if (reconstructed_MatrixA[idx] != test_MatrixA[idx]) {
            if (err_a < 5) {
                xil_printf("  BRAM A mismatch [%d]: exp=0x%016llx got=0x%016llx\n\r",
                           (int)idx, (unsigned long long)test_MatrixA[idx],
                           (unsigned long long)reconstructed_MatrixA[idx]);
            }
            err_a++;
        }
        if (reconstructed_MatrixB[idx] != test_MatrixB[idx]) {
            if (err_b < 5) {
                xil_printf("  BRAM B mismatch [%d]: exp=0x%016llx got=0x%016llx\n\r",
                           (int)idx, (unsigned long long)test_MatrixB[idx],
                           (unsigned long long)reconstructed_MatrixB[idx]);
            }
            err_b++;
        }
    }
    xil_printf("BRAM A verify: %s (%d/2500 mm) | BRAM B verify: %s (%d/2500 mm)\n\r",
               (err_a == 0) ? "PASS" : "FAIL", err_a,
               (err_b == 0) ? "PASS" : "FAIL", err_b);
    if (err_a != 0 || err_b != 0) {
        xil_printf("FATAL: BRAM payload verification failed. Aborting run %d.\n\r", run_num);
        return XST_FAILURE;
    }

    /* 4. Independent CPU 64-bit golden reference */
    for (size_t i = 0; i < TOP_MATRIX_SIZE; i++) {
        for (size_t j = 0; j < TOP_MATRIX_SIZE; j++) {
            uint64_t sum = 0ULL;
            for (size_t k = 0; k < TOP_MATRIX_SIZE; k++) {
                sum += reconstructed_MatrixA[i * TOP_MATRIX_SIZE + k] *
                       reconstructed_MatrixB[k * TOP_MATRIX_SIZE + j];
            }
            test_MatrixC[i * TOP_MATRIX_SIZE + j] = sum;
        }
    }
    xil_printf("Golden C[0][0] = %llu (0x%016llx)\n\r",
               (unsigned long long)test_MatrixC[0], (unsigned long long)test_MatrixC[0]);

    /* 5. Clear & rearm interrupt flag, pulse START via AXI GPIO Ch1 */
    XGpio_DiscreteWrite(&Gpio, 1, 0);
    __asm__ volatile("dsb sy" ::: "memory");
    usleep(10);
    interrupt_received = 0;
    __asm__ volatile("dsb sy" ::: "memory");

    XTime t_start, t_end, t_now;
    XTime_GetTime(&t_start);
    XGpio_DiscreteWrite(&Gpio, 1, 1);

    /* Wait for completion interrupt with 1-second timeout */
    while (!interrupt_received) {
        XTime_GetTime(&t_now);
        if ((t_now - t_start) > COUNTS_PER_SECOND) {
            break;
        }
    }
    XTime_GetTime(&t_end);
    u64 elapsed_us = ((u64)(t_end - t_start) * 1000000ULL) / COUNTS_PER_SECOND;

    /* 6. Invalidate aligned DCache range + barrier before reading PL DDR4 */
    __asm__ volatile("dsb sy" ::: "memory");
    Xil_DCacheInvalidateRange((INTPTR)DRAM_RETURN_BASEADDR, RESULT_BYTES_ALIGN);
    __asm__ volatile("dsb sy" ::: "memory");

    u32 gpio_done = XGpio_DiscreteRead(&Gpio, 2) & 0x1U;
    xil_printf("IRQ: %s | GPIO DONE: %u | Runtime: %llu us\n\r",
               interrupt_received ? "RECEIVED" : "TIMEOUT",
               (unsigned)gpio_done, (unsigned long long)elapsed_us);

    /* 7. Full 2500-element comparison & mismatch classification */
    int cnt_ok = 0, cnt_zero = 0, cnt_poison = 0, cnt_other = 0, total_mm = 0;
    for (size_t i = 0; i < TOP_MATRIX_SIZE; i++) {
        for (size_t j = 0; j < TOP_MATRIX_SIZE; j++) {
            size_t idx = i * TOP_MATRIX_SIZE + j;
            u64 got = Xil_In64(DRAM_RETURN_BASEADDR + idx * sizeof(uint64_t));
            u64 exp = test_MatrixC[idx];
            if (got == exp) {
                cnt_ok++;
            } else {
                if (got == 0ULL) cnt_zero++;
                else if (got == POISON_VALUE) cnt_poison++;
                else cnt_other++;
                if (total_mm < 10) {
                    xil_printf("  Mismatch C[%d][%d]: exp=%llu (0x%016llx), got=%llu (0x%016llx)\n\r",
                               (int)i, (int)j,
                               (unsigned long long)exp, (unsigned long long)exp,
                               (unsigned long long)got, (unsigned long long)got);
                }
                total_mm++;
            }
        }
    }

    xil_printf("Results: OK=%d/2500 | Zero=%d | Poison=%d | Other=%d | Mismatches=%d\n\r",
               cnt_ok, cnt_zero, cnt_poison, cnt_other, total_mm);

    int passed = (interrupt_received == 1) && (total_mm == 0);
    xil_printf("RUN %d VERDICT: %s\n\r", run_num, passed ? "PASS" : "FAIL");
    return passed ? XST_SUCCESS : XST_FAILURE;
}

int main(void)
{
    init_platform();

    xil_printf("\n\r========================================================\n\r");
    xil_printf("   TeraNova-FPGA: Matrix Multiplication Validation      \n\r");
    xil_printf("   Primary Build Mode: %s\n\r",
               (BUILD_PRIMARY_MODE == 0) ? "ALL_ONES" : "INCREMENTAL");
    xil_printf("   DDR Buffer: 0x%09llx (%u B, %u B cache-aligned)\n\r",
               (unsigned long long)DRAM_RETURN_BASEADDR,
               (unsigned)RESULT_BYTES, (unsigned)RESULT_BYTES_ALIGN);
    xil_printf("========================================================\n\r");

    if (XGpio_Initialize(&Gpio, GPIO_ADDRESS) != XST_SUCCESS) {
        xil_printf("FATAL: AXI GPIO init failed at 0x%08x\n\r", (unsigned)GPIO_ADDRESS);
        cleanup_platform();
        return XST_FAILURE;
    }
    XGpio_SetDataDirection(&Gpio, 1, 0x0); /* Ch1: START output */
    XGpio_SetDataDirection(&Gpio, 2, 0x1); /* Ch2: DONE input   */

    if (SetupInterruptSystem() != XST_SUCCESS) {
        cleanup_platform();
        return XST_FAILURE;
    }

    test_MatrixA          = (uint64_t *)malloc(RESULT_BYTES);
    test_MatrixB          = (uint64_t *)malloc(RESULT_BYTES);
    test_MatrixC          = (uint64_t *)malloc(RESULT_BYTES);
    reconstructed_MatrixA = (uint64_t *)malloc(RESULT_BYTES);
    reconstructed_MatrixB = (uint64_t *)malloc(RESULT_BYTES);
    if (!test_MatrixA || !test_MatrixB || !test_MatrixC ||
        !reconstructed_MatrixA || !reconstructed_MatrixB) {
        xil_printf("FATAL: malloc failed (requires >= 1 MiB heap in lscript.ld)\n\r");
        cleanup_platform();
        return XST_FAILURE;
    }

    int failures = 0;
    MatrixTestMode primary = (BUILD_PRIMARY_MODE == 0) ? MODE_ALL_ONES : MODE_INCREMENTAL;

    /* Run 1: Primary build mode */
    if (run_single_test(1, primary, 101ULL) != XST_SUCCESS) failures++;

#if RUN_CONSECUTIVE_SUITE
    /* Consecutive back-to-back runs without global reset */
    if (run_single_test(2, primary, 202ULL) != XST_SUCCESS) failures++;
    if (run_single_test(3, MODE_ZERO, 303ULL) != XST_SUCCESS) failures++;
    if (run_single_test(4, MODE_IDENTITY, 404ULL) != XST_SUCCESS) failures++;
    if (run_single_test(5, MODE_RANDOM, 1337ULL) != XST_SUCCESS) failures++;
#endif

    xil_printf("\n\r========================================================\n\r");
    if (failures == 0) {
        xil_printf("*** OVERALL HARDWARE VALIDATION: PASS (0 failed runs) ***\n\r");
    } else {
        xil_printf("*** OVERALL HARDWARE VALIDATION: FAIL (%d failed runs) ***\n\r", failures);
    }
    xil_printf("========================================================\n\r");

    free(test_MatrixA);
    free(test_MatrixB);
    free(test_MatrixC);
    free(reconstructed_MatrixA);
    free(reconstructed_MatrixB);

    cleanup_platform();
    return (failures == 0) ? XST_SUCCESS : XST_FAILURE;
}
