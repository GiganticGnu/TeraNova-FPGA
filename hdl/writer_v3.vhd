-- =============================================================================
-- writer_v3  --  RAM_INTERFACE writer v3, "do not wait per tile" (BOARD version)
-- TeraNova FPGA project, Kai Janssen, 27 Nov 2026.
--
-- Same logic as C:\PLD\sim\steps\5_writer_no_wait\RAM_INTERFACE.vhd (the file
-- that was simulated), with three changes for the block design:
--   * entity name writer_v3 (the packaged HLS IP is also called RAM_INTERFACE)
--   * X_INTERFACE attributes, so Vivado sees m_axi_gmem_* as ONE AXI4 master
--     and ap_clk / ap_rst_n as its clock and reset
--   * plain VHDL (VHDL-93): Vivado does not accept a VHDL-2008 file as the top
--     of a module reference (checked with GHDL --std=93c)
-- Used as an RTL module reference by C:\PLD\scripts\7_writer_v3.tcl.
-- See the simulation file for the description of how the writer works.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity writer_v3 is
generic (
    C_M_AXI_GMEM_ADDR_WIDTH : INTEGER := 64;
    C_M_AXI_GMEM_ID_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_AWUSER_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_DATA_WIDTH : INTEGER := 64;
    C_M_AXI_GMEM_WUSER_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_ARUSER_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_RUSER_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_BUSER_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_USER_VALUE : INTEGER := 0;
    C_M_AXI_GMEM_PROT_VALUE : INTEGER := 0;
    C_M_AXI_GMEM_CACHE_VALUE : INTEGER := 3;
    MAX_OUTSTANDING : INTEGER := 16 );          -- bursts in flight (1..255)
