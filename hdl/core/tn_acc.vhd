-- =============================================================================
-- hdl/core/tn_acc.vhd  --  since board step 6 (pipelined-compute), branch teranova-steps
-- Accumulator v2 (ladder rung 6, sim/steps/6_pipelined_compute/
-- MatMul5x5_Accumulator_v2.vhd): takes a product every cycle.
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- MatMul5x5_Accumulator  --  streaming accumulator (ladder step 6, 2 Dec 2026)
-- TeraNova FPGA project, Kai Janssen.
--
-- Same entity, generic and ports as the original. Adds up NUM_ACCUMULATIONS
-- consecutive 5x5 products into one output block, now at ONE product per
-- cycle without gaps:
--   * the original went IDLE -> ACCUMULATING -> OUTPUT_VALID and was not ready
--     in the first cycle of a block and while its result waited for the writer
--   * here a finished block is copied into an OUTPUT (hold) register and the
--     accumulators start on the next block in the very next cycle
--   * C0..C24 come from the hold register, so they stay stable until the writer
--     has taken them, independent of the accumulators (the same idea as the
--     hardware fix in Badr's branch badr/interrupt-Version2, commit 186ee15)
--   * 'ready' depends only on internal registers (not on C_ready), so the
--     ready path is cut here and stays short for timing; the only case where it
--     is low is "the block would complete but the hold register is still full"
--
-- Arithmetic: the accumulators are 64 bits (sums modulo 2^64); the original
-- had 128-bit accumulators but only ever output bits 63..0, which are identical.
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity tn_acc is
  generic (
    NUM_ACCUMULATIONS : positive := 5
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    A0   : in  std_logic_vector(63 downto 0);
    A1   : in  std_logic_vector(63 downto 0);
    A2   : in  std_logic_vector(63 downto 0);
    A3   : in  std_logic_vector(63 downto 0);
    A4   : in  std_logic_vector(63 downto 0);
    A5   : in  std_logic_vector(63 downto 0);
    A6   : in  std_logic_vector(63 downto 0);
    A7   : in  std_logic_vector(63 downto 0);
    A8   : in  std_logic_vector(63 downto 0);
    A9   : in  std_logic_vector(63 downto 0);
    A10  : in  std_logic_vector(63 downto 0);
    A11  : in  std_logic_vector(63 downto 0);
    A12  : in  std_logic_vector(63 downto 0);
    A13  : in  std_logic_vector(63 downto 0);
    A14  : in  std_logic_vector(63 downto 0);
    A15  : in  std_logic_vector(63 downto 0);
    A16  : in  std_logic_vector(63 downto 0);
    A17  : in  std_logic_vector(63 downto 0);
    A18  : in  std_logic_vector(63 downto 0);
    A19  : in  std_logic_vector(63 downto 0);
    A20  : in  std_logic_vector(63 downto 0);
    A21  : in  std_logic_vector(63 downto 0);
    A22  : in  std_logic_vector(63 downto 0);
    A23  : in  std_logic_vector(63 downto 0);
    A24  : in  std_logic_vector(63 downto 0);
    valid : in  std_logic;
    ready : out std_logic;
    C0   : out std_logic_vector(63 downto 0);
    C1   : out std_logic_vector(63 downto 0);
    C2   : out std_logic_vector(63 downto 0);
    C3   : out std_logic_vector(63 downto 0);
    C4   : out std_logic_vector(63 downto 0);
    C5   : out std_logic_vector(63 downto 0);
    C6   : out std_logic_vector(63 downto 0);
    C7   : out std_logic_vector(63 downto 0);
    C8   : out std_logic_vector(63 downto 0);
    C9   : out std_logic_vector(63 downto 0);
    C10  : out std_logic_vector(63 downto 0);
    C11  : out std_logic_vector(63 downto 0);
    C12  : out std_logic_vector(63 downto 0);
    C13  : out std_logic_vector(63 downto 0);
    C14  : out std_logic_vector(63 downto 0);
    C15  : out std_logic_vector(63 downto 0);
    C16  : out std_logic_vector(63 downto 0);
    C17  : out std_logic_vector(63 downto 0);
    C18  : out std_logic_vector(63 downto 0);
    C19  : out std_logic_vector(63 downto 0);
    C20  : out std_logic_vector(63 downto 0);
    C21  : out std_logic_vector(63 downto 0);
    C22  : out std_logic_vector(63 downto 0);
    C23  : out std_logic_vector(63 downto 0);
    C24  : out std_logic_vector(63 downto 0);
    C_valid : out std_logic;
    C_ready : in  std_logic
  );
end entity;

architecture rtl of tn_acc is
  type w25_t is array (0 to 24) of unsigned(63 downto 0);
  signal acc, hold : w25_t := (others => (others => '0'));
  signal ain : w25_t;
  signal cnt : integer range 0 to NUM_ACCUMULATIONS-1 := 0;
  signal hold_v : std_logic := '0';
  signal rdy : std_logic;
begin
  rdy     <= '1' when cnt /= NUM_ACCUMULATIONS-1 or hold_v = '0' else '0';
  ready   <= rdy;
  C_valid <= hold_v;
  ain(0) <= unsigned(A0);
  ain(1) <= unsigned(A1);
  ain(2) <= unsigned(A2);
  ain(3) <= unsigned(A3);
  ain(4) <= unsigned(A4);
  ain(5) <= unsigned(A5);
  ain(6) <= unsigned(A6);
  ain(7) <= unsigned(A7);
  ain(8) <= unsigned(A8);
  ain(9) <= unsigned(A9);
  ain(10) <= unsigned(A10);
  ain(11) <= unsigned(A11);
  ain(12) <= unsigned(A12);
  ain(13) <= unsigned(A13);
  ain(14) <= unsigned(A14);
  ain(15) <= unsigned(A15);
  ain(16) <= unsigned(A16);
  ain(17) <= unsigned(A17);
  ain(18) <= unsigned(A18);
  ain(19) <= unsigned(A19);
  ain(20) <= unsigned(A20);
  ain(21) <= unsigned(A21);
  ain(22) <= unsigned(A22);
  ain(23) <= unsigned(A23);
  ain(24) <= unsigned(A24);

  C0 <= std_logic_vector(hold(0));
  C1 <= std_logic_vector(hold(1));
  C2 <= std_logic_vector(hold(2));
  C3 <= std_logic_vector(hold(3));
  C4 <= std_logic_vector(hold(4));
  C5 <= std_logic_vector(hold(5));
  C6 <= std_logic_vector(hold(6));
  C7 <= std_logic_vector(hold(7));
  C8 <= std_logic_vector(hold(8));
  C9 <= std_logic_vector(hold(9));
  C10 <= std_logic_vector(hold(10));
  C11 <= std_logic_vector(hold(11));
  C12 <= std_logic_vector(hold(12));
  C13 <= std_logic_vector(hold(13));
  C14 <= std_logic_vector(hold(14));
  C15 <= std_logic_vector(hold(15));
  C16 <= std_logic_vector(hold(16));
  C17 <= std_logic_vector(hold(17));
  C18 <= std_logic_vector(hold(18));
  C19 <= std_logic_vector(hold(19));
  C20 <= std_logic_vector(hold(20));
  C21 <= std_logic_vector(hold(21));
  C22 <= std_logic_vector(hold(22));
  C23 <= std_logic_vector(hold(23));
  C24 <= std_logic_vector(hold(24));

  process(clk)
    variable take, fin : boolean;
    variable sum : w25_t;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        cnt <= 0; hold_v <= '0';
      else
        take := valid = '1' and rdy = '1';
        fin  := take and cnt = NUM_ACCUMULATIONS-1;
        -- the writer takes the finished block
        if hold_v = '1' and C_ready = '1' then hold_v <= '0'; end if;
        if take then
          for e in 0 to 24 loop
            if cnt = 0 then sum(e) := ain(e); else sum(e) := acc(e) + ain(e); end if;
          end loop;
          acc <= sum;
          if fin then
            hold   <= sum;          -- hold_v was '0' (rdy), so nothing is overwritten
            hold_v <= '1';
            cnt    <= 0;
          else
            cnt <= cnt + 1;
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
