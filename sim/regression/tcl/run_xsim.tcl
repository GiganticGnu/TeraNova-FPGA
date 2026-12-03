# Native Vivado XSim batch runner script for TeraNova-FPGA RTL regression.
# When environment variable REGRESSION_LOG_WAVES=1, logs curated control,
# accumulator, AXI4, and RAM_INTERFACE signals (avoiding huge 2500-word BRAM
# arrays so simulation stays fast and .wdb files stay compact).

if {[info exists env(REGRESSION_LOG_WAVES)] && $env(REGRESSION_LOG_WAVES) eq "1"} {
    foreach sig {
        /tb_accel_regression/clk
        /tb_accel_regression/rst
        /tb_accel_regression/start
        /tb_accel_regression/run_id_sig
        /tb_accel_regression/run_cyc_sig
        /tb_accel_regression/done
        /tb_accel_regression/p_valid
        /tb_accel_regression/p_ready
        /tb_accel_regression/m_valid
        /tb_accel_regression/m_ready
        /tb_accel_regression/c_valid
        /tb_accel_regression/c_ready
        /tb_accel_regression/awvalid
        /tb_accel_regression/awready
        /tb_accel_regression/awaddr
        /tb_accel_regression/awlen
        /tb_accel_regression/wvalid
        /tb_accel_regression/wready
        /tb_accel_regression/wdata
        /tb_accel_regression/wstrb
        /tb_accel_regression/wlast
        /tb_accel_regression/bvalid
        /tb_accel_regression/bready
        /tb_accel_regression/bresp
        /tb_accel_regression/n_bursts
        /tb_accel_regression/n_beats
        /tb_accel_regression/n_bresp
        /tb_accel_regression/n_bresp_err
        /tb_accel_regression/max_out
        /tb_accel_regression/mon_block_pairs
        /tb_accel_regression/mon_products
        /tb_accel_regression/mon_output_blocks
        /tb_accel_regression/mon_done_seen
        /tb_accel_regression/mon_premature_done
        /tb_accel_regression/mon_post_hs_hold_errs
        /tb_accel_regression/mon_stale_done_r2_errs
        /tb_accel_regression/acc/state
        /tb_accel_regression/acc/matrix_count
        /tb_accel_regression/acc/C0
        /tb_accel_regression/acc/C1
        /tb_accel_regression/acc/C24
        /tb_accel_regression/ri_wrap/u_ri/ap_CS_fsm
        /tb_accel_regression/ri_wrap/u_ri/chunk_x
        /tb_accel_regression/ri_wrap/u_ri/chunk_y
        /tb_accel_regression/ri_wrap/u_ri/gmem_0_BVALID
        /tb_accel_regression/ri_wrap/u_ri/gmem_0_BREADY
        /tb_accel_regression/ri_wrap/u_ri/done
    } {
        catch {log_wave $sig}
    }
    # Optional signals present in cumulative_v6_fixed (ignored silently on unfixed/v5b)
    foreach opt_sig {
        /tb_accel_regression/acc/hold_C0
        /tb_accel_regression/acc/hold_C24
        /tb_accel_regression/ri_wrap/u_ri/resp_count
        /tb_accel_regression/ri_wrap/u_ri/bresp_err
        /tb_accel_regression/ri_wrap/u_ri/done_reg
    } {
        catch {log_wave $opt_sig}
    }
}
run all
quit