port (
    ap_clk : IN STD_LOGIC;
    ap_rst_n : IN STD_LOGIC;
    m_axi_gmem_AWVALID : OUT STD_LOGIC;
    m_axi_gmem_AWREADY : IN STD_LOGIC;
    m_axi_gmem_AWADDR : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_ADDR_WIDTH-1 downto 0);
    m_axi_gmem_AWID : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_ID_WIDTH-1 downto 0);
    m_axi_gmem_AWLEN : OUT STD_LOGIC_VECTOR (7 downto 0);
    m_axi_gmem_AWSIZE : OUT STD_LOGIC_VECTOR (2 downto 0);
    m_axi_gmem_AWBURST : OUT STD_LOGIC_VECTOR (1 downto 0);
    m_axi_gmem_AWLOCK : OUT STD_LOGIC_VECTOR (1 downto 0);
    m_axi_gmem_AWCACHE : OUT STD_LOGIC_VECTOR (3 downto 0);
    m_axi_gmem_AWPROT : OUT STD_LOGIC_VECTOR (2 downto 0);
    m_axi_gmem_AWQOS : OUT STD_LOGIC_VECTOR (3 downto 0);
    m_axi_gmem_AWREGION : OUT STD_LOGIC_VECTOR (3 downto 0);
    m_axi_gmem_AWUSER : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_AWUSER_WIDTH-1 downto 0);
    m_axi_gmem_WVALID : OUT STD_LOGIC;
    m_axi_gmem_WREADY : IN STD_LOGIC;
    m_axi_gmem_WDATA : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_DATA_WIDTH-1 downto 0);
    m_axi_gmem_WSTRB : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_DATA_WIDTH/8-1 downto 0);
    m_axi_gmem_WLAST : OUT STD_LOGIC;
    m_axi_gmem_WID : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_ID_WIDTH-1 downto 0);
    m_axi_gmem_WUSER : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_WUSER_WIDTH-1 downto 0);
    m_axi_gmem_ARVALID : OUT STD_LOGIC;
    m_axi_gmem_ARREADY : IN STD_LOGIC;
    m_axi_gmem_ARADDR : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_ADDR_WIDTH-1 downto 0);
    m_axi_gmem_ARID : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_ID_WIDTH-1 downto 0);
    m_axi_gmem_ARLEN : OUT STD_LOGIC_VECTOR (7 downto 0);
    m_axi_gmem_ARSIZE : OUT STD_LOGIC_VECTOR (2 downto 0);
    m_axi_gmem_ARBURST : OUT STD_LOGIC_VECTOR (1 downto 0);
    m_axi_gmem_ARLOCK : OUT STD_LOGIC_VECTOR (1 downto 0);
    m_axi_gmem_ARCACHE : OUT STD_LOGIC_VECTOR (3 downto 0);
    m_axi_gmem_ARPROT : OUT STD_LOGIC_VECTOR (2 downto 0);
    m_axi_gmem_ARQOS : OUT STD_LOGIC_VECTOR (3 downto 0);
    m_axi_gmem_ARREGION : OUT STD_LOGIC_VECTOR (3 downto 0);
    m_axi_gmem_ARUSER : OUT STD_LOGIC_VECTOR (C_M_AXI_GMEM_ARUSER_WIDTH-1 downto 0);
    m_axi_gmem_RVALID : IN STD_LOGIC;
    m_axi_gmem_RREADY : OUT STD_LOGIC;
    m_axi_gmem_RDATA : IN STD_LOGIC_VECTOR (C_M_AXI_GMEM_DATA_WIDTH-1 downto 0);
    m_axi_gmem_RLAST : IN STD_LOGIC;
    m_axi_gmem_RID : IN STD_LOGIC_VECTOR (C_M_AXI_GMEM_ID_WIDTH-1 downto 0);
    m_axi_gmem_RUSER : IN STD_LOGIC_VECTOR (C_M_AXI_GMEM_RUSER_WIDTH-1 downto 0);
    m_axi_gmem_RRESP : IN STD_LOGIC_VECTOR (1 downto 0);
    m_axi_gmem_BVALID : IN STD_LOGIC;
    m_axi_gmem_BREADY : OUT STD_LOGIC;
    m_axi_gmem_BRESP : IN STD_LOGIC_VECTOR (1 downto 0);
    m_axi_gmem_BID : IN STD_LOGIC_VECTOR (C_M_AXI_GMEM_ID_WIDTH-1 downto 0);
    m_axi_gmem_BUSER : IN STD_LOGIC_VECTOR (C_M_AXI_GMEM_BUSER_WIDTH-1 downto 0);
    DDR : IN STD_LOGIC_VECTOR (63 downto 0);
    data_dout : IN STD_LOGIC_VECTOR (1599 downto 0);
    data_empty_n : IN STD_LOGIC;
    data_read : OUT STD_LOGIC;
    done : OUT STD_LOGIC_VECTOR (0 downto 0) );
  -- ---------------- interface attributes for the Vivado block design --------
  attribute X_INTERFACE_INFO      : string;
  attribute X_INTERFACE_PARAMETER : string;
  attribute X_INTERFACE_INFO      of ap_clk : signal is "xilinx.com:signal:clock:1.0 ap_clk CLK";
  attribute X_INTERFACE_PARAMETER of ap_clk : signal is "ASSOCIATED_BUSIF m_axi_gmem, ASSOCIATED_RESET ap_rst_n";
  attribute X_INTERFACE_INFO      of ap_rst_n : signal is "xilinx.com:signal:reset:1.0 ap_rst_n RST";
  attribute X_INTERFACE_PARAMETER of ap_rst_n : signal is "POLARITY ACTIVE_LOW";
  attribute X_INTERFACE_PARAMETER of m_axi_gmem_AWVALID : signal is "PROTOCOL AXI4, DATA_WIDTH 64, ADDR_WIDTH 64, ID_WIDTH 1, AWUSER_WIDTH 1, ARUSER_WIDTH 1, WUSER_WIDTH 1, RUSER_WIDTH 1, BUSER_WIDTH 1, READ_WRITE_MODE READ_WRITE, MAX_BURST_LENGTH 16, NUM_WRITE_OUTSTANDING 16, NUM_READ_OUTSTANDING 1";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWVALID";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWREADY";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWADDR : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWADDR";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWID";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWLEN : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWLEN";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWSIZE : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWSIZE";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWBURST : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWBURST";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWLOCK : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWLOCK";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWCACHE : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWCACHE";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWPROT : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWPROT";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWQOS : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWQOS";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWREGION : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWREGION";
  attribute X_INTERFACE_INFO of m_axi_gmem_AWUSER : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem AWUSER";
  attribute X_INTERFACE_INFO of m_axi_gmem_WVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WVALID";
  attribute X_INTERFACE_INFO of m_axi_gmem_WREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WREADY";
  attribute X_INTERFACE_INFO of m_axi_gmem_WDATA : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WDATA";
  attribute X_INTERFACE_INFO of m_axi_gmem_WSTRB : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WSTRB";
  attribute X_INTERFACE_INFO of m_axi_gmem_WLAST : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WLAST";
  attribute X_INTERFACE_INFO of m_axi_gmem_WID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WID";
  attribute X_INTERFACE_INFO of m_axi_gmem_WUSER : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem WUSER";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARVALID";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARREADY";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARADDR : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARADDR";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARID";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARLEN : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARLEN";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARSIZE : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARSIZE";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARBURST : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARBURST";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARLOCK : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARLOCK";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARCACHE : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARCACHE";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARPROT : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARPROT";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARQOS : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARQOS";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARREGION : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARREGION";
  attribute X_INTERFACE_INFO of m_axi_gmem_ARUSER : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem ARUSER";
  attribute X_INTERFACE_INFO of m_axi_gmem_RVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RVALID";
  attribute X_INTERFACE_INFO of m_axi_gmem_RREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RREADY";
  attribute X_INTERFACE_INFO of m_axi_gmem_RDATA : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RDATA";
  attribute X_INTERFACE_INFO of m_axi_gmem_RLAST : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RLAST";
  attribute X_INTERFACE_INFO of m_axi_gmem_RID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RID";
  attribute X_INTERFACE_INFO of m_axi_gmem_RUSER : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RUSER";
  attribute X_INTERFACE_INFO of m_axi_gmem_RRESP : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem RRESP";
  attribute X_INTERFACE_INFO of m_axi_gmem_BVALID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem BVALID";
  attribute X_INTERFACE_INFO of m_axi_gmem_BREADY : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem BREADY";
  attribute X_INTERFACE_INFO of m_axi_gmem_BRESP : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem BRESP";
  attribute X_INTERFACE_INFO of m_axi_gmem_BID : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem BID";
  attribute X_INTERFACE_INFO of m_axi_gmem_BUSER : signal is "xilinx.com:interface:aximm:1.0 m_axi_gmem BUSER";
