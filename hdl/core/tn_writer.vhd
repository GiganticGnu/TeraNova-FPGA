-- =============================================================================
-- hdl/core/tn_writer.vhd  --  since board step 9 (fixed-point), branch teranova-steps
-- Writer v5, fixed-point bands (ladder rung 9, sim/steps/9_fixed_point/writer/,
-- = hdl/rung9/tn_writer_v5.vhd of branch teranova-final).
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- RAM_INTERFACE  --  writer v5: fixed-point C, whole bands
-- (ladder step 9_fixed_point, 2 Dec 2026). TeraNova FPGA project, Kai Janssen.
--
-- Based on writer v4 (128-bit beats, responses only counted, 'done' after the
-- last response). Same entity name and AXI ports; the values of C are now
-- DATA_W = 16 bits (Q8.8), so data_dout is 25 x 16 = 400 bits per block and a
-- 128-bit beat carries EIGHT values.
--
-- A row of a 5x5 block is only 10 bytes and a row of C 100 bytes, so with 16-bit
-- values no block or pair of blocks fills whole 16-byte beats. Instead the
-- writer now collects a whole BAND: the 10 blocks (i, 0..9) of one block row,
-- i.e. 5 complete rows of C = 250 values = 500 CONSECUTIVE bytes in DDR
-- (C is row major). A band starts at byte 500*i, which is 4*i mod 16 bytes
-- into a beat, so it is written as 32 beats from the 16-byte boundary below it;
-- the byte strobes (WSTRB) switch off the bytes before the band and after it
-- (they belong to the neighbouring bands and are written by those).
--   collect buffer : 256 slots; value v of band i goes to slot v + sh,
--                    sh = (250*i) mod 8 = (2*i) mod 8, so that slot 8k+l is
--                    lane l of beat k
--   send buffer    : the previous band, written as 32 beats (one burst,
--                    split at a 4 KB boundary)
-- 10 bands x 32 beats = 320 beats for the whole C (writer v4: 1250 beats).
-- Requirements: DDR (byte address of C) 16-byte aligned. The last beat of the
-- last band may address up to 8 bytes after C, with their strobes off.
-- 'done' and bresp_err_count behave as in writer v3/v4.
--
-- Revision 3 Dec 2026 (for the board): no division or modulo of signals. The
-- start slot sh = (by*BANDV) mod EPB is taken from the low bits (EPB is a power
-- of two), and the 25 values of a block are placed with a row/column loop
-- instead of e / BLK and e mod BLK. Same behaviour, same cycle count.
-- (Vivado 2025.1.1 synthesised 'integer / 5' wrongly in partitioner v6.)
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
    MAX_OUTSTANDING : INTEGER := 16;           -- bursts in flight (1..255)
    DATA_W : INTEGER := 16 );                   -- bits per value of C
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
    data_dout : IN STD_LOGIC_VECTOR (25*DATA_W-1 downto 0);
    data_empty_n : IN STD_LOGIC;
    data_read : OUT STD_LOGIC;
    done : OUT STD_LOGIC_VECTOR (0 downto 0) );
end;

