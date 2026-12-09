-- =============================================================================
-- hdl/core/tn_writer.vhd  --  since board step 5 (writer-no-wait), branch teranova-steps
-- Writer v3 "no wait per tile" (ladder rung 5, sim/steps/5_writer_no_wait/),
-- board revision: no division; 128-bit port with narrow bursts (see below).
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- RAM_INTERFACE  --  writer v3: "do not wait per tile"
-- TeraNova FPGA project, Kai Janssen, 27 Nov 2026.
--
-- Drop-in replacement for the HLS RAM_INTERFACE (writer fix of 30 Oct 2026):
-- the entity name, generics and ports are exactly the same as the VHDL that
-- Vitis HLS generated, so the block design does not need rewiring.
--
-- What it does
--   Takes finished 5x5 result blocks (25 x 64 bit, element 0 in the LSBs)
--   from the accumulator (ap_fifo handshake: data_empty_n / data_read) and
--   writes them to their place in the 50x50 result C at address DDR.
--   One block = 5 rows of 5 values = 5 AXI INCR bursts of 5 beats (a row is
--   split in two bursts if it would cross a 4 KB boundary, as AXI requires).
--
-- What is different from the HLS writer
--   The HLS writer collected the 5 write responses of EVERY block before it
--   accepted the next block. Each block therefore waited one full DDR4
--   write-response latency (about 40 cycles on the board) and the PL run
--   time grew by 100 x latency.
--   This writer never waits for a response before accepting the next block:
--     * AW channel: issues the bursts of the current block back to back
--     * W channel : streams the 25 values; the block buffer is free again as
--                   soon as the 25th value has been accepted
--     * B channel : BREADY is always high, responses are only COUNTED
--   Only the end of the run waits: 'done' rises when the last block has been
--   sent AND every burst of the run has been acknowledged, so the CPU never
--   reads C before it is in memory.
--   MAX_OUTSTANDING limits the number of bursts in flight (the HLS adapter
--   had num_write_outstanding = 8); it is not reached at the board's latency.
--
-- 'done' behaves as before: it rises once per run (rising-edge interrupt),
-- stays high while waiting for the next run, and goes low when the first
-- block of the next run arrives.
-- A response other than OKAY is counted in bresp_err_count (simulation
-- visibility only; the HLS writer ignored BRESP as well).
--
-- Board revision (9 Dec 2026, branch teranova-steps)
--   * no division or modulo of signals: the row and column of the value on W
--     (w_idx / 5 and w_idx mod 5) are two counters that step with w_idx
--     (Vivado 2025.1.1 synthesised 'integer / 5' wrongly in partitioner v6)
--   * C_M_AXI_GMEM_DATA_WIDTH may be 64 (as before) or 128. With 128 the
--     bursts stay exactly the same (AWSIZE = 8 bytes, 5 beats per row): they
--     are NARROW bursts on the 128-bit port. Each value is put on both halves
--     of WDATA and WSTRB enables the half that belongs to the beat's address
--     (address bit 3). SmartConnect accepts narrow bursts and packs them to the
--     full width (PG247). This lets this writer use the same 128-bit port as
--     writers v4/v5, so the block design is the same for every board step.
--   Same behaviour and cycle count as the simulated writer v3.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tn_writer is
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
end;

architecture rtl of tn_writer is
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
  signal w_row    : integer range 0 to BLK-1 := 0;              -- w_idx / BLK (as a counter)
  signal w_col    : integer range 0 to BLK-1 := 0;              -- w_idx mod BLK
  signal w_addr   : unsigned(AW-1 downto 0);                    -- byte address of the value on W
  signal w_val    : std_logic_vector(63 downto 0);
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
        w_idx <= 25; wvalid_i <= '0'; w_row <= 0; w_col <= 0;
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
          w_idx <= 0; w_row <= 0; w_col <= 0;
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
          if w_fire then                                   -- row / column of w_idx + 1
            if w_col = BLK-1 then
              w_col <= 0;
              if w_row < BLK-1 then w_row <= w_row + 1; end if;
            else
              w_col <= w_col + 1;
            end if;
          end if;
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

  -- pragma translate_off
  assert w_idx >= 25 or (w_row = w_idx / BLK and w_col = w_idx mod BLK)
    report "writer v3: row/column counters differ from the division" severity failure;
  -- pragma translate_on
  w_addr <= word_addr(blk_base, w_row, w_col);
  w_val  <= buf(64 * w_idx + 63 downto 64 * w_idx) when w_idx < 25 else (others => '0');

  m_axi_gmem_WVALID   <= wvalid_i;
  g64 : if C_M_AXI_GMEM_DATA_WIDTH = 64 generate
    m_axi_gmem_WDATA  <= w_val;
    m_axi_gmem_WSTRB  <= (others => '1');
  end generate;
  -- 128-bit port: narrow beat, the value in the half selected by address bit 3
  g128 : if C_M_AXI_GMEM_DATA_WIDTH = 128 generate
    m_axi_gmem_WDATA  <= w_val & w_val;
    m_axi_gmem_WSTRB  <= x"FF00" when w_addr(3) = '1' else x"00FF";
  end generate;
  -- last beat of a burst: last value of a row, or the next value starts a new 4 KB page
  m_axi_gmem_WLAST    <= '1' when w_idx < 25 and (w_col = BLK-1 or to_4k(w_addr) = 1)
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

  assert C_M_AXI_GMEM_DATA_WIDTH = 64 or C_M_AXI_GMEM_DATA_WIDTH = 128
    report "writer v3: the AXI port must be 64 or 128 bits" severity failure;

  done(0) <= done_i;
end architecture;
