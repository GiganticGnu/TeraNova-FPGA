-- =============================================================================
-- teranova_core  --  the complete rung-9 PL data path as ONE block (board top)
-- TeraNova FPGA project, final branch (3 Dec 2026).
--
-- Used in the block design as ONE RTL module reference (scripts/final_rung9_bd.tcl).
-- It contains exactly the chain that was simulated in sim/tb_chain_fx.vhd
-- (ladder step 9_fixed_point: 1402 cycles at L = 20, bit-exact):
--
--   tn_partitioner_v10 --> 2 x tn_m2p --> tn_matmul_v3 --> tn_acc_v3 --> tn_writer_v5
--     (reads A on m_axi_a,                (125 products,   (Q8.8 round   (writes C on
--      B on m_axi_b, 8 values             a pair/cycle)    + saturate)   m_axi_c, raises
--      per 128-bit beat)                                                  'done' after the
--                                                                         last response)
-- Wiring the five blocks here, in RTL, instead of in the block design means the
-- block design only has to connect this one cell (no 400/1200-bit buses, no
-- ilconcat), and this file can be simulated as it is (sim/final/).
--
-- Numbers: A, B, C are signed Q8.8 (16 bit, 8 fraction bits), row major, 50x50,
-- packed 8 per 128-bit beat (value k at byte 2k: an int16_t array in C).
-- a_base, b_base, c_base: byte addresses, 16-byte aligned (4 KB aligned is best).
-- start: a pulse (toggle2pulse). done: '1' after the last write response of C,
-- stays '1' until the next run writes its first block (rising edge = interrupt).
-- overflow: sticky, '1' once any value of C was saturated since reset.
-- dbg_*: the two internal handshakes, for an ILA.
-- Plain VHDL (VHDL-93): Vivado does not accept VHDL-2008 as a module-reference top.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity teranova_core is
  port (
    clk    : in  std_logic;
    rst    : in  std_logic;                       -- synchronous, active high
    start  : in  std_logic;                       -- start pulse
    a_base : in  std_logic_vector(63 downto 0);   -- byte address of A
    b_base : in  std_logic_vector(63 downto 0);   -- byte address of B
    c_base : in  std_logic_vector(63 downto 0);   -- byte address of C
    -- AXI4 read master for A (128 bit, single ID)
    m_axi_a_ARVALID : out std_logic;
    m_axi_a_ARREADY : in  std_logic;
    m_axi_a_ARADDR  : out std_logic_vector(63 downto 0);
    m_axi_a_ARLEN   : out std_logic_vector(7 downto 0);
    m_axi_a_ARSIZE  : out std_logic_vector(2 downto 0);
    m_axi_a_ARBURST : out std_logic_vector(1 downto 0);
    m_axi_a_ARCACHE : out std_logic_vector(3 downto 0);
    m_axi_a_ARPROT  : out std_logic_vector(2 downto 0);
    m_axi_a_RVALID  : in  std_logic;
    m_axi_a_RREADY  : out std_logic;
    m_axi_a_RDATA   : in  std_logic_vector(127 downto 0);
    m_axi_a_RLAST   : in  std_logic;
    m_axi_a_RRESP   : in  std_logic_vector(1 downto 0);
    -- AXI4 read master for B (128 bit, single ID)
    m_axi_b_ARVALID : out std_logic;
    m_axi_b_ARREADY : in  std_logic;
    m_axi_b_ARADDR  : out std_logic_vector(63 downto 0);
    m_axi_b_ARLEN   : out std_logic_vector(7 downto 0);
    m_axi_b_ARSIZE  : out std_logic_vector(2 downto 0);
    m_axi_b_ARBURST : out std_logic_vector(1 downto 0);
    m_axi_b_ARCACHE : out std_logic_vector(3 downto 0);
    m_axi_b_ARPROT  : out std_logic_vector(2 downto 0);
    m_axi_b_RVALID  : in  std_logic;
    m_axi_b_RREADY  : out std_logic;
    m_axi_b_RDATA   : in  std_logic_vector(127 downto 0);
    m_axi_b_RLAST   : in  std_logic;
    m_axi_b_RRESP   : in  std_logic_vector(1 downto 0);
    -- AXI4 write master for C (128 bit, single ID)
    m_axi_c_AWVALID : out std_logic;
    m_axi_c_AWREADY : in  std_logic;
    m_axi_c_AWADDR  : out std_logic_vector(63 downto 0);
    m_axi_c_AWLEN   : out std_logic_vector(7 downto 0);
    m_axi_c_AWSIZE  : out std_logic_vector(2 downto 0);
    m_axi_c_AWBURST : out std_logic_vector(1 downto 0);
    m_axi_c_AWCACHE : out std_logic_vector(3 downto 0);
    m_axi_c_AWPROT  : out std_logic_vector(2 downto 0);
    m_axi_c_WVALID  : out std_logic;
    m_axi_c_WREADY  : in  std_logic;
    m_axi_c_WDATA   : out std_logic_vector(127 downto 0);
    m_axi_c_WSTRB   : out std_logic_vector(15 downto 0);
    m_axi_c_WLAST   : out std_logic;
    m_axi_c_BVALID  : in  std_logic;
    m_axi_c_BREADY  : out std_logic;
    m_axi_c_BRESP   : in  std_logic_vector(1 downto 0);
    -- status
    done     : out std_logic_vector(0 downto 0);  -- to GPIO channel 2, pl_ps_irq0
    overflow : out std_logic;
    dbg_pair_valid  : out std_logic;              -- partitioner -> multiplier
    dbg_pair_ready  : out std_logic;
    dbg_block_valid : out std_logic;              -- accumulator -> writer
    dbg_block_ready : out std_logic
  );
  -- ---------------- interface attributes for the Vivado block design --------
  attribute X_INTERFACE_INFO      : string;
  attribute X_INTERFACE_PARAMETER : string;
  attribute X_INTERFACE_INFO      of clk : signal is "xilinx.com:signal:clock:1.0 clk CLK";
  attribute X_INTERFACE_PARAMETER of clk : signal is "ASSOCIATED_BUSIF m_axi_a:m_axi_b:m_axi_c, ASSOCIATED_RESET rst";
  attribute X_INTERFACE_INFO      of rst : signal is "xilinx.com:signal:reset:1.0 rst RST";
  attribute X_INTERFACE_PARAMETER of rst : signal is "POLARITY ACTIVE_HIGH";
  attribute X_INTERFACE_INFO of m_axi_a_ARVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARVALID";
  attribute X_INTERFACE_INFO of m_axi_a_ARREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARREADY";
  attribute X_INTERFACE_INFO of m_axi_a_ARADDR : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARADDR";
  attribute X_INTERFACE_INFO of m_axi_a_ARLEN : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARLEN";
  attribute X_INTERFACE_INFO of m_axi_a_ARSIZE : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARSIZE";
  attribute X_INTERFACE_INFO of m_axi_a_ARBURST : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARBURST";
  attribute X_INTERFACE_INFO of m_axi_a_ARCACHE : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARCACHE";
  attribute X_INTERFACE_INFO of m_axi_a_ARPROT : signal is "xilinx.com:interface:aximm:1.0 m_axi_a ARPROT";
  attribute X_INTERFACE_INFO of m_axi_a_RVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_a RVALID";
  attribute X_INTERFACE_INFO of m_axi_a_RREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_a RREADY";
  attribute X_INTERFACE_INFO of m_axi_a_RDATA : signal is "xilinx.com:interface:aximm:1.0 m_axi_a RDATA";
  attribute X_INTERFACE_INFO of m_axi_a_RLAST : signal is "xilinx.com:interface:aximm:1.0 m_axi_a RLAST";
  attribute X_INTERFACE_INFO of m_axi_a_RRESP : signal is "xilinx.com:interface:aximm:1.0 m_axi_a RRESP";
  attribute X_INTERFACE_INFO of m_axi_b_ARVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARVALID";
  attribute X_INTERFACE_INFO of m_axi_b_ARREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARREADY";
  attribute X_INTERFACE_INFO of m_axi_b_ARADDR : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARADDR";
  attribute X_INTERFACE_INFO of m_axi_b_ARLEN : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARLEN";
  attribute X_INTERFACE_INFO of m_axi_b_ARSIZE : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARSIZE";
  attribute X_INTERFACE_INFO of m_axi_b_ARBURST : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARBURST";
  attribute X_INTERFACE_INFO of m_axi_b_ARCACHE : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARCACHE";
  attribute X_INTERFACE_INFO of m_axi_b_ARPROT : signal is "xilinx.com:interface:aximm:1.0 m_axi_b ARPROT";
  attribute X_INTERFACE_INFO of m_axi_b_RVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_b RVALID";
  attribute X_INTERFACE_INFO of m_axi_b_RREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_b RREADY";
  attribute X_INTERFACE_INFO of m_axi_b_RDATA : signal is "xilinx.com:interface:aximm:1.0 m_axi_b RDATA";
  attribute X_INTERFACE_INFO of m_axi_b_RLAST : signal is "xilinx.com:interface:aximm:1.0 m_axi_b RLAST";
  attribute X_INTERFACE_INFO of m_axi_b_RRESP : signal is "xilinx.com:interface:aximm:1.0 m_axi_b RRESP";
  attribute X_INTERFACE_INFO of m_axi_c_AWVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWVALID";
  attribute X_INTERFACE_INFO of m_axi_c_AWREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWREADY";
  attribute X_INTERFACE_INFO of m_axi_c_AWADDR : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWADDR";
  attribute X_INTERFACE_INFO of m_axi_c_AWLEN : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWLEN";
  attribute X_INTERFACE_INFO of m_axi_c_AWSIZE : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWSIZE";
  attribute X_INTERFACE_INFO of m_axi_c_AWBURST : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWBURST";
  attribute X_INTERFACE_INFO of m_axi_c_AWCACHE : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWCACHE";
  attribute X_INTERFACE_INFO of m_axi_c_AWPROT : signal is "xilinx.com:interface:aximm:1.0 m_axi_c AWPROT";
  attribute X_INTERFACE_INFO of m_axi_c_WVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_c WVALID";
  attribute X_INTERFACE_INFO of m_axi_c_WREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_c WREADY";
  attribute X_INTERFACE_INFO of m_axi_c_WDATA : signal is "xilinx.com:interface:aximm:1.0 m_axi_c WDATA";
  attribute X_INTERFACE_INFO of m_axi_c_WSTRB : signal is "xilinx.com:interface:aximm:1.0 m_axi_c WSTRB";
  attribute X_INTERFACE_INFO of m_axi_c_WLAST : signal is "xilinx.com:interface:aximm:1.0 m_axi_c WLAST";
  attribute X_INTERFACE_INFO of m_axi_c_BVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_c BVALID";
  attribute X_INTERFACE_INFO of m_axi_c_BREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_c BREADY";
  attribute X_INTERFACE_INFO of m_axi_c_BRESP : signal is "xilinx.com:interface:aximm:1.0 m_axi_c BRESP";
  attribute X_INTERFACE_PARAMETER of m_axi_a_ARVALID : signal is "XIL_INTERFACENAME m_axi_a, PROTOCOL AXI4, READ_WRITE_MODE READ_ONLY, DATA_WIDTH 128, ADDR_WIDTH 64, ID_WIDTH 0, MAX_BURST_LENGTH 256, NUM_READ_OUTSTANDING 8, NUM_WRITE_OUTSTANDING 0, SUPPORTS_NARROW_BURST 0, HAS_BURST 1, HAS_LOCK 0, HAS_CACHE 1, HAS_PROT 1, HAS_QOS 0, HAS_REGION 0, HAS_RRESP 1, HAS_BRESP 0, HAS_WSTRB 0";
  attribute X_INTERFACE_PARAMETER of m_axi_b_ARVALID : signal is "XIL_INTERFACENAME m_axi_b, PROTOCOL AXI4, READ_WRITE_MODE READ_ONLY, DATA_WIDTH 128, ADDR_WIDTH 64, ID_WIDTH 0, MAX_BURST_LENGTH 256, NUM_READ_OUTSTANDING 8, NUM_WRITE_OUTSTANDING 0, SUPPORTS_NARROW_BURST 0, HAS_BURST 1, HAS_LOCK 0, HAS_CACHE 1, HAS_PROT 1, HAS_QOS 0, HAS_REGION 0, HAS_RRESP 1, HAS_BRESP 0, HAS_WSTRB 0";
  attribute X_INTERFACE_PARAMETER of m_axi_c_AWVALID : signal is "XIL_INTERFACENAME m_axi_c, PROTOCOL AXI4, READ_WRITE_MODE WRITE_ONLY, DATA_WIDTH 128, ADDR_WIDTH 64, ID_WIDTH 0, MAX_BURST_LENGTH 256, NUM_READ_OUTSTANDING 0, NUM_WRITE_OUTSTANDING 16, SUPPORTS_NARROW_BURST 0, HAS_BURST 1, HAS_LOCK 0, HAS_CACHE 1, HAS_PROT 1, HAS_QOS 0, HAS_REGION 0, HAS_RRESP 0, HAS_BRESP 1, HAS_WSTRB 1";
