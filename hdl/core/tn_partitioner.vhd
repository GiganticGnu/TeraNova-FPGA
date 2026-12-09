-- =============================================================================
-- hdl/core/tn_partitioner.vhd  --  since board step 9 (fixed-point), branch teranova-steps
-- Partitioner v10 (ladder rung 9, sim/steps/9_fixed_point/), the same file as
-- hdl/rung9/tn_partitioner_v10.vhd of branch teranova-final.
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- matrix_partitioner_B  --  variant v10 (ladder step 9_fixed_point, 2 Dec 2026)
-- TeraNova FPGA project, Kai Janssen.
--
-- Same as v9 (A and B loaded in parallel through two AXI read ports, then a
-- block pair every cycle), but the values are DATA_W-bit fixed point (16 bits)
-- instead of 64-bit integers:
--   * A and B are stored in DDR as packed 16-bit values, row major, so one
--     128-bit read beat carries EIGHT values (v9: two). A matrix is
--     5000 bytes = 313 beats instead of 1250.
--   * Eight values per beat would hit the same bank twice with the v9 bank
--     layout (columns c and c+5 of one row). So every matrix now has 50 banks
--     of depth 50 instead of 25 of depth 100:
--         bank = (r mod 5) * 10 + (c mod 10)      address = (r / 5) * 5 + c / 10
--     Eight consecutive values of a row then always go to eight different
--     banks, and a 5x5 block is still read in ONE cycle: block column p lies
--     in banks (c mod 10) = 0..4 if p is even, 5..9 if p is odd, so all 50
--     banks are read at one address and a 2:1 multiplexer picks the half.
--   * Every bank has ONE write port (the lane that targets it is selected
--     first), so Vivado can map the banks to LUT RAM.
--   * Values beyond the end of the matrix in the last beat (2500 is not a
--     multiple of 8) are ignored.
-- Requirements: a_base and b_base 16-byte aligned; N a multiple of 10.
-- data_out_A/B: 25 x DATA_W bits, element 0 in the most significant position
-- (as before). valid/ready and the order of the block pairs are as in v8/v9.
--
-- Revision 3 Dec 2026 (for the board): NO division or modulo of signals any
-- more. Vivado 2025.1.1 synthesised 'integer / 5' with a too narrow quotient
-- in partitioner v6 ([Synth 8-5863], found by Badr on the ZCU102); simulation
-- cannot see that. The row and column of every received value are now kept as
-- counters split into (block, position inside the block), and the half/parity
-- of p and j are taken from their bits. Same behaviour, same cycle count.
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity tn_partitioner is
  generic (
    N          : integer := 50;
    B          : integer := 5;
    WORD_WIDTH : integer := 16;   -- DATA_W: bits per value
    MAX_OUT    : integer := 8     -- read bursts in flight, per port
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    start : in  std_logic;

    a_base : in std_logic_vector(63 downto 0);
    b_base : in std_logic_vector(63 downto 0);

    m_axi_rd_ARVALID : out std_logic;
    m_axi_rd_ARREADY : in  std_logic;
    m_axi_rd_ARADDR  : out std_logic_vector(63 downto 0);
    m_axi_rd_ARLEN   : out std_logic_vector(7 downto 0);
    m_axi_rd_ARSIZE  : out std_logic_vector(2 downto 0);
    m_axi_rd_ARBURST : out std_logic_vector(1 downto 0);
    m_axi_rd_ARCACHE : out std_logic_vector(3 downto 0);
    m_axi_rd_ARPROT  : out std_logic_vector(2 downto 0);
    m_axi_rd_RVALID  : in  std_logic;
    m_axi_rd_RREADY  : out std_logic;
    m_axi_rd_RDATA   : in  std_logic_vector(127 downto 0);
    m_axi_rd_RLAST   : in  std_logic;
    m_axi_rd_RRESP   : in  std_logic_vector(1 downto 0);

    m_axi_rd2_ARVALID : out std_logic;
    m_axi_rd2_ARREADY : in  std_logic;
    m_axi_rd2_ARADDR  : out std_logic_vector(63 downto 0);
    m_axi_rd2_ARLEN   : out std_logic_vector(7 downto 0);
    m_axi_rd2_ARSIZE  : out std_logic_vector(2 downto 0);
    m_axi_rd2_ARBURST : out std_logic_vector(1 downto 0);
    m_axi_rd2_ARCACHE : out std_logic_vector(3 downto 0);
    m_axi_rd2_ARPROT  : out std_logic_vector(2 downto 0);
    m_axi_rd2_RVALID  : in  std_logic;
    m_axi_rd2_RREADY  : out std_logic;
    m_axi_rd2_RDATA   : in  std_logic_vector(127 downto 0);
    m_axi_rd2_RLAST   : in  std_logic;
    m_axi_rd2_RRESP   : in  std_logic_vector(1 downto 0);

    data_out_A : out std_logic_vector((B*B*WORD_WIDTH)-1 downto 0);
    data_out_B : out std_logic_vector((B*B*WORD_WIDTH)-1 downto 0);

    valid : out std_logic;
    ready : in  std_logic
  );
