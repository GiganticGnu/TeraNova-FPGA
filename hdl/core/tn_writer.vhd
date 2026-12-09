-- =============================================================================
-- hdl/core/tn_writer.vhd  --  since board step 7 (writer-128), branch teranova-steps
-- Writer v4, 128-bit beats (ladder rung 7, sim/steps/7_writer_128/), board
-- revision without division (see below).
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- RAM_INTERFACE  --  writer v4: 128-bit beats (ladder step 7_writer_128, 2 Dec 2026)
-- TeraNova FPGA project, Kai Janssen.
--
-- Based on writer v3 (no wait per tile: responses are only counted, 'done'
-- after the last one). Same entity name, generics and ports; the AXI data
-- width is now 128 bits (C_M_AXI_GMEM_DATA_WIDTH = 128), so every beat
-- carries TWO 64-bit values instead of one.
--
-- Why two blocks at a time: a row of one 5x5 block is 5 values = 40 bytes and
-- starts on an odd value half of the time, so with 128-bit beats it would need
-- 3 beats with half-empty first/last beats. The blocks arrive in order
-- (i, j) with j fastest, so blocks j and j+1 (j even) are neighbours in C:
-- together each of their 5 rows is 10 values = 80 bytes = 5 FULL beats, and
-- always 16-byte aligned (offsets 250*i + 10*(j/2) + 50*row values are even).
--   collect buffer : receives the two blocks of a pair from the accumulator
--   send buffer    : the previous pair, written as 5 bursts of 5 beats
-- A pair is 25 beats for 50 values: half the beats of writer v3.
-- Rows that would cross a 4 KB boundary are split, as AXI requires.
--
-- Requirements: DDR (byte address of C) 16-byte aligned; NBLK even (10).
-- 'done' behaves as before (rising edge once per run, low again when the first
-- block of the next run arrives). BRESP errors are counted in bresp_err_count.
--
-- Board revision (9 Dec 2026, branch teranova-steps): no division or modulo of
-- signals (Vivado 2025.1.1 synthesised 'integer / 5' wrongly in partitioner v6).
-- The row and beat-in-row of the beat on W (w_idx / 5, w_idx mod 5) are two
-- counters that step with w_idx, and a block is placed into the collect buffer
-- with a row/column loop (as in writer v5). Same behaviour and cycle count.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tn_writer is
generic (
    C_M_AXI_GMEM_ADDR_WIDTH : INTEGER := 64;
    C_M_AXI_GMEM_ID_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_AWUSER_WIDTH : INTEGER := 1;
    C_M_AXI_GMEM_DATA_WIDTH : INTEGER := 128;   -- this writer needs 128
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
  constant NCOL   : integer := 50;    -- C is 50 x 50 (row length in values)
  constant NBLK   : integer := 10;    -- 10 x 10 blocks
  constant AW     : integer := C_M_AXI_GMEM_ADDR_WIDTH;
  constant PROW   : integer := 2 * BLK;          -- values per row of a pair (10)
  constant BPR    : integer := PROW / 2;         -- beats per row of a pair (5)
  constant BPP    : integer := BLK * BPR;        -- beats per pair (25)
  type buf_t is array (0 to BLK*PROW-1) of std_logic_vector(63 downto 0);

  signal rst      : std_logic;
  signal take     : std_logic;

  -- collect buffer (pair being received)
  signal cbuf     : buf_t := (others => (others => '0'));
  signal c_n      : integer range 0 to 2 := 0;           -- blocks in the collect buffer
  signal c_base   : unsigned(AW-1 downto 0) := (others => '0');
  signal c_last   : std_logic := '0';
  signal bx, by   : integer range 0 to NBLK-1 := 0;      -- position of the NEXT block

  -- send buffer (pair being written)
  signal sbuf     : buf_t := (others => (others => '0'));
  signal s_full   : std_logic := '0';
  signal s_base   : unsigned(AW-1 downto 0) := (others => '0');
  signal s_last   : std_logic := '0';

  -- AW side
  signal aw_row   : integer range 0 to BLK := BLK;       -- BLK = nothing left
  signal aw_off   : integer range 0 to BPR-1 := 0;       -- beat offset in the row
  signal awvalid_i: std_logic := '0';
  signal awaddr_i : unsigned(AW-1 downto 0) := (others => '0');
  signal awlen_i  : unsigned(7 downto 0) := (others => '0');
  signal aw_beats : integer range 0 to BPP := 0;         -- beats covered by issued AW (this pair)

  -- W side
  signal w_idx    : integer range 0 to BPP := BPP;       -- next beat (BPP = none)
  signal w_row    : integer range 0 to BLK-1 := 0;       -- w_idx / BPR (as a counter)
  signal w_off    : integer range 0 to BPR-1 := 0;       -- w_idx mod BPR
  signal wvalid_i : std_logic := '0';

  -- B side / end of run
  signal outst    : integer range 0 to 255 := 0;
  signal last_sent: std_logic := '0';
  signal done_i   : std_logic := '0';
  signal bresp_err_count : integer := 0;

  -- byte address of beat 'off' of row 'row' of a pair
  function beat_addr(base : unsigned; row, off : integer) return unsigned is
  begin
    return base + to_unsigned(8 * (row * NCOL) + 16 * off, base'length);
  end function;
  -- beats until the next 4 KB boundary from byte address a (1..256)
  function to_4k(a : unsigned) return integer is
  begin
    return 256 - to_integer(a(11 downto 4));
  end function;
begin
  assert C_M_AXI_GMEM_DATA_WIDTH = 128 report "writer v4 needs a 128-bit AXI port" severity failure;
  rst <= not ap_rst_n;

  take      <= '1' when rst = '0' and c_n < 2 and data_empty_n = '1' else '0';
  data_read <= take;

  process(ap_clk)
    variable aw_fire, w_fire, b_fire, w_done, move : boolean;
    variable len, nb, o, h : integer;
    variable a : unsigned(AW-1 downto 0);
  begin
    if rising_edge(ap_clk) then
      if rst = '1' then
        c_n <= 0; bx <= 0; by <= 0; c_last <= '0';
        s_full <= '0'; s_last <= '0';
        aw_row <= BLK; aw_off <= 0; awvalid_i <= '0'; aw_beats <= 0;
        w_idx <= BPP; wvalid_i <= '0'; w_row <= 0; w_off <= 0;
        outst <= 0; last_sent <= '0'; done_i <= '0'; bresp_err_count <= 0;
      else
        aw_fire := awvalid_i = '1' and m_axi_gmem_AWREADY = '1';
        w_fire  := wvalid_i = '1' and m_axi_gmem_WREADY = '1';
        b_fire  := m_axi_gmem_BVALID = '1';                    -- BREADY is always 1
        w_done  := w_fire and w_idx = BPP-1;                   -- last beat of the pair

        o := outst;
        if aw_fire then o := o + 1; end if;
        if b_fire then
          o := o - 1;
          if m_axi_gmem_BRESP /= "00" then bresp_err_count <= bresp_err_count + 1; end if;
        end if;
        outst <= o;

        -- ---------------- collect a block ---------------------------------
        if take = '1' then
          h := c_n;                                            -- 0 = left block, 1 = right block
          -- value rr*BLK + cc of the block (row rr, column cc inside it)
          for rr in 0 to BLK-1 loop
            for cc in 0 to BLK-1 loop
              cbuf(rr * PROW + h * BLK + cc) <= data_dout(64*(rr*BLK+cc)+63 downto 64*(rr*BLK+cc));
            end loop;
          end loop;
          if c_n = 0 then
            c_base <= unsigned(DDR(AW-1 downto 0)) + to_unsigned(8 * (by * BLK * NCOL + bx * BLK), AW);
          end if;
          if bx = NBLK-1 and by = NBLK-1 then c_last <= '1'; else c_last <= '0'; end if;
          if bx = NBLK-1 then
            bx <= 0;
            if by = NBLK-1 then by <= 0; else by <= by + 1; end if;
          else
            bx <= bx + 1;
          end if;
          c_n <= c_n + 1;
          done_i <= '0';                                       -- a run is in progress
        end if;

        -- ---------------- hand a full pair to the send side ---------------
        -- (also in the cycle in which the previous pair's last beat goes out)
        move := c_n = 2 and (s_full = '0' or w_done);
        if move then
          sbuf <= cbuf; s_base <= c_base; s_last <= c_last; s_full <= '1';
          c_n <= 0;
          aw_row <= 0; aw_off <= 0; aw_beats <= 0;
          w_idx <= 0; w_row <= 0; w_off <= 0;
        elsif w_done then
          s_full <= '0';
        end if;

        -- ---------------- AW: requests, back to back ----------------------
        if aw_fire then awvalid_i <= '0'; end if;
        if (awvalid_i = '0' or aw_fire) and not move and aw_row < BLK and o < MAX_OUTSTANDING then
          a   := beat_addr(s_base, aw_row, aw_off);
          len := BPR - aw_off;
          if to_4k(a) < len then len := to_4k(a); end if;      -- never cross 4 KB
          awaddr_i  <= a;
          awlen_i   <= to_unsigned(len - 1, 8);
          awvalid_i <= '1';
          aw_beats  <= aw_beats + len;
          if aw_off + len = BPR then aw_row <= aw_row + 1; aw_off <= 0;
          else aw_off <= aw_off + len; end if;
        end if;

        -- ---------------- W: 25 beats per pair ----------------------------
        if move then
          wvalid_i <= '0';
        else
          nb := w_idx;
          if w_fire then nb := w_idx + 1; end if;
          w_idx <= nb;
          if w_fire then                                       -- row / beat of w_idx + 1
            if w_off = BPR-1 then
              w_off <= 0;
              if w_row < BLK-1 then w_row <= w_row + 1; end if;
            else
              w_off <= w_off + 1;
            end if;
          end if;
          if nb < BPP and nb < aw_beats then wvalid_i <= '1'; else wvalid_i <= '0'; end if;
        end if;
        if w_done and s_last = '1' then last_sent <= '1'; end if;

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
  m_axi_gmem_AWSIZE   <= "100";                          -- 16 bytes per beat
  m_axi_gmem_AWBURST  <= "01";                           -- INCR
  m_axi_gmem_AWLOCK   <= "00";
  m_axi_gmem_AWCACHE  <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_CACHE_VALUE, 4));
  m_axi_gmem_AWPROT   <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_PROT_VALUE, 3));
  m_axi_gmem_AWQOS    <= (others => '0');
  m_axi_gmem_AWREGION <= (others => '0');
  m_axi_gmem_AWUSER   <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_USER_VALUE, C_M_AXI_GMEM_AWUSER_WIDTH));

  m_axi_gmem_WVALID   <= wvalid_i;
  -- beat w_idx = row w_idx/5, beat w_idx mod 5 of that row: values 2b (low) and 2b+1 (high)
  -- pragma translate_off
  assert w_idx >= BPP or (w_row = w_idx / BPR and w_off = w_idx mod BPR)
    report "writer v4: row/beat counters differ from the division" severity failure;
  -- pragma translate_on
  m_axi_gmem_WDATA    <= sbuf(w_row * PROW + 2 * w_off + 1) & sbuf(w_row * PROW + 2 * w_off)
                         when w_idx < BPP else (others => '0');
  m_axi_gmem_WSTRB    <= (others => '1');
  m_axi_gmem_WLAST    <= '1' when w_idx < BPP and
                                  (w_off = BPR-1 or to_4k(beat_addr(s_base, w_row, w_off)) = 1)
                         else '0';
  m_axi_gmem_WID      <= (others => '0');
  m_axi_gmem_WUSER    <= std_logic_vector(to_unsigned(C_M_AXI_GMEM_USER_VALUE, C_M_AXI_GMEM_WUSER_WIDTH));

  m_axi_gmem_BREADY   <= '1';

  -- read channel unused
  m_axi_gmem_ARVALID  <= '0';
  m_axi_gmem_ARADDR   <= (others => '0');
  m_axi_gmem_ARID     <= (others => '0');
  m_axi_gmem_ARLEN    <= (others => '0');
  m_axi_gmem_ARSIZE   <= "100";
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