end entity;

architecture rtl of teranova_core is
  constant DATA_W : integer := 16;   -- Q8.8
  constant FRAC   : integer := 8;
  constant ACC_W  : integer := 48;

  type vd_arr is array (0 to 24) of std_logic_vector(DATA_W-1 downto 0);
  type va_arr is array (0 to 24) of std_logic_vector(ACC_W-1 downto 0);
  signal outA, outB : std_logic_vector(25*DATA_W-1 downto 0);
  signal p_valid, p_ready : std_logic;
  signal A, Bm, C : vd_arr;
  signal M : va_arr;
  signal m_valid, m_ready, c_valid, c_ready, ovf : std_logic;
  signal dout : std_logic_vector(25*DATA_W-1 downto 0);
  signal rst_n : std_logic;
begin
  rst_n <= not rst;

  part : entity work.tn_partitioner_v10
    generic map (WORD_WIDTH => DATA_W)
    port map (clk => clk, rst => rst, start => start,
              a_base => a_base, b_base => b_base,
              m_axi_rd_ARVALID => m_axi_a_ARVALID, m_axi_rd_ARREADY => m_axi_a_ARREADY,
              m_axi_rd_ARADDR => m_axi_a_ARADDR, m_axi_rd_ARLEN => m_axi_a_ARLEN,
              m_axi_rd_ARSIZE => m_axi_a_ARSIZE, m_axi_rd_ARBURST => m_axi_a_ARBURST,
              m_axi_rd_ARCACHE => m_axi_a_ARCACHE, m_axi_rd_ARPROT => m_axi_a_ARPROT,
              m_axi_rd_RVALID => m_axi_a_RVALID, m_axi_rd_RREADY => m_axi_a_RREADY,
              m_axi_rd_RDATA => m_axi_a_RDATA, m_axi_rd_RLAST => m_axi_a_RLAST, m_axi_rd_RRESP => m_axi_a_RRESP,
              m_axi_rd2_ARVALID => m_axi_b_ARVALID, m_axi_rd2_ARREADY => m_axi_b_ARREADY,
              m_axi_rd2_ARADDR => m_axi_b_ARADDR, m_axi_rd2_ARLEN => m_axi_b_ARLEN,
              m_axi_rd2_ARSIZE => m_axi_b_ARSIZE, m_axi_rd2_ARBURST => m_axi_b_ARBURST,
              m_axi_rd2_ARCACHE => m_axi_b_ARCACHE, m_axi_rd2_ARPROT => m_axi_b_ARPROT,
              m_axi_rd2_RVALID => m_axi_b_RVALID, m_axi_rd2_RREADY => m_axi_b_RREADY,
              m_axi_rd2_RDATA => m_axi_b_RDATA, m_axi_rd2_RLAST => m_axi_b_RLAST, m_axi_rd2_RRESP => m_axi_b_RRESP,
              data_out_A => outA, data_out_B => outB,
              valid => p_valid, ready => p_ready);
  m2pA : entity work.tn_m2p generic map (W => DATA_W) port map (M_in => outA,
    Out0 => A(0), Out1 => A(1), Out2 => A(2), Out3 => A(3), Out4 => A(4), Out5 => A(5), Out6 => A(6), Out7 => A(7), Out8 => A(8),
    Out9 => A(9), Out10 => A(10), Out11 => A(11), Out12 => A(12), Out13 => A(13), Out14 => A(14), Out15 => A(15), Out16 => A(16), Out17 => A(17),
    Out18 => A(18), Out19 => A(19), Out20 => A(20), Out21 => A(21), Out22 => A(22), Out23 => A(23), Out24 => A(24));
  m2pB : entity work.tn_m2p generic map (W => DATA_W) port map (M_in => outB,
    Out0 => Bm(0), Out1 => Bm(1), Out2 => Bm(2), Out3 => Bm(3), Out4 => Bm(4), Out5 => Bm(5), Out6 => Bm(6), Out7 => Bm(7), Out8 => Bm(8),
    Out9 => Bm(9), Out10 => Bm(10), Out11 => Bm(11), Out12 => Bm(12), Out13 => Bm(13), Out14 => Bm(14), Out15 => Bm(15), Out16 => Bm(16), Out17 => Bm(17),
    Out18 => Bm(18), Out19 => Bm(19), Out20 => Bm(20), Out21 => Bm(21), Out22 => Bm(22), Out23 => Bm(23), Out24 => Bm(24));

  mm : entity work.tn_matmul_v3
    generic map (DATA_W => DATA_W, FRAC => FRAC, ACC_W => ACC_W)
    port map (clk => clk, rst => rst,
    A0 => A(0), A1 => A(1), A2 => A(2), A3 => A(3), A4 => A(4), A5 => A(5), A6 => A(6), A7 => A(7), A8 => A(8), A9 => A(9), A10 => A(10), A11 => A(11), A12 => A(12),
    A13 => A(13), A14 => A(14), A15 => A(15), A16 => A(16), A17 => A(17), A18 => A(18), A19 => A(19), A20 => A(20), A21 => A(21), A22 => A(22), A23 => A(23), A24 => A(24),
    B0 => Bm(0), B1 => Bm(1), B2 => Bm(2), B3 => Bm(3), B4 => Bm(4), B5 => Bm(5), B6 => Bm(6), B7 => Bm(7), B8 => Bm(8), B9 => Bm(9), B10 => Bm(10), B11 => Bm(11), B12 => Bm(12),
    B13 => Bm(13), B14 => Bm(14), B15 => Bm(15), B16 => Bm(16), B17 => Bm(17), B18 => Bm(18), B19 => Bm(19), B20 => Bm(20), B21 => Bm(21), B22 => Bm(22), B23 => Bm(23), B24 => Bm(24),
    valid => p_valid, ready => p_ready,
    C0 => M(0), C1 => M(1), C2 => M(2), C3 => M(3), C4 => M(4), C5 => M(5), C6 => M(6), C7 => M(7), C8 => M(8), C9 => M(9), C10 => M(10), C11 => M(11), C12 => M(12),
    C13 => M(13), C14 => M(14), C15 => M(15), C16 => M(16), C17 => M(17), C18 => M(18), C19 => M(19), C20 => M(20), C21 => M(21), C22 => M(22), C23 => M(23), C24 => M(24),
    C_valid => m_valid, C_ready => m_ready);

  acc : entity work.tn_acc_v3
    generic map (NUM_ACCUMULATIONS => 10, DATA_W => DATA_W, FRAC => FRAC, ACC_W => ACC_W)
    port map (clk => clk, rst => rst,
    A0 => M(0), A1 => M(1), A2 => M(2), A3 => M(3), A4 => M(4), A5 => M(5), A6 => M(6), A7 => M(7), A8 => M(8), A9 => M(9), A10 => M(10), A11 => M(11), A12 => M(12),
    A13 => M(13), A14 => M(14), A15 => M(15), A16 => M(16), A17 => M(17), A18 => M(18), A19 => M(19), A20 => M(20), A21 => M(21), A22 => M(22), A23 => M(23), A24 => M(24),
    valid => m_valid, ready => m_ready,
    C0 => C(0), C1 => C(1), C2 => C(2), C3 => C(3), C4 => C(4), C5 => C(5), C6 => C(6), C7 => C(7), C8 => C(8), C9 => C(9), C10 => C(10), C11 => C(11), C12 => C(12),
    C13 => C(13), C14 => C(14), C15 => C(15), C16 => C(16), C17 => C(17), C18 => C(18), C19 => C(19), C20 => C(20), C21 => C(21), C22 => C(22), C23 => C(23), C24 => C(24),
    C_valid => c_valid, C_ready => c_ready, overflow => ovf);

  -- value e of the finished block in bits 16e+15 .. 16e (as the ilconcat did)
  gen_cat : for e in 0 to 24 generate
    dout(DATA_W*e+DATA_W-1 downto DATA_W*e) <= C(e);
  end generate;

  wr : entity work.tn_writer_v5
    generic map (C_M_AXI_GMEM_DATA_WIDTH => 128, DATA_W => DATA_W)
    port map (ap_clk => clk, ap_rst_n => rst_n,
      m_axi_gmem_AWVALID => m_axi_c_AWVALID, m_axi_gmem_AWREADY => m_axi_c_AWREADY,
      m_axi_gmem_AWADDR => m_axi_c_AWADDR, m_axi_gmem_AWID => open,
      m_axi_gmem_AWLEN => m_axi_c_AWLEN, m_axi_gmem_AWSIZE => m_axi_c_AWSIZE,
      m_axi_gmem_AWBURST => m_axi_c_AWBURST, m_axi_gmem_AWLOCK => open,
      m_axi_gmem_AWCACHE => m_axi_c_AWCACHE, m_axi_gmem_AWPROT => m_axi_c_AWPROT,
      m_axi_gmem_AWQOS => open, m_axi_gmem_AWREGION => open, m_axi_gmem_AWUSER => open,
      m_axi_gmem_WVALID => m_axi_c_WVALID, m_axi_gmem_WREADY => m_axi_c_WREADY,
      m_axi_gmem_WDATA => m_axi_c_WDATA, m_axi_gmem_WSTRB => m_axi_c_WSTRB,
      m_axi_gmem_WLAST => m_axi_c_WLAST, m_axi_gmem_WID => open, m_axi_gmem_WUSER => open,
      m_axi_gmem_ARVALID => open, m_axi_gmem_ARREADY => '0', m_axi_gmem_ARADDR => open,
      m_axi_gmem_ARID => open, m_axi_gmem_ARLEN => open, m_axi_gmem_ARSIZE => open,
      m_axi_gmem_ARBURST => open, m_axi_gmem_ARLOCK => open, m_axi_gmem_ARCACHE => open,
      m_axi_gmem_ARPROT => open, m_axi_gmem_ARQOS => open, m_axi_gmem_ARREGION => open,
      m_axi_gmem_ARUSER => open,
      m_axi_gmem_RVALID => '0', m_axi_gmem_RREADY => open, m_axi_gmem_RDATA => (others => '0'),
      m_axi_gmem_RLAST => '0', m_axi_gmem_RID => "0", m_axi_gmem_RUSER => "0", m_axi_gmem_RRESP => "00",
      m_axi_gmem_BVALID => m_axi_c_BVALID, m_axi_gmem_BREADY => m_axi_c_BREADY,
      m_axi_gmem_BRESP => m_axi_c_BRESP, m_axi_gmem_BID => "0", m_axi_gmem_BUSER => "0",
      DDR => c_base,
      data_dout => dout, data_empty_n => c_valid, data_read => c_ready,
      done => done);

  overflow        <= ovf;
  dbg_pair_valid  <= p_valid;
  dbg_pair_ready  <= p_ready;
  dbg_block_valid <= c_valid;
  dbg_block_ready <= c_ready;
end architecture;