end entity;

architecture rtl of tn_partitioner is
  constant W      : integer := WORD_WIDTH;
  constant EPB    : integer := 128 / W;                    -- values per beat (8)
  constant NB     : integer := N / B;                      -- 10 blocks per row
  constant NH     : integer := N / (2*B);                  -- 5 double-block columns
  constant NBANK  : integer := 2 * B * B;                  -- 50 banks per matrix
  constant DEPTH  : integer := NB * NH;                    -- 50 words per bank
  constant NVAL   : integer := N * N;                      -- 2500 values
  constant BEATS  : integer := (NVAL + EPB - 1) / EPB;     -- 313 beats per matrix

  type state_t is (IDLE, LOAD, COMPUTE);
  signal state : state_t := IDLE;

  type sl2    is array (0 to 1) of std_logic;
  type u64_2  is array (0 to 1) of unsigned(63 downto 0);
  type i2     is array (0 to 1) of integer;
  type d128_2 is array (0 to 1) of std_logic_vector(127 downto 0);

  signal ar_valid  : sl2 := (others => '0');
  signal ar_addr   : u64_2 := (others => (others => '0'));
  signal ar_len    : i2 := (others => 0);
  signal iss_done  : sl2 := (others => '1');
  signal iss_beat  : i2 := (others => 0);
  signal in_flight : i2 := (others => 0);
  signal rcv       : i2 := (others => 0);        -- beats received
  -- row r and column c of lane 0 of the next beat, kept split up so that no
  -- division is needed:  r = r_blk*B + r_in,  c = c_dbl*(2*B) + c_in
  type rb2 is array (0 to 1) of integer range 0 to NB;        -- NB only after the last row
  type ri2 is array (0 to 1) of integer range 0 to B-1;
  type cd2 is array (0 to 1) of integer range 0 to NH-1;
  type ci2 is array (0 to 1) of integer range 0 to 2*B-1;
  signal rcv_rb    : rb2 := (others => 0);
  signal rcv_ri    : ri2 := (others => 0);
  signal rcv_cd    : cd2 := (others => 0);
  signal rcv_ci    : ci2 := (others => 0);
  signal ld_done   : sl2 := (others => '0');

  -- registered per-lane write information, per port
  type lane_sl  is array (0 to 1, 0 to EPB-1) of std_logic;
  type lane_int is array (0 to 1, 0 to EPB-1) of integer range 0 to NBANK-1;
  type lane_adr is array (0 to 1, 0 to EPB-1) of integer range 0 to DEPTH-1;
  type lane_dat is array (0 to 1, 0 to EPB-1) of std_logic_vector(W-1 downto 0);
  signal l_valid : lane_sl := (others => (others => '0'));
  signal l_bank  : lane_int := (others => (others => 0));
  signal l_addr  : lane_adr := (others => (others => 0));
  signal l_data  : lane_dat := (others => (others => (others => '0')));
  signal w_last  : sl2 := (others => '0');

  signal arready, rvalid, rlast, rready : sl2;
  signal rdata : d128_2;

  type word_arr_t is array (0 to NBANK-1) of std_logic_vector(W-1 downto 0);
  type blk_arr_t  is array (0 to B*B-1) of std_logic_vector(W-1 downto 0);
  signal rdA, rdB : word_arr_t;
  signal raddrA, raddrB : integer range 0 to DEPTH-1 := 0;

  signal i_blk, j_blk, p_blk : integer range 0 to NB-1 := 0;
  signal outA_reg  : std_logic_vector((B*B*W)-1 downto 0) := (others => '0');
  signal outB_reg  : std_logic_vector((B*B*W)-1 downto 0) := (others => '0');
  signal valid_reg : std_logic := '0';
  signal en, rd_en : std_logic;
  signal iss_on    : std_logic := '0';
  signal v1, v2    : std_logic := '0';
  signal parA1, parB1, parA2, parB2 : integer range 0 to 1 := 0;   -- which half of the banks
  signal n_out     : integer range 0 to NB*NB*NB := 0;

  signal start_d, start_pulse : std_logic := '0';

  -- 25 values of a block from the 50 banks: half h (0 = columns 0..4, 1 = 5..9)
  function pick(words : word_arr_t; h : integer) return std_logic_vector is
    variable v : std_logic_vector((B*B*W)-1 downto 0);
  begin
    for rr in 0 to B-1 loop
      for cc in 0 to B-1 loop
        v((B*B-1-(rr*B+cc))*W + W-1 downto (B*B-1-(rr*B+cc))*W) := words(rr*2*B + h*B + cc);
      end loop;
    end loop;
    return v;
  end function;

  -- beats until the next 4 KB boundary from a 16-byte aligned address (1..256)
  function to_4k(a : unsigned(63 downto 0)) return integer is
  begin
    return 256 - to_integer(a(11 downto 4));
  end function;

  -- n / 2 and n mod 2 of a small natural number, as bit operations
  function half(x : integer) return integer is
  begin
    return to_integer(shift_right(to_unsigned(x, 8), 1));
  end function;
  function par(x : integer) return integer is
    variable u : unsigned(7 downto 0);
  begin
    u := to_unsigned(x, 8);
    if u(0) = '1' then return 1; else return 0; end if;
  end function;

