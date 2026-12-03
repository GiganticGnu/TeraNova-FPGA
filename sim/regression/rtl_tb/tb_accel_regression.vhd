--------------------------------------------------------------------------------
-- Reusable RTL Integration Regression Testbench for TeraNova-FPGA Accelerator
--
-- Exercises the complete PL accelerator datapath with real RTL:
--   BRAM port-B model (configurable latency, split hi/lo 32-bit words)
--     -> matrix_partitioner_B
--     -> matrix_to_ports x2
--     -> MatMul5x5_PAR_IF
--     -> MatMul5x5_Accumulator (NUM_ACCUMULATIONS = 10)
--     -> 1600-bit ilconcat
--     -> ram_interface_wrap (ap_fifo or valid/ready_r adapter)
--     -> axi4_slave_mem_model (protocol-checking AXI4 slave with poison/errors)
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use ieee.std_logic_textio.all;

entity tb_accel_regression is
  generic (
    BRAM_LATENCY             : integer := 1;
    BASE_ADDR_HI             : integer := 4;
    BASE_ADDR_LO             : integer := 0;
    B_LATENCY_MIN            : integer := 20;
    B_LATENCY_MAX            : integer := 40;
    AW_STALL_MODE            : integer := 0;
    AW_STALL_PERIOD          : integer := 5;
    W_STALL_MODE             : integer := 0;
    W_STALL_PERIOD           : integer := 3;
    STALL_SEED               : integer := 1337;
    INJECT_ERR_CODE          : integer := 0;    -- 0=OKAY, 2=SLVERR, 3=DECERR
    INJECT_ERR_BURST         : integer := -1;   -- 0-based external burst index
    INJECT_ERR_RUN           : integer := 1;
    RUNS                     : integer := 1;    -- 1 or 2 (back-to-back without reset)
    EXPECT_DONE              : integer := 1;    -- 1=expect done=1, 0=expect done=0 (error run)
    DRAIN_WAIT_CYCLES        : integer := 200;  -- extra drain cycles after final B when EXPECT_DONE=0
    MAX_CYCLES               : integer := 250000;
    CHECK_POST_HS_HOLD       : integer := 1;    -- 1=verify holding register stability 2 cyc post-handshake
    MAX_RUN2_DONE_DROP_CYC   : integer := 2     -- max cycles after Run 2 tile(0,0) HS for done to drop
  );
end entity;

