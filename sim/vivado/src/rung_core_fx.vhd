-- =============================================================================
-- rung_core (fixed-point version, rung 9, 2 Dec 2026) -- Vivado/XSim copy of
-- tb_chain_fx.vhd: 16-bit Q8.8 values (partitioner v10, multiplier v3,
-- accumulator v3, writer v5). A and B are the Q8.8 hello data of tn_pkg
-- (axi_rd_mem_model_fx_v.vhd); C is 5000 bytes = 625 64-bit words and is
-- checked value by value against fx_c_expected. Compiled into library rung9.
-- Based on:
-- rung_core (two read ports version, rung 8)  --  Vivado/XSim copy of tb_chain_axi2.vhd
-- Partitioner v9 reads A through m_axi_rd and B through m_axi_rd2, each from
-- its own axi_rd_mem_model_v (same memory image).
-- Added 2 Dec 2026: RAM_INTERFACE (writer v4) has a 128-bit AXI write port and
-- writes into axi_mem_model128_v. Everything else as rung_core_axi.vhd:
-- TeraNova FPGA project, Kai Janssen, Nov 2026.
--
-- Partitioner v7 reads A and B itself through an AXI4 read master from
-- axi_rd_mem_model (PS DDR model, A at 0x0000, B at 0x5000); no BRAM model.
-- Same ports and same checks as the BRAM version (see rung_core_bram.vhd).
-- Compiled into library rung8.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library tn_common;
use tn_common.tn_pkg.all;

entity rung_core is
  generic (B_LATENCY : integer := 20);          -- AXI memory latency L (cycles)
  port (
    clk, rst, start : in  std_logic;
    busy       : out std_logic;                 -- '1' from start until done (= the PL run time)
    done_o     : out std_logic;                 -- RAM_INTERFACE done
    pl_cycles  : out integer;                   -- cycles counted so far (live), final = PL run time
    mult_busy  : out integer;                   -- cycles the multiplier was busy (not ready)
    blocks     : out integer;                   -- 5x5 output blocks handed to the writer
    t_done_ns  : out integer;                   -- simulation time (ns) at which done was seen
    checked    : out std_logic;                 -- '1' when the result check has finished
    errors     : out integer);                  -- wrong result words (0 = PASS)
end entity;

architecture sim of rung_core is

  signal done : std_logic := '0';
  signal done_v : std_logic_vector(0 downto 0);
  signal rst_n, dump, clear : std_logic := '0';
  signal awvalid, awready, wvalid, wready, wlast, bvalid, bready, arvalid : std_logic;
  signal awaddr : std_logic_vector(63 downto 0);
  signal awlen : std_logic_vector(7 downto 0);
  signal wdata : std_logic_vector(127 downto 0);
  signal wstrb : std_logic_vector(15 downto 0);
  signal awsize : std_logic_vector(2 downto 0);
  signal n_bursts, n_beats, len_min, len_max, max_out : integer;
  constant DATA_W : integer := 16;   -- Q8.8
  constant FRAC   : integer := 8;
  constant ACC_W  : integer := 48;
  signal outA, outB : std_logic_vector(25*DATA_W-1 downto 0);
  signal p_valid, p_ready : std_logic;
  type vd_arr is array (0 to 24) of std_logic_vector(DATA_W-1 downto 0);
  type va_arr is array (0 to 24) of std_logic_vector(ACC_W-1 downto 0);
  signal A, Bm, C : vd_arr;
  signal M : va_arr;
  signal m_valid, m_ready, c_valid, c_ready, ovf : std_logic;
  signal dout : std_logic_vector(25*DATA_W-1 downto 0);
  signal blocks_written : integer := 0;
  signal busy_i : std_logic := '0';
  signal rd_addr : integer := 0;
  signal rd_data : std_logic_vector(63 downto 0);
  signal r_arvalid, r_arready, r_rvalid, r_rready, r_rlast : std_logic;
  signal r_araddr : std_logic_vector(63 downto 0);
  signal r_arlen : std_logic_vector(7 downto 0);
  signal r_arsize : std_logic_vector(2 downto 0);
  signal r_arburst, r_rresp : std_logic_vector(1 downto 0);
  signal r_rdata : std_logic_vector(127 downto 0);
  signal n_rbursts, n_rbeats, max_rout : integer;
  signal r2_arvalid, r2_arready, r2_rvalid, r2_rready, r2_rlast : std_logic;
  signal r2_araddr : std_logic_vector(63 downto 0);
  signal r2_arlen : std_logic_vector(7 downto 0);
  signal r2_arsize : std_logic_vector(2 downto 0);
  signal r2_arburst, r2_rresp : std_logic_vector(1 downto 0);
  signal r2_rdata : std_logic_vector(127 downto 0);
  signal n_rbursts1, n_rbeats1, max_rout1, n_rbursts2, n_rbeats2, max_rout2 : integer := 0;