begin
  assert EPB <= 2*B report "partitioner v10: more values per beat than banks per bank row" severity failure;
  assert N mod (2*B) = 0 report "partitioner v10: N must be a multiple of 2*B" severity failure;

  m_axi_rd_ARVALID  <= ar_valid(0);  m_axi_rd2_ARVALID  <= ar_valid(1);
  m_axi_rd_ARADDR   <= std_logic_vector(ar_addr(0));  m_axi_rd2_ARADDR <= std_logic_vector(ar_addr(1));
  m_axi_rd_ARLEN    <= std_logic_vector(to_unsigned(ar_len(0), 8));
  m_axi_rd2_ARLEN   <= std_logic_vector(to_unsigned(ar_len(1), 8));
  m_axi_rd_ARSIZE   <= "100";  m_axi_rd2_ARSIZE  <= "100";
  m_axi_rd_ARBURST  <= "01";   m_axi_rd2_ARBURST <= "01";
  m_axi_rd_ARCACHE  <= "0011"; m_axi_rd2_ARCACHE <= "0011";
  m_axi_rd_ARPROT   <= "000";  m_axi_rd2_ARPROT  <= "000";
  arready(0) <= m_axi_rd_ARREADY;  arready(1) <= m_axi_rd2_ARREADY;
  rvalid(0)  <= m_axi_rd_RVALID;   rvalid(1)  <= m_axi_rd2_RVALID;
  rlast(0)   <= m_axi_rd_RLAST;    rlast(1)   <= m_axi_rd2_RLAST;
  rdata(0)   <= m_axi_rd_RDATA;    rdata(1)   <= m_axi_rd2_RDATA;
  rready(0)  <= '1' when state = LOAD and ld_done(0) = '0' else '0';
  rready(1)  <= '1' when state = LOAD and ld_done(1) = '0' else '0';
  m_axi_rd_RREADY  <= rready(0);
  m_axi_rd2_RREADY <= rready(1);

  en    <= '1' when valid_reg = '0' or ready = '1' else '0';
  rd_en <= '1' when state = COMPUTE and en = '1' else '0';

  data_out_A <= outA_reg;
  data_out_B <= outB_reg;
  valid      <= valid_reg;

  -- 50 banks per matrix, each with one write port (the lane aimed at it) and
  -- a registered read port.
  gen_banks : for k in 0 to NBANK-1 generate
    type bank_t is array (0 to DEPTH-1) of std_logic_vector(W-1 downto 0);
    signal memA, memB : bank_t;
    signal weA, weB : std_logic;
    signal waA, waB : integer range 0 to DEPTH-1;
    signal wdA, wdB : std_logic_vector(W-1 downto 0);
  begin
    -- select the lane that writes this bank (at most one per port and cycle)
    process(l_valid, l_bank, l_addr, l_data)
    begin
      weA <= '0'; waA <= 0; wdA <= (others => '0');
      weB <= '0'; waB <= 0; wdB <= (others => '0');
      for l in 0 to EPB-1 loop
        if l_valid(0, l) = '1' and l_bank(0, l) = k then
          weA <= '1'; waA <= l_addr(0, l); wdA <= l_data(0, l);
        end if;
        if l_valid(1, l) = '1' and l_bank(1, l) = k then
          weB <= '1'; waB <= l_addr(1, l); wdB <= l_data(1, l);
        end if;
      end loop;
    end process;

    process(clk)
    begin
      if rising_edge(clk) then
        if weA = '1' then memA(waA) <= wdA; end if;
        if weB = '1' then memB(waB) <= wdB; end if;
        if rd_en = '1' then
          rdA(k) <= memA(raddrA);
          rdB(k) <= memB(raddrB);
        end if;
      end if;
    end process;
  end generate;

  process(clk)
    variable ni, nj, np : integer;
    variable last_block : boolean;
    variable ar_hs, r_hs : boolean;
    variable left, len : integer;
    variable rb, ri, cd, ci : integer;
    variable base : unsigned(63 downto 0);
    variable ld_d : sl2;
    variable lw   : boolean;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= IDLE; valid_reg <= '0';
        ar_valid <= (others => '0'); iss_done <= (others => '1'); iss_beat <= (others => 0);
        in_flight <= (others => 0); rcv <= (others => 0);
        rcv_rb <= (others => 0); rcv_ri <= (others => 0); rcv_cd <= (others => 0); rcv_ci <= (others => 0);
        l_valid <= (others => (others => '0')); w_last <= (others => '0'); ld_done <= (others => '0');
        i_blk <= 0; j_blk <= 0; p_blk <= 0;
        start_d <= '0'; start_pulse <= '0';
        iss_on <= '0'; v1 <= '0'; v2 <= '0'; n_out <= 0;
      else
        start_pulse <= start and (not start_d);
        start_d     <= start;
        l_valid <= (others => (others => '0')); w_last <= (others => '0');

        case state is
          when IDLE =>
            valid_reg <= '0';
            if start_pulse = '1' then
              ar_valid <= (others => '0'); iss_done <= (others => '0'); iss_beat <= (others => 0);
              in_flight <= (others => 0); rcv <= (others => 0);
              rcv_rb <= (others => 0); rcv_ri <= (others => 0); rcv_cd <= (others => 0); rcv_ci <= (others => 0);
              ld_done <= (others => '0');
              state <= LOAD;
            end if;

          when LOAD =>
            ld_d := ld_done;
            for ch in 0 to 1 loop
              ar_hs := (ar_valid(ch) = '1' and arready(ch) = '1');
              r_hs  := (rvalid(ch) = '1' and rready(ch) = '1');
              -- ---- address side (as v9)
              if ar_hs then ar_valid(ch) <= '0'; end if;
              if ar_hs and not (r_hs and rlast(ch) = '1') then
                in_flight(ch) <= in_flight(ch) + 1;
              elsif r_hs and rlast(ch) = '1' and not ar_hs then
                in_flight(ch) <= in_flight(ch) - 1;
              end if;
              if (ar_valid(ch) = '0' or ar_hs) and iss_done(ch) = '0' and
                 (in_flight(ch) + boolean'pos(ar_hs) < MAX_OUT) then
                if ch = 0 then base := unsigned(a_base); else base := unsigned(b_base); end if;
                base := base + to_unsigned(iss_beat(ch) * 16, 64);
                left := BEATS - iss_beat(ch);
                len  := left;
                if len > 256 then len := 256; end if;
                if len > to_4k(base) then len := to_4k(base); end if;
                ar_valid(ch) <= '1'; ar_addr(ch) <= base; ar_len(ch) <= len - 1;
                if iss_beat(ch) + len = BEATS then
                  iss_beat(ch) <= 0; iss_done(ch) <= '1';
                else
                  iss_beat(ch) <= iss_beat(ch) + len;
                end if;
              end if;
              -- ---- data side: EPB values per beat, each to its own bank
              if r_hs then
                for l in 0 to EPB-1 loop
                  -- position of lane l: column c + l, possibly in the next row
                  -- (l < 2*B, so at most one carry into c_dbl and one row step)
                  rb := rcv_rb(ch); ri := rcv_ri(ch); cd := rcv_cd(ch); ci := rcv_ci(ch) + l;
                  if ci >= 2*B then ci := ci - 2*B; cd := cd + 1; end if;
                  if cd = NH then
                    cd := 0;
                    if ri = B-1 then ri := 0; rb := rb + 1; else ri := ri + 1; end if;
                  end if;
                  if rb >= NB then rb := 0; end if;    -- only lanes after the end (not written)
                  if rcv(ch) * EPB + l < NVAL then l_valid(ch, l) <= '1'; end if;
                  l_bank(ch, l) <= ri * 2 * B + ci;   -- (r mod B)*2B + (c mod 2B)
                  l_addr(ch, l) <= rb * NH + cd;      -- (r / B)*NH + c / 2B
                  l_data(ch, l) <= rdata(ch)(W*l + W-1 downto W*l);
                end loop;
                if rcv(ch) = BEATS - 1 then w_last(ch) <= '1'; end if;
                rcv(ch) <= rcv(ch) + 1;
                -- lane 0 of the next beat: column c + EPB (EPB <= 2*B: one carry at most)
                ci := rcv_ci(ch) + EPB; cd := rcv_cd(ch); ri := rcv_ri(ch); rb := rcv_rb(ch);
                if ci >= 2*B then
                  ci := ci - 2*B;
                  if cd = NH-1 then
                    cd := 0;
                    if ri = B-1 then ri := 0; rb := rb + 1; else ri := ri + 1; end if;
                  else
                    cd := cd + 1;
                  end if;
                end if;
                rcv_ci(ch) <= ci; rcv_cd(ch) <= cd; rcv_ri(ch) <= ri; rcv_rb(ch) <= rb;
              end if;
              -- the last beat of this matrix is written into the banks at this edge
              if w_last(ch) = '1' then ld_d(ch) := '1'; end if;
            end loop;
            ld_done <= ld_d;
            if ld_d(0) = '1' and ld_d(1) = '1' then
              i_blk <= 0; j_blk <= 0; p_blk <= 0;
              iss_on <= '1'; v1 <= '0'; v2 <= '0'; n_out <= 0;
              state <= COMPUTE;
            end if;

          when COMPUTE =>
            if en = '1' then
              -- stage 2: output register, the right half of the banks
              valid_reg <= v2;
              if v2 = '1' then
                outA_reg <= pick(rdA, parA2);
                outB_reg <= pick(rdB, parB2);
              end if;
              -- stage 1: banks are read at this edge
              v2 <= v1; parA2 <= parA1; parB2 <= parB1;
              -- stage 0: addresses of the next block pair A(i,p), B(p,j)
              if iss_on = '1' then
                raddrA <= i_blk * NH + half(p_blk);  parA1 <= par(p_blk);
                raddrB <= p_blk * NH + half(j_blk);  parB1 <= par(j_blk);
                v1 <= '1';
                last_block := (i_blk = NB-1) and (j_blk = NB-1) and (p_blk = NB-1);
                if last_block then
                  iss_on <= '0';
                else
                  ni := i_blk; nj := j_blk; np := p_blk;
                  if p_blk < NB-1 then
                    np := p_blk + 1;
                  else
                    np := 0;
                    if j_blk < NB-1 then
                      nj := j_blk + 1;
                    else
                      nj := 0;
                      if i_blk < NB-1 then ni := i_blk + 1; else ni := 0; end if;
                    end if;
                  end if;
                  i_blk <= ni; j_blk <= nj; p_blk <= np;
                end if;
              else
                v1 <= '0';
              end if;
            end if;
            if valid_reg = '1' and ready = '1' then
              if n_out = NB * NB * NB - 1 then
                state <= IDLE; v1 <= '0'; v2 <= '0'; valid_reg <= '0'; n_out <= 0;
              else
                n_out <= n_out + 1;
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
