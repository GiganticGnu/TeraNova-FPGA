/* Board step of this commit (branch teranova-steps). It must match
 * hdl/core/STEP of the same commit: rebuild the app after every checkout
 * of a step. The off-board test (sim/board_steps/app_host_test) passes
 * -DTN_STEP=n to build every step from one checkout. */
#ifndef TN_STEP
#define TN_STEP 4
#endif
