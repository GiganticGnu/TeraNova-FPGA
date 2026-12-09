-- =============================================================================
-- hdl/core/tn_partitioner.vhd  --  since board step 8 (parallel-load), branch teranova-steps
-- Partitioner v9 (ladder rung 8, sim/steps/8_parallel_load/), board revision
-- without division (see below).
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- matrix_partitioner_B  --  variant v9 (ladder step 8_parallel_load, 2 Dec 2026)
--
-- Same as v8 (streaming compute: a block pair every cycle), but A and B are
-- loaded AT THE SAME TIME through TWO AXI4 read masters instead of one after
-- the other through one:
--   m_axi_rd_*   reads A from a_base   (as in v7/v8)
--   m_axi_rd2_*  reads B from b_base   (new port; for a second S_AXI_HP port)
-- Each port has its own address generator (INCR bursts of 128-bit beats,
-- at most 256 beats, never across 4 KB, up to MAX_OUT in flight) and its own
-- write path into the A banks or the B banks, so both can write in the same
-- cycle. Loading ends when the last beat of BOTH matrices is written.
-- The bank layout, the compute pipeline and data_out_A/B, valid/ready are
-- identical to v8.
--
-- Board revision (9 Dec 2026, branch teranova-steps): no division or modulo of
-- signals (Vivado 2025.1.1 synthesised 'integer / 5' wrongly in partitioner v6,
-- [Synth 8-5863]). Per port, r mod 5, r / 5, c mod 5 and c / 5 of the element
-- being written are four small counters that step with the beat, and the beats
-- to the next 4 KB boundary come from address bits 11..4. Same behaviour and
-- cycle count; the simulation asserts the counters against the division.
-- Also one write port per bank memory (see gen_banks), so that the banks are
-- LUTRAM and not 1.5 million LUTs of registers (found by the Vivado check).
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity tn_partitioner is
  generic (
    N          : integer := 50;
    B          : integer := 5;
    WORD_WIDTH : integer := 64;
    MAX_OUT    : integer := 8     -- read bursts in flight, per port
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;  -- sync active-high
    start : in  std_logic;  -- can be a 1-cycle pulse

    a_base : in std_logic_vector(63 downto 0);   -- byte address of A in PS DDR
    b_base : in std_logic_vector(63 downto 0);   -- byte address of B in PS DDR

    -- AXI4 read master 1 (128-bit), reads A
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

    -- AXI4 read master 2 (128-bit), reads B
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
  constant NB     : integer := N / B;        -- 10
  constant NBANK  : integer := B * B;        -- 25
  constant DEPTH  : integer := NB * NB;      -- 100
  constant BEATS  : integer := N * N / 2;    -- 1250 beats per matrix

  type state_t is (IDLE, LOAD, COMPUTE);
  signal state : state_t := IDLE;

  -- per port: index 0 = A (m_axi_rd), 1 = B (m_axi_rd2)
  type sl2   is array (0 to 1) of std_logic;
  type u64_2 is array (0 to 1) of unsigned(63 downto 0);
  type i2    is array (0 to 1) of integer;
  type d64_2 is array (0 to 1) of std_logic_vector(63 downto 0);
  type d128_2 is array (0 to 1) of std_logic_vector(127 downto 0);

  signal ar_valid  : sl2 := (others => '0');
  signal ar_addr   : u64_2 := (others => (others => '0'));
  signal ar_len    : i2 := (others => 0);
  signal iss_done  : sl2 := (others => '1');
  signal iss_beat  : i2 := (others => 0);
  signal in_flight : i2 := (others => 0);
  signal rcv       : i2 := (others => 0);
  signal rcv_r     : i2 := (others => 0);
  signal rcv_c     : i2 := (others => 0);
  -- the same positions as quotient and remainder of 5, kept as counters
  signal rr_m, rr_d, rc_m, rc_d : i2 := (others => 0);   -- r mod B, r / B, c mod B, c / B
  signal ld_done   : sl2 := (others => '0');            -- last beat of this matrix written
  -- registered write of one beat (two elements) per port
  signal w_valid   : sl2 := (others => '0');
  signal w_last    : sl2 := (others => '0');
  signal w_bank0, w_bank1, w_addr0, w_addr1 : i2 := (others => 0);
  signal w_data0, w_data1 : d64_2 := (others => (others => '0'));

  signal arready, rvalid, rlast, rready : sl2;
  signal rdata : d128_2;

  -- ---------------- internal banks ------------------------------------------
  type word_arr_t is array (0 to NBANK-1) of std_logic_vector(63 downto 0);
  signal rdA, rdB : word_arr_t;
  signal raddrA, raddrB : integer range 0 to DEPTH-1 := 0;

  -- ---------------- compute ---------------------------------------------------
  signal i_blk, j_blk, p_blk : integer range 0 to NB-1 := 0;
  signal outA_reg  : std_logic_vector((NBANK*WORD_WIDTH)-1 downto 0) := (others => '0');
  signal outB_reg  : std_logic_vector((NBANK*WORD_WIDTH)-1 downto 0) := (others => '0');
  signal valid_reg : std_logic := '0';
  signal en        : std_logic;
  signal rd_en     : std_logic;
  signal iss_on    : std_logic := '0';
  signal v1, v2    : std_logic := '0';
  signal n_out     : integer range 0 to DEPTH*NB := 0;

  signal start_d, start_pulse : std_logic := '0';

  function pack_block(words : word_arr_t) return std_logic_vector is
    variable v : std_logic_vector((NBANK*WORD_WIDTH)-1 downto 0);
  begin
    for idx in 0 to NBANK-1 loop
      v((NBANK-1-idx)*WORD_WIDTH + WORD_WIDTH-1 downto (NBANK-1-idx)*WORD_WIDTH) := words(idx);
    end loop;
    return v;
  end function;

  function to_4k(a : unsigned(63 downto 0)) return integer is
  begin
    return 256 - to_integer(a(11 downto 4));   -- a is 16-byte aligned: no division
  end function;

begin
  -- port wiring
  m_axi_rd_ARVALID  <= ar_valid(0);  m_axi_rd2_ARVALID  <= ar_valid(1);
  m_axi_rd_ARADDR   <= std_logic_vector(ar_addr(0));  m_axi_rd2_ARADDR <= std_logic_vector(ar_addr(1));
  m_axi_rd_ARLEN    <= std_logic_vector(to_unsigned(ar_len(0), 8));
  m_axi_rd2_ARLEN   <= std_logic_vector(to_unsigned(ar_len(1), 8));
  m_axi_rd_ARSIZE   <= "100";  m_axi_rd2_ARSIZE  <= "100";      -- 16 bytes per beat
  m_axi_rd_ARBURST  <= "01";   m_axi_rd2_ARBURST <= "01";       -- INCR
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

  -- 25 banks per matrix; port 0 writes the A banks, port 1 the B banks,
  -- both in the same cycle if needed. Registered read, gated by rd_en.
  -- Board revision: ONE write port per bank memory, as in v8 and v10. The two
  -- values of a beat are in neighbouring columns, so always in two different
  -- banks: per bank and port at most one of them is written in a cycle. A select
  -- process picks it (address range 0..DEPTH-1); the memory itself then has a
  -- single write port, so Vivado can build it as LUTRAM. (With two write
  -- statements per memory and unconstrained integer addresses, Vivado 2025.1.1
  -- built all 50 banks from registers: 1.5 million LUTs, [Synth 8-4767].)
  -- pragma translate_off
  assert not (w_valid(0) = '1' and w_bank0(0) = w_bank1(0)) and
         not (w_valid(1) = '1' and w_bank0(1) = w_bank1(1))
    report "partitioner: both values of a beat go to the same bank" severity failure;
  -- pragma translate_on

  gen_banks : for k in 0 to NBANK-1 generate
    type bank_t is array (0 to DEPTH-1) of std_logic_vector(63 downto 0);
    signal memA, memB : bank_t;
    signal weA, weB : std_logic;
    signal waA, waB : integer range 0 to DEPTH-1;
    signal wdA, wdB : std_logic_vector(63 downto 0);
  begin
    -- select the value that writes this bank (port A -> memA, port B -> memB)
    process(w_valid, w_bank0, w_bank1, w_addr0, w_addr1, w_data0, w_data1)
    begin
      weA <= '0'; waA <= 0; wdA <= (others => '0');
      weB <= '0'; waB <= 0; wdB <= (others => '0');
      if w_valid(0) = '1' and w_bank0(0) = k then weA <= '1'; waA <= w_addr0(0); wdA <= w_data0(0); end if;
      if w_valid(0) = '1' and w_bank1(0) = k then weA <= '1'; waA <= w_addr1(0); wdA <= w_data1(0); end if;
      if w_valid(1) = '1' and w_bank0(1) = k then weB <= '1'; waB <= w_addr0(1); wdB <= w_data0(1); end if;
      if w_valid(1) = '1' and w_bank1(1) = k then weB <= '1'; waB <= w_addr1(1); wdB <= w_data1(1); end if;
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

  -- ---------------------------------------------------------------------------
  -- control
  -- ---------------------------------------------------------------------------
  process(clk)
    variable ni, nj, np : integer;
    variable last_block : boolean;
    variable ar_hs, r_hs : boolean;
    variable left, len : integer;
    variable c1_m : integer range 0 to B-1;
    variable c1_d : integer range 0 to NB-1;
    variable base : unsigned(63 downto 0);
    variable ld_d : sl2;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= IDLE; valid_reg <= '0';
        ar_valid <= (others => '0'); iss_done <= (others => '1'); iss_beat <= (others => 0);
        in_flight <= (others => 0); rcv <= (others => 0); rcv_r <= (others => 0); rcv_c <= (others => 0);
        rr_m <= (others => 0); rr_d <= (others => 0); rc_m <= (others => 0); rc_d <= (others => 0);
        w_valid <= (others => '0'); w_last <= (others => '0'); ld_done <= (others => '0');
        i_blk <= 0; j_blk <= 0; p_blk <= 0;
        start_d <= '0'; start_pulse <= '0';
        iss_on <= '0'; v1 <= '0'; v2 <= '0'; n_out <= 0;
      else
        start_pulse <= start and (not start_d);
        start_d     <= start;
        w_valid <= (others => '0'); w_last <= (others => '0');

        case state is
          when IDLE =>
            valid_reg <= '0';
            if start_pulse = '1' then
              ar_valid <= (others => '0'); iss_done <= (others => '0'); iss_beat <= (others => 0);
              in_flight <= (others => 0); rcv <= (others => 0); rcv_r <= (others => 0); rcv_c <= (others => 0);
              rr_m <= (others => 0); rr_d <= (others => 0); rc_m <= (others => 0); rc_d <= (others => 0);
              ld_done <= (others => '0');
              state <= LOAD;
            end if;

          when LOAD =>
            ld_d := ld_done;
            for ch in 0 to 1 loop
              ar_hs := (ar_valid(ch) = '1' and arready(ch) = '1');
              r_hs  := (rvalid(ch) = '1' and rready(ch) = '1');
              -- ---- address side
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
              -- ---- data side: two elements per beat into two banks
              if r_hs then
                -- second element of the beat: column rcv_c + 1
                if rc_m(ch) = B-1 then c1_m := 0; c1_d := rc_d(ch) + 1;
                else                   c1_m := rc_m(ch) + 1; c1_d := rc_d(ch); end if;
                -- pragma translate_off
                assert rr_m(ch) = rcv_r(ch) mod B and rr_d(ch) = rcv_r(ch) / B and
                       rc_m(ch) = rcv_c(ch) mod B and rc_d(ch) = rcv_c(ch) / B and
                       c1_m = (rcv_c(ch) + 1) mod B and c1_d = (rcv_c(ch) + 1) / B
                  report "partitioner: position counters differ from the division" severity failure;
                -- pragma translate_on
                w_valid(ch) <= '1';
                w_bank0(ch) <= rr_m(ch) * B + rc_m(ch);
                w_bank1(ch) <= rr_m(ch) * B + c1_m;
                w_addr0(ch) <= rr_d(ch) * NB + rc_d(ch);
                w_addr1(ch) <= rr_d(ch) * NB + c1_d;
                w_data0(ch) <= rdata(ch)(63 downto 0);
                w_data1(ch) <= rdata(ch)(127 downto 64);
                if rcv(ch) = BEATS - 1 then w_last(ch) <= '1'; end if;
                rcv(ch) <= rcv(ch) + 1;
                if rcv_c(ch) = N - 2 then
                  rcv_c(ch) <= 0; rc_m(ch) <= 0; rc_d(ch) <= 0;
                  if rcv_r(ch) = N - 1 then
                    rcv_r(ch) <= 0; rr_m(ch) <= 0; rr_d(ch) <= 0;
                  else
                    rcv_r(ch) <= rcv_r(ch) + 1;
                    if rr_m(ch) = B-1 then rr_m(ch) <= 0; rr_d(ch) <= rr_d(ch) + 1;
                    else                   rr_m(ch) <= rr_m(ch) + 1; end if;
                  end if;
                else
                  rcv_c(ch) <= rcv_c(ch) + 2;
                  -- (rc_m + 2) mod B with carry into rc_d
                  if rc_m(ch) >= B-2 then rc_m(ch) <= rc_m(ch) + 2 - B; rc_d(ch) <= rc_d(ch) + 1;
                  else                    rc_m(ch) <= rc_m(ch) + 2; end if;
                end if;
              end if;
              -- ---- the last beat of this matrix is written at this edge
              if w_valid(ch) = '1' and w_last(ch) = '1' then ld_d(ch) := '1'; end if;
            end loop;
            ld_done <= ld_d;
            -- ---- both matrices are in: start computing
            if ld_d(0) = '1' and ld_d(1) = '1' then
              i_blk <= 0; j_blk <= 0; p_blk <= 0;
              iss_on <= '1'; v1 <= '0'; v2 <= '0'; n_out <= 0;
              state <= COMPUTE;
            end if;

          when COMPUTE =>
            if en = '1' then
              -- stage 2: output register (data read from the banks one edge ago)
              valid_reg <= v2;
              if v2 = '1' then
                outA_reg <= pack_block(rdA);
                outB_reg <= pack_block(rdB);
              end if;
              -- stage 1: the banks are read at this edge (rd_en = en)
              v2 <= v1;
              -- stage 0: next block pair address
              if iss_on = '1' then
                raddrA <= i_blk * NB + p_blk;
                raddrB <= p_blk * NB + j_blk;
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
            -- count handed-out pairs; after the last one the run is over
            if valid_reg = '1' and ready = '1' then
              if n_out = DEPTH * NB - 1 then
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