architecture rtl of tn_writer is
  constant BLK    : integer := 5;                  -- block is 5 x 5
  constant NCOL   : integer := 50;                 -- C is 50 x 50
  constant NBLK   : integer := 10;                 -- 10 x 10 blocks
  constant AW     : integer := C_M_AXI_GMEM_ADDR_WIDTH;
  constant EPB    : integer := 128 / DATA_W;       -- values per beat (8)
  constant BPV    : integer := DATA_W / 8;         -- bytes per value (2)
  constant BANDV  : integer := BLK * NCOL;         -- values per band (250)
  -- a band starts up to EPB-2 slots into its first beat (BANDV is even)
  constant BPB    : integer := (BANDV + (EPB - 2) + EPB - 1) / EPB;   -- beats per band (32)
  constant SLOTS  : integer := BPB * EPB;          -- 256
  type buf_t is array (0 to SLOTS-1) of std_logic_vector(DATA_W-1 downto 0);

  signal rst      : std_logic;
  signal take     : std_logic;

  -- collect buffer (band being received)
  signal cbuf     : buf_t := (others => (others => '0'));
  signal c_n      : integer range 0 to NBLK := 0;          -- blocks in the collect buffer
  signal c_sh     : integer range 0 to EPB-1 := 0;
  signal c_base   : unsigned(AW-1 downto 0) := (others => '0');
  signal c_last   : std_logic := '0';
  signal bx, by   : integer range 0 to NBLK-1 := 0;        -- position of the NEXT block

  -- send buffer (band being written)
  signal sbuf     : buf_t := (others => (others => '0'));
  signal s_sh     : integer range 0 to EPB-1 := 0;
  signal s_full   : std_logic := '0';
  signal s_base   : unsigned(AW-1 downto 0) := (others => '0');
  signal s_last   : std_logic := '0';

  -- AW side
  signal aw_beat  : integer range 0 to BPB := BPB;         -- next beat to request (BPB = none)
  signal awvalid_i: std_logic := '0';
  signal awaddr_i : unsigned(AW-1 downto 0) := (others => '0');
  signal awlen_i  : unsigned(7 downto 0) := (others => '0');

  -- W side
  signal w_idx    : integer range 0 to BPB := BPB;
  signal wvalid_i : std_logic := '0';
  signal wdata_i  : std_logic_vector(127 downto 0);
  signal wstrb_i  : std_logic_vector(15 downto 0);

  -- B side / end of run
  signal outst    : integer range 0 to 255 := 0;
  signal last_sent: std_logic := '0';
  signal done_i   : std_logic := '0';
  signal bresp_err_count : integer := 0;

  -- beats until the next 4 KB boundary from byte address a (1..256)
  function to_4k(a : unsigned) return integer is
  begin
    return 256 - to_integer(a(11 downto 4));
  end function;

  -- (by * BANDV) mod EPB for EPB a power of two: keep the low bits
  function band_shift(blk_row : integer) return integer is
    variable u : unsigned(15 downto 0);
  begin
    u := to_unsigned(blk_row * BANDV, 16) and to_unsigned(EPB - 1, 16);
    return to_integer(u);
  end function;