begin
  part : entity work.matrix_partitioner_B
    generic map (WORD_WIDTH => DATA_W)
    port map (clk => clk, rst => rst, start => start,
              a_base => x"0000000000000000", b_base => x"0000000000005000",
              m_axi_rd_ARVALID => r_arvalid, m_axi_rd_ARREADY => r_arready,
              m_axi_rd_ARADDR => r_araddr, m_axi_rd_ARLEN => r_arlen,
              m_axi_rd_ARSIZE => r_arsize, m_axi_rd_ARBURST => r_arburst,
              m_axi_rd_ARCACHE => open, m_axi_rd_ARPROT => open,
              m_axi_rd_RVALID => r_rvalid, m_axi_rd_RREADY => r_rready,
              m_axi_rd_RDATA => r_rdata, m_axi_rd_RLAST => r_rlast, m_axi_rd_RRESP => r_rresp,
              m_axi_rd2_ARVALID => r2_arvalid, m_axi_rd2_ARREADY => r2_arready,
              m_axi_rd2_ARADDR => r2_araddr, m_axi_rd2_ARLEN => r2_arlen,
              m_axi_rd2_ARSIZE => r2_arsize, m_axi_rd2_ARBURST => r2_arburst,
              m_axi_rd2_ARCACHE => open, m_axi_rd2_ARPROT => open,
              m_axi_rd2_RVALID => r2_rvalid, m_axi_rd2_RREADY => r2_rready,
              m_axi_rd2_RDATA => r2_rdata, m_axi_rd2_RLAST => r2_rlast, m_axi_rd2_RRESP => r2_rresp,
              data_out_A => outA, data_out_B => outB,
              valid => p_valid, ready => p_ready);

  rdmem : entity work.axi_rd_mem_model
    generic map (R_LATENCY => B_LATENCY)
    port map (clk => clk, rst => rst,
              arvalid => r_arvalid, arready => r_arready, araddr => r_araddr, arlen => r_arlen,
              arsize => r_arsize, arburst => r_arburst,
              rvalid => r_rvalid, rready => r_rready, rdata => r_rdata, rlast => r_rlast, rresp => r_rresp,
              n_rbursts => n_rbursts1, n_rbeats => n_rbeats1, max_rout => max_rout1);

  rdmem2 : entity work.axi_rd_mem_model
    generic map (R_LATENCY => B_LATENCY)
    port map (clk => clk, rst => rst,
              arvalid => r2_arvalid, arready => r2_arready, araddr => r2_araddr, arlen => r2_arlen,
              arsize => r2_arsize, arburst => r2_arburst,
              rvalid => r2_rvalid, rready => r2_rready, rdata => r2_rdata, rlast => r2_rlast, rresp => r2_rresp,
              n_rbursts => n_rbursts2, n_rbeats => n_rbeats2, max_rout => max_rout2);
  -- (the models' counter outputs are integer'low until their first clock edge)
  n_rbursts <= n_rbursts1 + n_rbursts2 when n_rbursts1 >= 0 and n_rbursts2 >= 0 else 0;
  n_rbeats  <= n_rbeats1 + n_rbeats2   when n_rbeats1 >= 0 and n_rbeats2 >= 0 else 0;
  max_rout  <= max_rout1 + max_rout2   when max_rout1 >= 0 and max_rout2 >= 0 else 0;

  m2pA : entity work.matrix_to_ports generic map (W => DATA_W) port map (M_in => outA,
    Out0=>A(0),Out1=>A(1),Out2=>A(2),Out3=>A(3),Out4=>A(4),Out5=>A(5),Out6=>A(6),Out7=>A(7),Out8=>A(8),Out9=>A(9),
    Out10=>A(10),Out11=>A(11),Out12=>A(12),Out13=>A(13),Out14=>A(14),Out15=>A(15),Out16=>A(16),Out17=>A(17),Out18=>A(18),Out19=>A(19),
    Out20=>A(20),Out21=>A(21),Out22=>A(22),Out23=>A(23),Out24=>A(24));
  m2pB : entity work.matrix_to_ports generic map (W => DATA_W) port map (M_in => outB,
    Out0=>Bm(0),Out1=>Bm(1),Out2=>Bm(2),Out3=>Bm(3),Out4=>Bm(4),Out5=>Bm(5),Out6=>Bm(6),Out7=>Bm(7),Out8=>Bm(8),Out9=>Bm(9),
    Out10=>Bm(10),Out11=>Bm(11),Out12=>Bm(12),Out13=>Bm(13),Out14=>Bm(14),Out15=>Bm(15),Out16=>Bm(16),Out17=>Bm(17),Out18=>Bm(18),Out19=>Bm(19),
    Out20=>Bm(20),Out21=>Bm(21),Out22=>Bm(22),Out23=>Bm(23),Out24=>Bm(24));

  mm : entity work.MatMul5x5_PAR_IF generic map (DATA_W => DATA_W, FRAC => FRAC, ACC_W => ACC_W) port map (clk => clk, rst => rst,
    A0=>A(0),A1=>A(1),A2=>A(2),A3=>A(3),A4=>A(4),A5=>A(5),A6=>A(6),A7=>A(7),A8=>A(8),A9=>A(9),
    A10=>A(10),A11=>A(11),A12=>A(12),A13=>A(13),A14=>A(14),A15=>A(15),A16=>A(16),A17=>A(17),A18=>A(18),A19=>A(19),
    A20=>A(20),A21=>A(21),A22=>A(22),A23=>A(23),A24=>A(24),
    B0=>Bm(0),B1=>Bm(1),B2=>Bm(2),B3=>Bm(3),B4=>Bm(4),B5=>Bm(5),B6=>Bm(6),B7=>Bm(7),B8=>Bm(8),B9=>Bm(9),
    B10=>Bm(10),B11=>Bm(11),B12=>Bm(12),B13=>Bm(13),B14=>Bm(14),B15=>Bm(15),B16=>Bm(16),B17=>Bm(17),B18=>Bm(18),B19=>Bm(19),
    B20=>Bm(20),B21=>Bm(21),B22=>Bm(22),B23=>Bm(23),B24=>Bm(24),
    valid => p_valid, ready => p_ready,
    C0=>M(0),C1=>M(1),C2=>M(2),C3=>M(3),C4=>M(4),C5=>M(5),C6=>M(6),C7=>M(7),C8=>M(8),C9=>M(9),
    C10=>M(10),C11=>M(11),C12=>M(12),C13=>M(13),C14=>M(14),C15=>M(15),C16=>M(16),C17=>M(17),C18=>M(18),C19=>M(19),
    C20=>M(20),C21=>M(21),C22=>M(22),C23=>M(23),C24=>M(24),
    C_valid => m_valid, C_ready => m_ready);

  acc : entity work.MatMul5x5_Accumulator generic map (NUM_ACCUMULATIONS => 10, DATA_W => DATA_W, FRAC => FRAC, ACC_W => ACC_W)
    port map (clk => clk, rst => rst,
    A0=>M(0),A1=>M(1),A2=>M(2),A3=>M(3),A4=>M(4),A5=>M(5),A6=>M(6),A7=>M(7),A8=>M(8),A9=>M(9),
    A10=>M(10),A11=>M(11),A12=>M(12),A13=>M(13),A14=>M(14),A15=>M(15),A16=>M(16),A17=>M(17),A18=>M(18),A19=>M(19),
    A20=>M(20),A21=>M(21),A22=>M(22),A23=>M(23),A24=>M(24),
    valid => m_valid, ready => m_ready,
    C0=>C(0),C1=>C(1),C2=>C(2),C3=>C(3),C4=>C(4),C5=>C(5),C6=>C(6),C7=>C(7),C8=>C(8),C9=>C(9),
    C10=>C(10),C11=>C(11),C12=>C(12),C13=>C(13),C14=>C(14),C15=>C(15),C16=>C(16),C17=>C(17),C18=>C(18),C19=>C(19),
    C20=>C(20),C21=>C(21),C22=>C(22),C23=>C(23),C24=>C(24),
    C_valid => c_valid, C_ready => c_ready, overflow => ovf);

  -- ilconcat: In0 is the least significant word
  gen_cat : for e in 0 to 24 generate
    dout(DATA_W*e+DATA_W-1 downto DATA_W*e) <= C(e);
  end generate;

  -- REAL RAM_INTERFACE (HLS RTL), ap_fifo input = accumulator handshake
  rst_n <= not rst;
  ri : entity work.RAM_INTERFACE
    generic map (DATA_W => DATA_W)
    port map (ap_clk => clk, ap_rst_n => rst_n,
      m_axi_gmem_AWVALID => awvalid, m_axi_gmem_AWREADY => awready, m_axi_gmem_AWADDR => awaddr,
      m_axi_gmem_AWID => open, m_axi_gmem_AWLEN => awlen, m_axi_gmem_AWSIZE => awsize, m_axi_gmem_AWBURST => open,
      m_axi_gmem_AWLOCK => open, m_axi_gmem_AWCACHE => open, m_axi_gmem_AWPROT => open, m_axi_gmem_AWQOS => open,
      m_axi_gmem_AWREGION => open, m_axi_gmem_AWUSER => open,
      m_axi_gmem_WVALID => wvalid, m_axi_gmem_WREADY => wready, m_axi_gmem_WDATA => wdata,
      m_axi_gmem_WSTRB => wstrb, m_axi_gmem_WLAST => wlast, m_axi_gmem_WID => open, m_axi_gmem_WUSER => open,
      m_axi_gmem_ARVALID => arvalid, m_axi_gmem_ARREADY => '1', m_axi_gmem_ARADDR => open,
      m_axi_gmem_ARID => open, m_axi_gmem_ARLEN => open, m_axi_gmem_ARSIZE => open, m_axi_gmem_ARBURST => open,
      m_axi_gmem_ARLOCK => open, m_axi_gmem_ARCACHE => open, m_axi_gmem_ARPROT => open, m_axi_gmem_ARQOS => open,
      m_axi_gmem_ARREGION => open, m_axi_gmem_ARUSER => open,
      m_axi_gmem_RVALID => '0', m_axi_gmem_RREADY => open, m_axi_gmem_RDATA => (others => '0'),
      m_axi_gmem_RLAST => '0', m_axi_gmem_RID => "0", m_axi_gmem_RUSER => "0", m_axi_gmem_RRESP => "00",
      m_axi_gmem_BVALID => bvalid, m_axi_gmem_BREADY => bready, m_axi_gmem_BRESP => "00",
      m_axi_gmem_BID => "0", m_axi_gmem_BUSER => "0",
      DDR => (others => '0'),
      data_dout => dout, data_empty_n => c_valid, data_read => c_ready,
      done => done_v);
  done <= done_v(0);

  mem : entity work.axi_mem_model128_v
    generic map (WORDS => N*N*DATA_W/64, B_LATENCY => B_LATENCY, W_STALL_N => 0)
    port map (clk => clk, rst => rst,
      awvalid => awvalid, awready => awready, awaddr => awaddr, awlen => awlen, awsize => awsize,
      wvalid => wvalid, wready => wready, wdata => wdata, wstrb => wstrb, wlast => wlast,
      bvalid => bvalid, bready => bready,
      dump => dump, clear => clear, n_bursts => n_bursts, n_beats => n_beats,
      len_min => len_min, len_max => len_max, max_outstanding => max_out,
      rd_addr => rd_addr, rd_data => rd_data);


  -- count accepted output blocks (handshake on the ap_fifo input)
  process(clk) begin
    if rising_edge(clk) then
      if c_valid = '1' and c_ready = '1' then blocks_written <= blocks_written + 1; end if;
      if arvalid = '1' then report "unexpected AXI read" severity error; end if;
    end if;
  end process;
  blocks <= blocks_written;
  busy   <= busy_i;
  done_o <= done;

  -- multiplier utilisation: cycles in which the multiplier is not ready (busy)
  process(clk)
    variable nb : integer := 0;
  begin
    if rising_edge(clk) then
      if busy_i = '1' and p_ready = '0' then nb := nb + 1; end if;
      mult_busy <= nb;
    end if;
  end process;

  -- PL run time: counted exactly like tb_chain_rtl (start pulse -> done),
  -- then the 2500 result words are read back from the memory model and checked.
  process
    variable cnt, err, k, w : integer := 0;   -- (not 'n': VHDL is case-insensitive, N is the matrix size)
  begin
    pl_cycles <= 0; errors <= 0; checked <= '0'; t_done_ns <= 0;
    wait until rising_edge(clk) and start = '1';
    busy_i <= '1';
    while done = '0' and cnt < 400000 loop
      wait until rising_edge(clk);
      cnt := cnt + 1;
      pl_cycles <= cnt;
    end loop;
    busy_i <= '0';
    t_done_ns <= now / 1 ns;
    -- wait a while to make sure no extra (duplicate) blocks arrive
    w := 0;
    while w <= 3000 loop wait until rising_edge(clk); w := w + 1; end loop;
    -- read back and check C = A x B, four Q8.8 values per 64-bit word
    k := 0;
    while k < N*N loop
      rd_addr <= k / 4;
      wait until rising_edge(clk);
      wait until rising_edge(clk);
      if to_integer(signed(rd_data(16*(k mod 4)+15 downto 16*(k mod 4)))) /= fx_c_expected(k) then
        if err < 5 then
          report "result value " & integer'image(k) & " is wrong" severity error;
        end if;
        err := err + 1;
      end if;
      k := k + 1;
    end loop;
    if ovf /= '0' then
      report "overflow flag set, but no value of the hello data saturates" severity error;
      err := err + 1;
    end if;
    if blocks_written /= 100 then
      report integer'image(blocks_written) & " output blocks instead of 100" severity error;
      err := err + 1;
    end if;
    errors <= err;
    checked <= '1';
    wait;
  end process;
end architecture;
