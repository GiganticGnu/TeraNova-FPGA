/* Off-board test of the board app for every board step (branch teranova-steps).
 * Build and run on a Linux PC (or run_app_test.py, which does all steps):
 *   gcc -O2 -Wall -Wextra -DSDT -DTN_STEP=4 -Istubs -o harness harness.c mock.c && ./harness
 *   ./harness ref   (dumps A, B and the CPU reference for the Python model check)
 * TN_FAULT_RUN=n ./harness must FAIL, TN_STALE=1 ./harness must PASS. */
/* host harness: runs the board app against mock.c, or dumps its reference */
#define main app_main
#include "../../../S7_integration_vit/interrupt_rerun_test/src/helloworld.c"
#undef main
extern int mock_errors; void mock_check_end(void); int mock_pl_runs(void);
int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "ref") == 0) {
        /* dump A, B, C_ref of every validation mode for the Python model check */
        static elem_t cr[NN];
#if FIXED
        const mode_t_ m[] = {MODE_HELLO, MODE_RANDOM, MODE_SATURATE, MODE_IDENTITY, MODE_ZERO, MODE_RANDOM};
#else
        const mode_t_ m[] = {MODE_HELLO, MODE_RANDOM, MODE_ONES, MODE_IDENTITY, MODE_ZERO, MODE_RANDOM};
#endif
        const uint64_t sd[] = {0, 101, 202, 303, 404, 4242};
        for (int r = 0; r < 6; r++) {
            fill(m[r], sd[r]);
            int sat = cpu_reference(A, B, cr);
            printf("MODE %d %d\n", (int)m[r], sat);
            for (int k = 0; k < NN; k++)
                printf("%lld %lld %lld\n", (long long)A[k], (long long)B[k], (long long)cr[k]);
        }
        return 0;
    }
    int rc = app_main();
    mock_check_end();
    printf("HARNESS: app returned %d, mock errors %d, PL runs %d\n", rc, mock_errors, mock_pl_runs());
    return (rc != 0) * 1 + (mock_errors != 0) * 2;
}