architecture sim of tb_accel_regression is
  constant N         : integer := 50;
  constant NUM_ELEMS : integer := N * N;
  constant ZERO_1600 : std_logic_vector(1599 downto 0) := (others => '0');
  constant DDR_BASE  : std_logic_vector(63 downto 0) :=
    std_logic_vector(to_unsigned(BASE_ADDR_HI, 32) & to_unsigned(BASE_ADDR_LO, 32));

  type mem_t is array (0 to NUM_ELEMS - 1) of std_logic_vector(63 downto 0);
  signal memA, memB : mem_t := (others => (others => '0'));

  signal clk      : std_logic := '0';
  signal rst      : std_logic := '1';
  signal rst_n    : std_logic := '0';
  signal start    : std_logic := '0';
  signal finished : boolean   := false;

  -- BRAM interface
  signal addrA, addrB           : std_logic_vector(11 downto 0);
  signal hiA_s1, loA_s1         : std_logic_vector(31 downto 0) := (others => '0');
  signal hiB_s1, loB_s1         : std_logic_vector(31 downto 0) := (others => '0');
  signal hiA_s2, loA_s2         : std_logic_vector(31 downto 0) := (others => '0');
  signal hiB_s2, loB_s2         : std_logic_vector(31 downto 0) := (others => '0');
  signal hiA, loA, hiB, loB     : std_logic_vector(31 downto 0);

  -- Datapath interconnects
  signal outA, outB             : std_logic_vector(1599 downto 0);
  signal p_valid, p_ready       : std_logic;

  type v64_arr is array (0 to 24) of std_logic_vector(63 downto 0);
  signal A_p, B_p, M_p, C_p     : v64_arr;
  signal m_valid, m_ready       : std_logic;
  signal c_valid, c_ready       : std_logic;
  signal dout                   : std_logic_vector(1599 downto 0);
  signal done                   : std_logic;

  -- AXI4 signals
  signal awvalid, awready       : std_logic;
  signal awaddr                 : std_logic_vector(63 downto 0);
  signal awid                   : std_logic_vector(0 downto 0);
  signal awlen                  : std_logic_vector(7 downto 0);
  signal awsize                 : std_logic_vector(2 downto 0);
  signal awburst                : std_logic_vector(1 downto 0);

  signal wvalid, wready, wlast  : std_logic;
  signal wdata                  : std_logic_vector(63 downto 0);
  signal wstrb                  : std_logic_vector(7 downto 0);

  signal arvalid                : std_logic;
  signal bvalid, bready         : std_logic;
  signal bresp                  : std_logic_vector(1 downto 0);
  signal bid                    : std_logic_vector(0 downto 0);

  -- Memory model control & telemetry
  signal mem_clear, mem_dump    : std_logic := '0';
  signal run_id_sig             : integer   := 1;
  signal run_active             : std_logic := '0';
  signal run_cyc_sig            : integer   := 0;
  signal n_bursts, n_beats      : integer   := 0;
  signal n_bresp, n_bresp_err   : integer   := 0;
  signal len_min, len_max       : integer   := 0;
  signal max_out                : integer   := 0;
  signal axi_proto_errs         : integer   := 0;
  signal axi_oob_errs           : integer   := 0;
  signal final_b_cycle          : integer   := 0;

  -- Per-run monitor counters (readable by stimulus & waveforms)
  signal mon_reset              : std_logic := '0';
  signal mon_block_pairs        : integer   := 0;
  signal mon_products           : integer   := 0;
  signal mon_output_blocks      : integer   := 0;
  signal mon_first_pair_cyc     : integer   := 0;
  signal mon_last_pair_cyc      : integer   := 0;
  signal mon_first_blk_cyc      : integer   := 0;
  signal mon_last_blk_cyc       : integer   := 0;
  signal mon_done_seen          : std_logic := '0';
  signal mon_done_cyc           : integer   := 0;
  signal mon_run2_done_dropped  : std_logic := '0';
  signal mon_run2_drop_cyc      : integer   := 0;
  signal mon_premature_done     : integer   := 0;
  signal mon_hs_stab_errs       : integer   := 0;
  signal mon_post_hs_hold_errs  : integer   := 0;
  signal mon_arvalid_errs       : integer   := 0;
  signal mon_stale_done_r2_errs : integer   := 0;

