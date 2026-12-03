-- =============================================================================
-- tb_teranova_core  --  testbench for the BOARD top hdl/rung9/teranova_core.vhd
-- TeraNova FPGA project, final branch (3 Dec 2026). Run with sim/final/run_final.py.
--
-- Same test as sim/tb_chain_fx.vhd (ladder step 9), but on the exact files that
-- go into the block design, and with the REAL board addresses:
--   A at 0x8_0000_0000 + A_OFF, B at 0x8_0000_0000 + B_OFF, C at 0x8_0000_0000 + C_OFF
--   (defaults 0x0000 / 0x5000 / 0xA000 = A_BASE / B_BASE / C_BASE of the block design)
-- The memory models only look at the low address bits, so this testbench checks
-- every AXI address itself on all 64 bits before it hands the OFFSET to a model:
--   * port A only reads inside A, port B only inside B, port C only writes inside
--     C (+ at most 8 bytes after it, which must have their byte strobes off)
--   * no burst crosses a 4 KB boundary (checked on the real address)
--   * ARSIZE/AWSIZE = 16 bytes, INCR bursts, 16-byte aligned
-- The write model is larger than C (1152 words), so a write with strobes on
-- before or after C shows up as a non-zero word outside C (run_final.py).
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_teranova_core is
  generic (B_LATENCY : integer := 20;      -- read and write latency of the memory (cycles)
           W_STALL_N : integer := 0;       -- 0 = WREADY always high; n = low every n-th cycle
           RUNS      : integer := 1;       -- 2 = second run without reset
           A_OFF     : integer := 16#0000#;
           B_OFF     : integer := 16#5000#;
           C_OFF     : integer := 16#A000#);
end entity;

architecture sim of tb_teranova_core is
  constant REGION : unsigned(63 downto 0) := x"0000000800000000";   -- PS DDR high
  constant A_BYTES : integer := 5000;     -- 2500 x 2 bytes
  constant C_WORDS : integer := 1152;     -- up to 512 words before C, 625 words of C, spare after

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal start : std_logic := '0';
  signal finished : boolean := false;

  signal a_base, b_base, c_base : std_logic_vector(63 downto 0);

  -- core side of the three AXI ports
  signal a_arvalid, a_arready, a_rvalid, a_rready, a_rlast : std_logic;
  signal a_araddr : std_logic_vector(63 downto 0);
  signal a_arlen : std_logic_vector(7 downto 0);
  signal a_arsize, a_arprot : std_logic_vector(2 downto 0);
  signal a_arburst, a_rresp : std_logic_vector(1 downto 0);
  signal a_arcache : std_logic_vector(3 downto 0);
  signal a_rdata : std_logic_vector(127 downto 0);
  signal b_arvalid, b_arready, b_rvalid, b_rready, b_rlast : std_logic;
  signal b_araddr : std_logic_vector(63 downto 0);
  signal b_arlen : std_logic_vector(7 downto 0);
  signal b_arsize, b_arprot : std_logic_vector(2 downto 0);
  signal b_arburst, b_rresp : std_logic_vector(1 downto 0);
  signal b_arcache : std_logic_vector(3 downto 0);
  signal b_rdata : std_logic_vector(127 downto 0);
  signal c_awvalid, c_awready, c_wvalid, c_wready, c_wlast, c_bvalid, c_bready : std_logic;
  signal c_awaddr : std_logic_vector(63 downto 0);
  signal c_awlen : std_logic_vector(7 downto 0);
  signal c_awsize, c_awprot : std_logic_vector(2 downto 0);
  signal c_awburst, c_bresp : std_logic_vector(1 downto 0);
  signal c_awcache : std_logic_vector(3 downto 0);
  signal c_wdata : std_logic_vector(127 downto 0);
  signal c_wstrb : std_logic_vector(15 downto 0);
  signal done_v : std_logic_vector(0 downto 0);
  signal done, ovf : std_logic;
  signal p_valid, p_ready, k_valid, k_ready : std_logic;

  -- model side (offsets)
  signal a_mdl, b_mdl, c_mdl : std_logic_vector(63 downto 0);

  signal dump, clear : std_logic := '0';
  signal n_bursts, n_beats, len_min, len_max, max_out : integer;
  signal n_rbursts1, n_rbeats1, max_rout1, n_rbursts2, n_rbeats2, max_rout2 : integer := 0;
  signal blocks_written, pairs : integer := 0;
  signal addr_errors : integer := 0;
  signal cycles : integer := 0;
  signal win : std_logic := '0';
  signal first_pair, last_block : integer := 0;
begin
  clk <= not clk after 5 ns when not finished;

  a_base <= std_logic_vector(REGION + to_unsigned(A_OFF, 64));
  b_base <= std_logic_vector(REGION + to_unsigned(B_OFF, 64));
  c_base <= std_logic_vector(REGION + to_unsigned(C_OFF, 64));

  dut : entity work.teranova_core
    port map (clk => clk, rst => rst, start => start,
      a_base => a_base, b_base => b_base, c_base => c_base,
      m_axi_a_ARVALID => a_arvalid, m_axi_a_ARREADY => a_arready, m_axi_a_ARADDR => a_araddr,
      m_axi_a_ARLEN => a_arlen, m_axi_a_ARSIZE => a_arsize, m_axi_a_ARBURST => a_arburst,
      m_axi_a_ARCACHE => a_arcache, m_axi_a_ARPROT => a_arprot,
      m_axi_a_RVALID => a_rvalid, m_axi_a_RREADY => a_rready, m_axi_a_RDATA => a_rdata,
      m_axi_a_RLAST => a_rlast, m_axi_a_RRESP => a_rresp,
      m_axi_b_ARVALID => b_arvalid, m_axi_b_ARREADY => b_arready, m_axi_b_ARADDR => b_araddr,
      m_axi_b_ARLEN => b_arlen, m_axi_b_ARSIZE => b_arsize, m_axi_b_ARBURST => b_arburst,
      m_axi_b_ARCACHE => b_arcache, m_axi_b_ARPROT => b_arprot,
      m_axi_b_RVALID => b_rvalid, m_axi_b_RREADY => b_rready, m_axi_b_RDATA => b_rdata,
      m_axi_b_RLAST => b_rlast, m_axi_b_RRESP => b_rresp,
      m_axi_c_AWVALID => c_awvalid, m_axi_c_AWREADY => c_awready, m_axi_c_AWADDR => c_awaddr,
      m_axi_c_AWLEN => c_awlen, m_axi_c_AWSIZE => c_awsize, m_axi_c_AWBURST => c_awburst,
      m_axi_c_AWCACHE => c_awcache, m_axi_c_AWPROT => c_awprot,
      m_axi_c_WVALID => c_wvalid, m_axi_c_WREADY => c_wready, m_axi_c_WDATA => c_wdata,
      m_axi_c_WSTRB => c_wstrb, m_axi_c_WLAST => c_wlast,
      m_axi_c_BVALID => c_bvalid, m_axi_c_BREADY => c_bready, m_axi_c_BRESP => c_bresp,
      done => done_v, overflow => ovf,
      dbg_pair_valid => p_valid, dbg_pair_ready => p_ready,
      dbg_block_valid => k_valid, dbg_block_ready => k_ready);
  done <= done_v(0);

  -- ---------------------------------------------------------------------------
  -- address checks on the full 64-bit addresses, then offsets for the models
  -- ---------------------------------------------------------------------------
  a_mdl <= std_logic_vector(unsigned(a_araddr) - REGION);           -- model: A at A_OFF
  b_mdl <= std_logic_vector(unsigned(b_araddr) - REGION);           -- model: B at B_OFF
  -- write model: offset from the 4 KB page of C, so its own 4 KB check stays exact;
  -- C then starts (C_OFF mod 4096) bytes into the model memory
  c_mdl <= std_logic_vector(unsigned(c_awaddr) - (unsigned(c_base) and x"FFFFFFFFFFFFF000"));

  process(clk)
    variable e : integer := 0;
    procedure chk(ok : boolean; msg : string) is
    begin
      if not ok then report "ADDRESS ERROR: " & msg severity error; e := e + 1; end if;
    end procedure;
    variable lo, hi, len : unsigned(63 downto 0);
  begin
    if rising_edge(clk) then
      if a_arvalid = '1' and a_arready = '1' then
        len := resize(unsigned(a_arlen), 64) + 1;
        lo := unsigned(a_araddr); hi := lo + shift_left(len, 4);
        chk(lo >= unsigned(a_base) and hi <= unsigned(a_base) + 5008, "port A reads outside A");
        chk(to_integer(unsigned(a_araddr(11 downto 4))) + to_integer(unsigned(a_arlen)) < 256, "port A burst crosses 4 KB");
        chk(a_araddr(3 downto 0) = "0000" and a_arsize = "100" and a_arburst = "01", "port A size/burst/alignment");
      end if;
      if b_arvalid = '1' and b_arready = '1' then
        len := resize(unsigned(b_arlen), 64) + 1;
        lo := unsigned(b_araddr); hi := lo + shift_left(len, 4);
        chk(lo >= unsigned(b_base) and hi <= unsigned(b_base) + 5008, "port B reads outside B");
        chk(to_integer(unsigned(b_araddr(11 downto 4))) + to_integer(unsigned(b_arlen)) < 256, "port B burst crosses 4 KB");
        chk(b_araddr(3 downto 0) = "0000" and b_arsize = "100" and b_arburst = "01", "port B size/burst/alignment");
      end if;
      if c_awvalid = '1' and c_awready = '1' then
        len := resize(unsigned(c_awlen), 64) + 1;
        lo := unsigned(c_awaddr); hi := lo + shift_left(len, 4);
        chk(lo >= unsigned(c_base) and hi <= unsigned(c_base) + 5008, "port C writes outside C");
        chk(to_integer(unsigned(c_awaddr(11 downto 4))) + to_integer(unsigned(c_awlen)) < 256, "port C burst crosses 4 KB");
        chk(c_awaddr(3 downto 0) = "0000" and c_awsize = "100" and c_awburst = "01", "port C size/burst/alignment");
      end if;
      addr_errors <= e;
    end if;
  end process;

  rdA : entity work.axi_rd_mem_model
    generic map (A_BASE => A_OFF, B_BASE => B_OFF, R_LATENCY => B_LATENCY)
    port map (clk => clk, rst => rst,
              arvalid => a_arvalid, arready => a_arready, araddr => a_mdl, arlen => a_arlen,
              arsize => a_arsize, arburst => a_arburst,
              rvalid => a_rvalid, rready => a_rready, rdata => a_rdata, rlast => a_rlast, rresp => a_rresp,
              n_rbursts => n_rbursts1, n_rbeats => n_rbeats1, max_rout => max_rout1);
  rdB : entity work.axi_rd_mem_model
    generic map (A_BASE => A_OFF, B_BASE => B_OFF, R_LATENCY => B_LATENCY)
    port map (clk => clk, rst => rst,
              arvalid => b_arvalid, arready => b_arready, araddr => b_mdl, arlen => b_arlen,
              arsize => b_arsize, arburst => b_arburst,
              rvalid => b_rvalid, rready => b_rready, rdata => b_rdata, rlast => b_rlast, rresp => b_rresp,
              n_rbursts => n_rbursts2, n_rbeats => n_rbeats2, max_rout => max_rout2);

  c_bresp <= "00";
  mem : entity work.axi_mem_model128
    generic map (WORDS => C_WORDS, B_LATENCY => B_LATENCY, W_STALL_N => W_STALL_N)
    port map (clk => clk, rst => rst,
      awvalid => c_awvalid, awready => c_awready, awaddr => c_mdl, awlen => c_awlen, awsize => c_awsize,
      wvalid => c_wvalid, wready => c_wready, wdata => c_wdata, wstrb => c_wstrb, wlast => c_wlast,
      bvalid => c_bvalid, bready => c_bready,
      dump => dump, clear => clear, n_bursts => n_bursts, n_beats => n_beats,
      len_min => len_min, len_max => len_max, max_outstanding => max_out);

  -- count block pairs and finished blocks; their first / last cycle
  process(clk)
    variable cyc : integer := 0;
  begin
    if rising_edge(clk) then
      if win = '1' then cyc := cyc + 1; end if;
      if p_valid = '1' and p_ready = '1' then
        pairs <= pairs + 1;
        if pairs = 0 then first_pair <= cyc; end if;
      end if;
      if k_valid = '1' and k_ready = '1' then
        blocks_written <= blocks_written + 1;
        last_block <= cyc;
      end if;
    end if;
  end process;

  -- stimulus
  process
    variable cycles2 : integer := 0;
    variable l : line;
  begin
    rst <= '1';
    wait for 100 ns;
    wait until rising_edge(clk);
    rst <= '0';
    wait for 50 ns;
    wait until rising_edge(clk);
    start <= '1';
    win <= '1';
    wait until rising_edge(clk);
    start <= '0';
    while done = '0' and cycles < 400000 loop
      wait until rising_edge(clk);
      cycles <= cycles + 1;
    end loop;
    win <= '0';
    for k in 0 to 3000 loop wait until rising_edge(clk); end loop;
    report "blocks_written=" & integer'image(blocks_written) & " cycles=" & integer'image(cycles)
           & " done=" & std_logic'image(done);
    if RUNS = 2 then
      clear <= '1'; wait until rising_edge(clk); clear <= '0';
      for k in 0 to 99 loop wait until rising_edge(clk); end loop;
      start <= '1'; wait until rising_edge(clk); start <= '0';
      cycles2 := 0;
      while done = '1' and cycles2 < 400000 loop wait until rising_edge(clk); cycles2 := cycles2 + 1; end loop;
      while done = '0' and cycles2 < 400000 loop wait until rising_edge(clk); cycles2 := cycles2 + 1; end loop;
      for k in 0 to 3000 loop wait until rising_edge(clk); end loop;
      report "run2 blocks_total=" & integer'image(blocks_written) & " run2_cycles=" & integer'image(cycles2)
             & " done=" & std_logic'image(done);
    end if;
    write(l, string'("PERF first_pair_cycle=") & integer'image(first_pair)); writeline(output, l);
    write(l, string'("PERF block_pairs=") & integer'image(pairs)); writeline(output, l);
    write(l, string'("PERF last_block_accepted_cycle=") & integer'image(last_block)); writeline(output, l);
    write(l, string'("PERF axi_bursts=") & integer'image(n_bursts)); writeline(output, l);
    write(l, string'("PERF axi_beats=") & integer'image(n_beats)); writeline(output, l);
    write(l, string'("PERF axi_max_outstanding=") & integer'image(max_out)); writeline(output, l);
    write(l, string'("PERF axi_read_bursts_a=") & integer'image(n_rbursts1)); writeline(output, l);
    write(l, string'("PERF axi_read_beats_a=") & integer'image(n_rbeats1)); writeline(output, l);
    write(l, string'("PERF axi_read_bursts_b=") & integer'image(n_rbursts2)); writeline(output, l);
    write(l, string'("PERF axi_read_beats_b=") & integer'image(n_rbeats2)); writeline(output, l);
    write(l, string'("PERF address_errors=") & integer'image(addr_errors)); writeline(output, l);
    write(l, string'("PERF overflow=") & integer'image(std_logic'pos(ovf) - 2)); writeline(output, l);
    dump <= '1'; wait until rising_edge(clk); dump <= '0'; wait until rising_edge(clk);
    finished <= true;
    wait;
  end process;
end architecture;