end;

architecture rtl of writer_v3 is
  constant BLK    : integer := 5;     -- block is 5 x 5
  constant NCOL   : integer := 50;    -- C is 50 x 50 (row length in words)
  constant NBLK   : integer := 10;    -- 10 x 10 blocks
  constant AW     : integer := C_M_AXI_GMEM_ADDR_WIDTH;

  signal rst      : std_logic;

  -- block buffer (one block; the next one can be accepted as soon as its
  -- 25 values have gone out on W)
  signal buf      : std_logic_vector(1599 downto 0) := (others => '0');
  signal buf_full : std_logic := '0';
  signal take     : std_logic;
  signal blk_base : unsigned(AW-1 downto 0) := (others => '0');  -- byte address of element (0,0)
  signal bx, by   : integer range 0 to NBLK-1 := 0;             -- position of the NEXT block
  signal buf_last : std_logic := '0';                           -- buffer holds block 99

  -- AW side: which part of the buffered block still has to be requested
  signal aw_row   : integer range 0 to BLK := BLK;              -- BLK = nothing left
  signal aw_off   : integer range 0 to BLK-1 := 0;
  signal awvalid_i: std_logic := '0';
  signal awaddr_i : unsigned(AW-1 downto 0) := (others => '0');
  signal awlen_i  : unsigned(7 downto 0) := (others => '0');
  signal aw_beats : integer range 0 to 25 := 0;                 -- beats covered by issued AW (this block)

  -- W side
  signal w_idx    : integer range 0 to 25 := 25;                -- next element to send (25 = none)
  signal wvalid_i : std_logic := '0';

  -- B side / end of run
  signal outst    : integer range 0 to 255 := 0;                -- bursts issued, not yet answered
  signal last_sent: std_logic := '0';                           -- all of block 99 is on the bus
  signal done_i   : std_logic := '0';
  signal bresp_err_count : integer := 0;                        -- visible in the wave window

  function word_addr(base : unsigned; row, col : integer) return unsigned is
  begin
    return base + to_unsigned(8 * (row * NCOL + col), base'length);
  end function;
  -- beats until the next 4 KB boundary from byte address a (1..512)
  function to_4k(a : unsigned) return integer is
  begin
    return 512 - to_integer(a(11 downto 3));
  end function;
begin
  rst <= not ap_rst_n;

  -- accept a block when the buffer is free (ap_fifo: data_read = pop)
  take      <= '1' when rst = '0' and buf_full = '0' and data_empty_n = '1' else '0';
  data_read <= take;

  process(ap_clk)
    variable aw_fire, w_fire, b_fire : boolean;
    variable left, len, nb : integer;
    variable a : unsigned(AW-1 downto 0);
    variable o : integer;
  begin
    if rising_edge(ap_clk) then
      if rst = '1' then
        buf_full <= '0'; bx <= 0; by <= 0; buf_last <= '0';
        aw_row <= BLK; aw_off <= 0; awvalid_i <= '0'; aw_beats <= 0;
        w_idx <= 25; wvalid_i <= '0';
        outst <= 0; last_sent <= '0'; done_i <= '0'; bresp_err_count <= 0;
      else
        aw_fire := awvalid_i = '1' and m_axi_gmem_AWREADY = '1';
        w_fire  := wvalid_i = '1' and m_axi_gmem_WREADY = '1';
        b_fire  := m_axi_gmem_BVALID = '1';               -- BREADY is always 1

        o := outst;
        if aw_fire then o := o + 1; end if;
        if b_fire then
          o := o - 1;
          if m_axi_gmem_BRESP /= "00" then bresp_err_count <= bresp_err_count + 1; end if;
        end if;
        outst <= o;

        -- ---------------- new block --------------------------------------
        if take = '1' then
          buf      <= data_dout;
          buf_full <= '1';
          blk_base <= unsigned(DDR(AW-1 downto 0)) +
                      to_unsigned(8 * (by * BLK * NCOL + bx * BLK), AW);
          if bx = NBLK-1 and by = NBLK-1 then buf_last <= '1'; else buf_last <= '0'; end if;
          if bx = NBLK-1 then
            bx <= 0;
            if by = NBLK-1 then by <= 0; else by <= by + 1; end if;
          else
            bx <= bx + 1;
          end if;
          aw_row <= 0; aw_off <= 0; aw_beats <= 0;
          w_idx <= 0;
          done_i <= '0';                                   -- next run has started
        end if;

        -- ---------------- AW: requests, back to back ----------------------
        if aw_fire then awvalid_i <= '0'; end if;
        if (awvalid_i = '0' or aw_fire) and take = '0' and aw_row < BLK and
           o < MAX_OUTSTANDING then
          a    := word_addr(blk_base, aw_row, aw_off);
          left := BLK - aw_off;
          len  := left;
          if to_4k(a) < len then len := to_4k(a); end if;  -- never cross 4 KB
          awaddr_i  <= a;
          awlen_i   <= to_unsigned(len - 1, 8);
          awvalid_i <= '1';
          aw_beats  <= aw_beats + len;
          if aw_off + len = BLK then aw_row <= aw_row + 1; aw_off <= 0;
          else aw_off <= aw_off + len; end if;
        end if;

        -- ---------------- W: the 25 values --------------------------------
        -- a value is only offered once its burst has been requested
        -- (AW before W, the order the HLS adapter used as well)
        nb := w_idx;
        if w_fire then nb := w_idx + 1; end if;
        if take = '0' then
          w_idx <= nb;
          if nb < 25 and nb < aw_beats then wvalid_i <= '1'; else wvalid_i <= '0'; end if;
          if w_fire and w_idx = 24 then                    -- block fully sent
            buf_full <= '0';
            if buf_last = '1' then last_sent <= '1'; end if;
          end if;
        else
          wvalid_i <= '0';
        end if;

        -- ---------------- end of run --------------------------------------
        if last_sent = '1' and o = 0 and awvalid_i = '0' then
          done_i    <= '1';
          last_sent <= '0';
        end if;
      end if;
    end if;
  end process;

  -- ---------------- AXI outputs ----------------------------------------------
  m_axi_gmem_AWVALID  <= awvalid_i;
  m_axi_gmem_AWADDR   <= std_logic_vector(awaddr_i);
  m_axi_gmem_AWID     <= (others => '0');
  m_axi_gmem_AWLEN    <= std_logic_vector(awlen_i);
  m_axi_gmem_AWSIZE   <= "011";                          -- 8 bytes per beat
  m_axi_gmem_AWBURST  <= "01";                           -- INCR
  m_axi_gmem_AWLOCK   <= "00";
  m_axi_gmem_AWCACHE  <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_CACHE_VALUE, 4));
  m_axi_gmem_AWPROT   <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_PROT_VALUE, 3));
  m_axi_gmem_AWQOS    <= (others => '0');
  m_axi_gmem_AWREGION <= (others => '0');
  m_axi_gmem_AWUSER   <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_USER_VALUE, C_M_AXI_GMEM_AWUSER_WIDTH));

  m_axi_gmem_WVALID   <= wvalid_i;
  m_axi_gmem_WDATA    <= buf(64 * w_idx + 63 downto 64 * w_idx) when w_idx < 25 else (others => '0');
  m_axi_gmem_WSTRB    <= (others => '1');
  -- last beat of a burst: last value of a row, or the next value starts a new 4 KB page
  m_axi_gmem_WLAST    <= '1' when w_idx < 25 and
                                  ((w_idx mod BLK) = BLK-1 or
                                   to_4k(word_addr(blk_base, w_idx / BLK, w_idx mod BLK)) = 1)
                         else '0';
  m_axi_gmem_WID      <= (others => '0');
  m_axi_gmem_WUSER    <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_USER_VALUE, C_M_AXI_GMEM_WUSER_WIDTH));

  m_axi_gmem_BREADY   <= '1';

  -- read channel unused
  m_axi_gmem_ARVALID  <= '0';
  m_axi_gmem_ARADDR   <= (others => '0');
  m_axi_gmem_ARID     <= (others => '0');
  m_axi_gmem_ARLEN    <= (others => '0');
  m_axi_gmem_ARSIZE   <= "011";
  m_axi_gmem_ARBURST  <= "01";
  m_axi_gmem_ARLOCK   <= "00";
  m_axi_gmem_ARCACHE  <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_CACHE_VALUE, 4));
  m_axi_gmem_ARPROT   <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_PROT_VALUE, 3));
  m_axi_gmem_ARQOS    <= (others => '0');
  m_axi_gmem_ARREGION <= (others => '0');
  m_axi_gmem_ARUSER   <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_USER_VALUE, C_M_AXI_GMEM_ARUSER_WIDTH));
  m_axi_gmem_RREADY   <= '0';

  done(0) <= done_i;
end architecture;