begin
  clk   <= not clk after 5 ns when not finished;
  rst_n <= not rst;

  -- ---------------------------------------------------------------------------
  -- Realistic synchronous BRAM port-B model (configurable 1-cycle or 2-cycle)
  -- ---------------------------------------------------------------------------
  process (clk)
    variable idxA, idxB : integer;
  begin
    if rising_edge(clk) then
      idxA := to_integer(unsigned(addrA)) mod NUM_ELEMS;
      idxB := to_integer(unsigned(addrB)) mod NUM_ELEMS;
      hiA_s1 <= memA(idxA)(63 downto 32);
      loA_s1 <= memA(idxA)(31 downto 0);
      hiB_s1 <= memB(idxB)(63 downto 32);
      loB_s1 <= memB(idxB)(31 downto 0);

      hiA_s2 <= hiA_s1;
      loA_s2 <= loA_s1;
      hiB_s2 <= hiB_s1;
      loB_s2 <= loB_s1;
    end if;
  end process;

  hiA <= hiA_s2 when BRAM_LATENCY >= 2 else hiA_s1;
  loA <= loA_s2 when BRAM_LATENCY >= 2 else loA_s1;
  hiB <= hiB_s2 when BRAM_LATENCY >= 2 else hiB_s1;
  loB <= loB_s2 when BRAM_LATENCY >= 2 else loB_s1;

  -- ---------------------------------------------------------------------------
  -- DUT Chain
  -- ---------------------------------------------------------------------------
  part : entity work.matrix_partitioner_B
    port map (
      clk           => clk,
      rst           => rst,
      start         => start,
      bram_addr_A   => addrA,
      bram_addr_B   => addrB,
      data_in_highA => hiA,
      data_in_lowA  => loA,
      data_in_highB => hiB,
      data_in_lowB  => loB,
      data_out_A    => outA,
      data_out_B    => outB,
      valid         => p_valid,
      ready         => p_ready
    );

  m2pA : entity work.matrix_to_ports
    port map (
      M_in  => outA,
      Out0  => A_p(0),  Out1  => A_p(1),  Out2  => A_p(2),  Out3  => A_p(3),  Out4  => A_p(4),
      Out5  => A_p(5),  Out6  => A_p(6),  Out7  => A_p(7),  Out8  => A_p(8),  Out9  => A_p(9),
      Out10 => A_p(10), Out11 => A_p(11), Out12 => A_p(12), Out13 => A_p(13), Out14 => A_p(14),
      Out15 => A_p(15), Out16 => A_p(16), Out17 => A_p(17), Out18 => A_p(18), Out19 => A_p(19),
      Out20 => A_p(20), Out21 => A_p(21), Out22 => A_p(22), Out23 => A_p(23), Out24 => A_p(24)
    );

  m2pB : entity work.matrix_to_ports
    port map (
      M_in  => outB,
      Out0  => B_p(0),  Out1  => B_p(1),  Out2  => B_p(2),  Out3  => B_p(3),  Out4  => B_p(4),
      Out5  => B_p(5),  Out6  => B_p(6),  Out7  => B_p(7),  Out8  => B_p(8),  Out9  => B_p(9),
      Out10 => B_p(10), Out11 => B_p(11), Out12 => B_p(12), Out13 => B_p(13), Out14 => B_p(14),
      Out15 => B_p(15), Out16 => B_p(16), Out17 => B_p(17), Out18 => B_p(18), Out19 => B_p(19),
      Out20 => B_p(20), Out21 => B_p(21), Out22 => B_p(22), Out23 => B_p(23), Out24 => B_p(24)
    );

  mm : entity work.MatMul5x5_PAR_IF
    port map (
      clk   => clk, rst => rst,
      A0  => A_p(0),  A1  => A_p(1),  A2  => A_p(2),  A3  => A_p(3),  A4  => A_p(4),
      A5  => A_p(5),  A6  => A_p(6),  A7  => A_p(7),  A8  => A_p(8),  A9  => A_p(9),
      A10 => A_p(10), A11 => A_p(11), A12 => A_p(12), A13 => A_p(13), A14 => A_p(14),
      A15 => A_p(15), A16 => A_p(16), A17 => A_p(17), A18 => A_p(18), A19 => A_p(19),
      A20 => A_p(20), A21 => A_p(21), A22 => A_p(22), A23 => A_p(23), A24 => A_p(24),
      B0  => B_p(0),  B1  => B_p(1),  B2  => B_p(2),  B3  => B_p(3),  B4  => B_p(4),
      B5  => B_p(5),  B6  => B_p(6),  B7  => B_p(7),  B8  => B_p(8),  B9  => B_p(9),
      B10 => B_p(10), B11 => B_p(11), B12 => B_p(12), B13 => B_p(13), B14 => B_p(14),
      B15 => B_p(15), B16 => B_p(16), B17 => B_p(17), B18 => B_p(18), B19 => B_p(19),
      B20 => B_p(20), B21 => B_p(21), B22 => B_p(22), B23 => B_p(23), B24 => B_p(24),
      valid   => p_valid,
      ready   => p_ready,
      C0  => M_p(0),  C1  => M_p(1),  C2  => M_p(2),  C3  => M_p(3),  C4  => M_p(4),
      C5  => M_p(5),  C6  => M_p(6),  C7  => M_p(7),  C8  => M_p(8),  C9  => M_p(9),
      C10 => M_p(10), C11 => M_p(11), C12 => M_p(12), C13 => M_p(13), C14 => M_p(14),
      C15 => M_p(15), C16 => M_p(16), C17 => M_p(17), C18 => M_p(18), C19 => M_p(19),
      C20 => M_p(20), C21 => M_p(21), C22 => M_p(22), C23 => M_p(23), C24 => M_p(24),
      C_valid => m_valid,
      C_ready => m_ready
    );

  acc : entity work.MatMul5x5_Accumulator
    generic map (NUM_ACCUMULATIONS => 10)
    port map (
      clk   => clk, rst => rst,
      A0  => M_p(0),  A1  => M_p(1),  A2  => M_p(2),  A3  => M_p(3),  A4  => M_p(4),
      A5  => M_p(5),  A6  => M_p(6),  A7  => M_p(7),  A8  => M_p(8),  A9  => M_p(9),
      A10 => M_p(10), A11 => M_p(11), A12 => M_p(12), A13 => M_p(13), A14 => M_p(14),
      A15 => M_p(15), A16 => M_p(16), A17 => M_p(17), A18 => M_p(18), A19 => M_p(19),
      A20 => M_p(20), A21 => M_p(21), A22 => M_p(22), A23 => M_p(23), A24 => M_p(24),
      valid   => m_valid,
      ready   => m_ready,
      C0  => C_p(0),  C1  => C_p(1),  C2  => C_p(2),  C3  => C_p(3),  C4  => C_p(4),
      C5  => C_p(5),  C6  => C_p(6),  C7  => C_p(7),  C8  => C_p(8),  C9  => C_p(9),
      C10 => C_p(10), C11 => C_p(11), C12 => C_p(12), C13 => C_p(13), C14 => C_p(14),
      C15 => C_p(15), C16 => C_p(16), C17 => C_p(17), C18 => C_p(18), C19 => C_p(19),
      C20 => C_p(20), C21 => C_p(21), C22 => C_p(22), C23 => C_p(23), C24 => C_p(24),
      C_valid => c_valid,
      C_ready => c_ready
    );

  gen_concat : for e in 0 to 24 generate
    dout(64 * e + 63 downto 64 * e) <= C_p(e);
  end generate;

  ri_wrap : entity work.ram_interface_wrap
    port map (
      ap_clk             => clk,
      ap_rst_n           => rst_n,
      DDR                => DDR_BASE,
      tile_data          => dout,
      tile_valid         => c_valid,
      tile_ready         => c_ready,
      done               => done,
      m_axi_gmem_AWVALID => awvalid,
      m_axi_gmem_AWREADY => awready,
      m_axi_gmem_AWADDR  => awaddr,
      m_axi_gmem_AWID    => awid,
      m_axi_gmem_AWLEN   => awlen,
      m_axi_gmem_AWSIZE  => awsize,
      m_axi_gmem_AWBURST => awburst,
      m_axi_gmem_WVALID  => wvalid,
      m_axi_gmem_WREADY  => wready,
      m_axi_gmem_WDATA   => wdata,
      m_axi_gmem_WSTRB   => wstrb,
      m_axi_gmem_WLAST   => wlast,
      m_axi_gmem_ARVALID => arvalid,
      m_axi_gmem_BVALID  => bvalid,
      m_axi_gmem_BREADY  => bready,
      m_axi_gmem_BRESP   => bresp,
      m_axi_gmem_BID     => bid
    );

  mem : entity work.axi4_slave_mem_model
    generic map (
      WORDS            => NUM_ELEMS,
      BASE_ADDR_HI     => BASE_ADDR_HI,
      BASE_ADDR_LO     => BASE_ADDR_LO,
      B_LATENCY_MIN    => B_LATENCY_MIN,
      B_LATENCY_MAX    => B_LATENCY_MAX,
      AW_STALL_MODE    => AW_STALL_MODE,
      AW_STALL_PERIOD  => AW_STALL_PERIOD,
      W_STALL_MODE     => W_STALL_MODE,
      W_STALL_PERIOD   => W_STALL_PERIOD,
      STALL_SEED       => STALL_SEED,
      INJECT_ERR_CODE  => INJECT_ERR_CODE,
      INJECT_ERR_BURST => INJECT_ERR_BURST,
      INJECT_ERR_RUN   => INJECT_ERR_RUN
    )
    port map (
      clk             => clk,
      rst             => rst,
      run_id          => run_id_sig,
      cycle_now       => run_cyc_sig,
      awvalid         => awvalid,
      awready         => awready,
      awaddr          => awaddr,
      awlen           => awlen,
      awsize          => awsize,
      awburst         => awburst,
      awid            => awid,
      wvalid          => wvalid,
      wready          => wready,
      wdata           => wdata,
      wstrb           => wstrb,
      wlast           => wlast,
      bvalid          => bvalid,
      bready          => bready,
      bresp           => bresp,
      bid             => bid,
      clear           => mem_clear,
      dump            => mem_dump,
      n_bursts        => n_bursts,
      n_beats         => n_beats,
      n_bresp         => n_bresp,
      n_bresp_err     => n_bresp_err,
      len_min         => len_min,
      len_max         => len_max,
      max_outstanding => max_out,
      proto_errors    => axi_proto_errs,
      addr_oob_errors => axi_oob_errs,
      final_b_cycle   => final_b_cycle
    );

  -- ---------------------------------------------------------------------------
  -- Passive Monitors & Assertion Process
  -- ---------------------------------------------------------------------------
  process (clk)
    variable cyc_v            : integer := 0;
    variable np_v, nm_v, nc_v : integer := 0;
    variable fp_v, lp_v       : integer := 0;
    variable fb_v, lb_v       : integer := 0;
    variable done_seen_v      : std_logic := '0';
    variable done_cyc_v       : integer := 0;
    variable r2_dropped_v     : std_logic := '0';
    variable r2_drop_cyc_v    : integer := 0;
    variable r2_tile0_cyc_v   : integer := 0;
    variable r2_stale_cnt_v   : integer := 0;
    variable prem_done_v      : integer := 0;
    variable hs_stab_v        : integer := 0;
    variable post_hold_v      : integer := 0;
    variable ar_err_v         : integer := 0;

    variable prev_c_stalled   : boolean := false;
    variable prev_dout        : std_logic_vector(1599 downto 0) := (others => '0');

    variable hold_chk_rem     : integer := 0;
    variable hold_expected    : std_logic_vector(1599 downto 0) := (others => '0');
    variable all_axi_done     : boolean := false;
  begin
    if rising_edge(clk) then
      if rst = '1' or mon_reset = '1' then
        cyc_v := 0;
        np_v := 0; nm_v := 0; nc_v := 0;
        fp_v := 0; lp_v := 0; fb_v := 0; lb_v := 0;
        done_seen_v := '0'; done_cyc_v := 0;
        r2_dropped_v := '0'; r2_drop_cyc_v := 0; r2_tile0_cyc_v := 0;
        r2_stale_cnt_v := 0;
        prem_done_v := 0; hs_stab_v := 0; post_hold_v := 0; ar_err_v := 0;
        prev_c_stalled := false;
        hold_chk_rem := 0;
      elsif run_active = '1' then
        cyc_v := cyc_v + 1;

        -- 1. Tile & handshake counters
        if p_valid = '1' and p_ready = '1' then
          np_v := np_v + 1;
          if np_v = 1 then fp_v := cyc_v; end if;
          lp_v := cyc_v;
        end if;
        if m_valid = '1' and m_ready = '1' then
          nm_v := nm_v + 1;
        end if;
        if c_valid = '1' and c_ready = '1' then
          nc_v := nc_v + 1;
          if nc_v = 1 then
            fb_v := cyc_v;
            if run_id_sig > 1 then
              r2_tile0_cyc_v := cyc_v;
            end if;
          end if;
          lb_v := cyc_v;
        end if;

        -- 2. Unexpected AXI read check
        if arvalid = '1' then
          ar_err_v := ar_err_v + 1;
          report "MON_ERR: unexpected AXI ARVALID=1" severity error;
        end if;

        -- 3. Handshake data stability while C_valid=1 & C_ready=0
        if prev_c_stalled then
          if c_valid /= '1' or dout /= prev_dout then
            hs_stab_v := hs_stab_v + 1;
            report "MON_ERR: accumulator output changed while stalled (C_valid=1, C_ready=0)" severity error;
          end if;
        end if;
        prev_c_stalled := (c_valid = '1' and c_ready = '0');
        prev_dout      := dout;

        -- 4. Post-handshake holding-register stability check (2 cycles after C_valid & C_ready)
        if CHECK_POST_HS_HOLD = 1 then
          if hold_chk_rem > 0 then
            if dout /= hold_expected then
              post_hold_v := post_hold_v + 1;
              if post_hold_v <= 3 then
                report "MON_ERR: accumulator output not held stable post-handshake (cycle " &
                       integer'image(cyc_v) & ")" severity warning;
              end if;
            end if;
            hold_chk_rem := hold_chk_rem - 1;
          end if;
          if c_valid = '1' and c_ready = '1' and dout /= ZERO_1600 then
            hold_expected := dout;
            hold_chk_rem  := 2;
          end if;
        end if;

        -- 5. Completion & premature-done checks
        all_axi_done := (n_beats >= NUM_ELEMS and n_bursts > 0 and n_bresp >= n_bursts);

        if run_id_sig = 1 then
          if done = '1' then
            if done_seen_v = '0' then
              done_seen_v := '1';
              done_cyc_v  := cyc_v;
            end if;
            if not all_axi_done then
              prem_done_v := prem_done_v + 1;
              if prem_done_v <= 3 then
                report "MON_ERR: premature done=1 on Run 1 before all AXI beats & B responses retired" severity error;
              end if;
            end if;
          end if;
        else
          -- Run >= 2 without global reset: track deassertion of previous run's done
          if r2_dropped_v = '0' then
            if done = '0' then
              r2_dropped_v  := '1';
              r2_drop_cyc_v := cyc_v;
            elsif r2_tile0_cyc_v > 0 and (cyc_v - r2_tile0_cyc_v) > MAX_RUN2_DONE_DROP_CYC then
              r2_stale_cnt_v := r2_stale_cnt_v + 1;
              if r2_stale_cnt_v = 1 then
                report "MON_ERR: Run 2 stale done=1 persisted past tile(0,0) acceptance (cyc=" &
                       integer'image(cyc_v) & ", tile0_cyc=" & integer'image(r2_tile0_cyc_v) & ")" severity warning;
              end if;
            end if;
          else
            if done = '1' then
              if done_seen_v = '0' then
                done_seen_v := '1';
                done_cyc_v  := cyc_v;
              end if;
              if not all_axi_done then
                prem_done_v := prem_done_v + 1;
                if prem_done_v <= 3 then
                  report "MON_ERR: premature done=1 on Run 2 before all AXI beats & B responses retired" severity error;
                end if;
              end if;
            end if;
          end if;
        end if;
      end if;

      run_cyc_sig            <= cyc_v;
      mon_block_pairs        <= np_v;
      mon_products           <= nm_v;
      mon_output_blocks      <= nc_v;
      mon_first_pair_cyc     <= fp_v;
      mon_last_pair_cyc      <= lp_v;
      mon_first_blk_cyc      <= fb_v;
      mon_last_blk_cyc       <= lb_v;
      mon_done_seen          <= done_seen_v;
      mon_done_cyc           <= done_cyc_v;
      mon_run2_done_dropped  <= r2_dropped_v;
      mon_run2_drop_cyc      <= r2_drop_cyc_v;
      mon_premature_done     <= prem_done_v;
      mon_hs_stab_errs       <= hs_stab_v;
      mon_post_hs_hold_errs  <= post_hold_v;
      mon_arvalid_errs       <= ar_err_v;
      mon_stale_done_r2_errs <= r2_stale_cnt_v;
    end if;
  end process;

  -- ---------------------------------------------------------------------------
  -- Stimulus & Sequencer Process (supports 1 or 2 back-to-back runs w/o reset)
  -- ---------------------------------------------------------------------------
  process
    procedure load_matrices(fname : in string) is
      file f : text;
      variable l : line;
      variable v : std_logic_vector(63 downto 0);
    begin
      file_open(f, fname, read_mode);
      for k in 0 to NUM_ELEMS - 1 loop
        readline(f, l);
        hread(l, v);
        memA(k) <= v;
      end loop;
      for k in 0 to NUM_ELEMS - 1 loop
        readline(f, l);
        hread(l, v);
        memB(k) <= v;
      end loop;
      file_close(f);
    end procedure;

    procedure emit_metric(r : in integer; key : in string; val : in integer) is
      variable l : line;
    begin
      write(l, string'("METRIC run=") & integer'image(r) &
               string'(" ") & key & string'("=") & integer'image(val));
      writeline(output, l);
    end procedure;

    variable timeout_v   : integer := 0;
    variable drain_v     : integer := 0;
    variable done_diff_v : integer := 0;
  begin
    -- Initial global reset & load Run 1 matrices
    rst        <= '1';
    start      <= '0';
    run_active <= '0';
    mon_reset  <= '1';
    mem_clear  <= '0';
    mem_dump   <= '0';
    run_id_sig <= 1;

    load_matrices("run1_ab.hex");

    wait for 100 ns;
    wait until rising_edge(clk);
    rst       <= '0';
    mon_reset <= '0';

    -- Wait 10 cycles after reset before issuing start pulse
    for i in 1 to 10 loop
      wait until rising_edge(clk);
    end loop;

    -- Execute RUNS consecutive runs without asserting global rst between runs
    for r in 1 to RUNS loop
      run_id_sig <= r;

      if r > 1 then
        -- Reload BRAM contents & re-poison AXI memory WITHOUT global reset
        load_matrices("run2_ab.hex");
        mem_clear <= '1';
        mon_reset <= '1';
        wait until rising_edge(clk);
        mem_clear <= '0';
        mon_reset <= '0';
        for i in 1 to 5 loop
          wait until rising_edge(clk);
        end loop;
      end if;

      -- Start accelerator (1-cycle pulse on matrix_partitioner_B.start)
      run_active <= '1';
      start      <= '1';
      wait until rising_edge(clk);
      start      <= '0';

      timeout_v := 0;
      drain_v   := 0;

      if EXPECT_DONE = 1 then
        -- Wait for done assertion or timeout
        while mon_done_seen = '0' and run_cyc_sig < MAX_CYCLES loop
          wait until rising_edge(clk);
        end loop;
        if mon_done_seen = '0' then
          timeout_v := 1;
          report "TB_TIMEOUT: done did not assert within MAX_CYCLES on Run " & integer'image(r) severity error;
        else
          -- Observe 20 extra cycles post-done for stability / stray bursts
          for i in 1 to 20 loop
            wait until rising_edge(clk);
          end loop;
        end if;
      else
        -- Error-injection run: wait for all 2500 beats & all B responses to retire, then drain
        while not (n_beats >= NUM_ELEMS and n_bursts > 0 and n_bresp >= n_bursts) and run_cyc_sig < MAX_CYCLES loop
          wait until rising_edge(clk);
        end loop;
        if run_cyc_sig >= MAX_CYCLES then
          timeout_v := 1;
          report "TB_TIMEOUT: AXI transactions did not complete within MAX_CYCLES on error Run " & integer'image(r) severity error;
        else
          while drain_v < DRAIN_WAIT_CYCLES loop
            wait until rising_edge(clk);
            drain_v := drain_v + 1;
          end loop;
        end if;
      end if;

      -- Stop active window & dump memory
      run_active <= '0';
      mem_dump   <= '1';
      wait until rising_edge(clk);
      mem_dump   <= '0';
      wait until rising_edge(clk);

      -- Emit structured metrics for this run
      emit_metric(r, "total_run_cycles",       run_cyc_sig);
      emit_metric(r, "block_pairs",            mon_block_pairs);
      emit_metric(r, "products",               mon_products);
      emit_metric(r, "output_blocks",          mon_output_blocks);
      emit_metric(r, "first_pair_cycle",       mon_first_pair_cyc);
      emit_metric(r, "last_pair_cycle",        mon_last_pair_cyc);
      emit_metric(r, "first_block_cycle",      mon_first_blk_cyc);
      emit_metric(r, "last_block_cycle",       mon_last_blk_cyc);
      emit_metric(r, "axi_bursts",             n_bursts);
      emit_metric(r, "axi_beats",              n_beats);
      emit_metric(r, "axi_bresp",              n_bresp);
      emit_metric(r, "axi_bresp_err",          n_bresp_err);
      emit_metric(r, "axi_len_min",            len_min);
      emit_metric(r, "axi_len_max",            len_max);
      emit_metric(r, "axi_max_outstanding",    max_out);
      if mon_done_seen = '1' then
        emit_metric(r, "done_asserted", 1);
        done_diff_v := mon_done_cyc - final_b_cycle;
      else
        emit_metric(r, "done_asserted", 0);
        done_diff_v := 0;
      end if;
      emit_metric(r, "done_cycle",             mon_done_cyc);
      emit_metric(r, "final_b_cycle",          final_b_cycle);
      emit_metric(r, "done_minus_final_b",     done_diff_v);
      if mon_run2_done_dropped = '1' then
        emit_metric(r, "run2_done_dropped", 1);
      else
        emit_metric(r, "run2_done_dropped", 0);
      end if;
      emit_metric(r, "run2_done_drop_cycle",   mon_run2_drop_cyc);
      emit_metric(r, "premature_done_errors",  mon_premature_done);
      emit_metric(r, "hs_stability_errors",    mon_hs_stab_errs);
      emit_metric(r, "post_hs_hold_errors",    mon_post_hs_hold_errs);
      emit_metric(r, "axi_proto_errors",       axi_proto_errs);
      emit_metric(r, "axi_oob_errors",         axi_oob_errs);
      emit_metric(r, "arvalid_errors",         mon_arvalid_errs);
      emit_metric(r, "stale_done_run2_errors", mon_stale_done_r2_errs);
      emit_metric(r, "timeout_hit",            timeout_v);
    end loop;

    finished <= true;
    wait;
  end process;

end architecture;
