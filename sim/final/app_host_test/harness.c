/* Off-board test of the board app (3 Dec 2026). Build and run on a Linux PC:
 *   gcc -O2 -Wall -Wextra -DSDT -Istubs -o harness harness.c mock.c && ./harness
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
        static int16_t cr[NN];
        const mode_t_ m[] = {MODE_HELLO, MODE_RANDOM, MODE_SATURATE, MODE_IDENTITY, MODE_ZERO, MODE_RANDOM};
        const uint64_t sd[] = {0, 101, 202, 303, 404, 4242};
        for (int r = 0; r < 6; r++) {
            fill(m[r], sd[r]);
            int sat = cpu_reference(A, B, cr);
            printf("MODE %d %d\n", (int)m[r], sat);
            for (int k = 0; k < NN; k++) printf("%d %d %d\n", A[k], B[k], cr[k]);
        }
        return 0;
    }
    int rc = app_main();
    mock_check_end();
    printf("HARNESS: app returned %d, mock errors %d, PL runs %d\n", rc, mock_errors, mock_pl_runs());
    return (rc != 0) * 1 + (mock_errors != 0) * 2;
}