begin
  assert C_M_AXI_GMEM_DATA_WIDTH = 128 report "writer v5 needs a 128-bit AXI port" severity failure;
  assert DATA_W = 16 or DATA_W = 32 report "writer v5: DATA_W must be 16 or 32" severity failure;
  assert EPB = 8 or EPB = 4 report "writer v5: values per beat must be a power of two" severity failure;
  rst <= not ap_rst_n;

  take      <= '1' when rst = '0' and c_n < NBLK and data_empty_n = '1' else '0';
  data_read <= take;

  process(ap_clk)
    variable aw_fire, w_fire, b_fire, w_done, move : boolean;
    variable len, nb, o, sh : integer;
    variable a : unsigned(AW-1 downto 0);
  begin
    if rising_edge(ap_clk) then
      if rst = '1' then
        c_n <= 0; bx <= 0; by <= 0; c_last <= '0';
        s_full <= '0'; s_last <= '0';
        aw_beat <= BPB; awvalid_i <= '0';
        w_idx <= BPB; wvalid_i <= '0';
        outst <= 0; last_sent <= '0'; done_i <= '0'; bresp_err_count <= 0;
      else
        aw_fire := awvalid_i = '1' and m_axi_gmem_AWREADY = '1';
        w_fire  := wvalid_i = '1' and m_axi_gmem_WREADY = '1';
        b_fire  := m_axi_gmem_BVALID = '1';                    -- BREADY is always 1
        w_done  := w_fire and w_idx = BPB-1;                   -- last beat of the band

        o := outst;
        if aw_fire then o := o + 1; end if;
        if b_fire then
          o := o - 1;
          if m_axi_gmem_BRESP /= "00" then bresp_err_count <= bresp_err_count + 1; end if;
        end if;
        outst <= o;

        -- ---------------- collect a block into the band ---------------------
        if take = '1' then
          sh := band_shift(by);
          -- value e = rr*BLK + cc of the block (row rr, column cc inside it)
          for rr in 0 to BLK-1 loop
            for cc in 0 to BLK-1 loop
              cbuf(sh + rr * NCOL + bx * BLK + cc)
                <= data_dout(DATA_W*(rr*BLK+cc) + DATA_W-1 downto DATA_W*(rr*BLK+cc));
            end loop;
          end loop;
          if bx = 0 then
            c_sh   <= sh;
            -- 16-byte boundary at or below the start of band 'by'
            c_base <= unsigned(DDR(AW-1 downto 0)) + to_unsigned(BPV * (by * BANDV - sh), AW);
          end if;
          if bx = NBLK-1 and by = NBLK-1 then c_last <= '1'; else c_last <= '0'; end if;
          if bx = NBLK-1 then
            bx <= 0;
            if by = NBLK-1 then by <= 0; else by <= by + 1; end if;
          else
            bx <= bx + 1;
          end if;
          c_n <= c_n + 1;
          done_i <= '0';
        end if;

        -- ---------------- hand a full band to the send side ------------------
        move := c_n = NBLK and (s_full = '0' or w_done);
        if move then
          sbuf <= cbuf; s_sh <= c_sh; s_base <= c_base; s_last <= c_last; s_full <= '1';
          c_n <= 0;
          aw_beat <= 0;
          w_idx <= 0;
        elsif w_done then
          s_full <= '0';
        end if;

        -- ---------------- AW: one burst per band (two at a 4 KB boundary) ----
        if aw_fire then awvalid_i <= '0'; end if;
        if (awvalid_i = '0' or aw_fire) and not move and aw_beat < BPB and o < MAX_OUTSTANDING then
          a   := s_base + to_unsigned(16 * aw_beat, AW);
          len := BPB - aw_beat;
          if to_4k(a) < len then len := to_4k(a); end if;
          awaddr_i  <= a;
          awlen_i   <= to_unsigned(len - 1, 8);
          awvalid_i <= '1';
          aw_beat   <= aw_beat + len;
        end if;

        -- ---------------- W: 32 beats per band --------------------------------
        if move then
          wvalid_i <= '0';
        else
          nb := w_idx;
          if w_fire then nb := w_idx + 1; end if;
          w_idx <= nb;
          if nb < BPB and nb < aw_beat then wvalid_i <= '1'; else wvalid_i <= '0'; end if;
        end if;
        if w_done and s_last = '1' then last_sent <= '1'; end if;

        -- ---------------- end of run ------------------------------------------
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
  -- beat w_idx carries buffer slots 8*w_idx .. 8*w_idx+7 (lane 0 = lowest address)
  process(w_idx, sbuf, s_sh)
    variable d : std_logic_vector(127 downto 0);
    variable s : std_logic_vector(15 downto 0);
    variable x : integer;
  begin
    d := (others => '0'); s := (others => '0');
    if w_idx < BPB then
      for l in 0 to EPB-1 loop
        x := EPB * w_idx + l;
        d(DATA_W*l + DATA_W-1 downto DATA_W*l) := sbuf(x);
        if x >= s_sh and x < s_sh + BANDV then
          s(BPV*l + BPV-1 downto BPV*l) := (others => '1');
        end if;
      end loop;
    end if;
    wdata_i <= d; wstrb_i <= s;
  end process;
  m_axi_gmem_WDATA    <= wdata_i;
  m_axi_gmem_WSTRB    <= wstrb_i;
  m_axi_gmem_WLAST    <= '1' when w_idx < BPB and
                                  (w_idx = BPB-1 or to_4k(s_base + to_unsigned(16 * w_idx, AW)) = 1)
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
