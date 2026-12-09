-- =============================================================================
-- hdl/core/tn_acc.vhd  --  since board step 9 (fixed-point), branch teranova-steps
-- Fixed-point accumulator v3 (ladder rung 9, sim/steps/9_fixed_point/,
-- = hdl/rung9/tn_acc_v3.vhd of branch teranova-final): round + saturate to Q8.8.
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- MatMul5x5_Accumulator  --  fixed-point streaming accumulator
-- (ladder step 9_fixed_point, 2 Dec 2026). TeraNova FPGA project, Kai Janssen.
--
-- Same behaviour as v2 (rung 6): one 5x5 partial product per cycle, a hold
-- register for the finished block, 'ready' independent of C_ready.
-- Number format:
--   in   : exact partial sums, ACC_W bits (48), scale 2^(2*FRAC) (Q.16 for Q8.8)
--   acc  : ACC_W bits. 50 products of two 16-bit values need at most 38 bits,
--          so 48 bits never overflow (and 48 bits is the DSP48E2 accumulator)
--   out  : DATA_W bits with FRAC fraction bits again (Q8.8), ROUNDED TO
--          NEAREST (ties upwards) and SATURATED to the largest / smallest
--          value instead of wrapping around.
-- Rounding costs no extra adder: the first partial sum of every block starts
-- at 2^(FRAC-1) (one half of an output LSB) instead of 0, so at the end only
-- the low FRAC bits are dropped (arithmetic shift = floor). Saturation is a
-- check of the bits above the output range.
--   overflow : sticky flag, '1' once any output value has been saturated since
--              reset (so the software can tell that the scaling was too large)
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity tn_acc is
  generic (
    NUM_ACCUMULATIONS : positive := 10;
    DATA_W : integer := 16;
    FRAC   : integer := 8;
    ACC_W  : integer := 48
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    A0  : in  std_logic_vector(ACC_W-1 downto 0);
    A1  : in  std_logic_vector(ACC_W-1 downto 0);
    A2  : in  std_logic_vector(ACC_W-1 downto 0);
    A3  : in  std_logic_vector(ACC_W-1 downto 0);
    A4  : in  std_logic_vector(ACC_W-1 downto 0);
    A5  : in  std_logic_vector(ACC_W-1 downto 0);
    A6  : in  std_logic_vector(ACC_W-1 downto 0);
    A7  : in  std_logic_vector(ACC_W-1 downto 0);
    A8  : in  std_logic_vector(ACC_W-1 downto 0);
    A9  : in  std_logic_vector(ACC_W-1 downto 0);
    A10 : in  std_logic_vector(ACC_W-1 downto 0);
    A11 : in  std_logic_vector(ACC_W-1 downto 0);
    A12 : in  std_logic_vector(ACC_W-1 downto 0);
    A13 : in  std_logic_vector(ACC_W-1 downto 0);
    A14 : in  std_logic_vector(ACC_W-1 downto 0);
    A15 : in  std_logic_vector(ACC_W-1 downto 0);
    A16 : in  std_logic_vector(ACC_W-1 downto 0);
    A17 : in  std_logic_vector(ACC_W-1 downto 0);
    A18 : in  std_logic_vector(ACC_W-1 downto 0);
    A19 : in  std_logic_vector(ACC_W-1 downto 0);
    A20 : in  std_logic_vector(ACC_W-1 downto 0);
    A21 : in  std_logic_vector(ACC_W-1 downto 0);
    A22 : in  std_logic_vector(ACC_W-1 downto 0);
    A23 : in  std_logic_vector(ACC_W-1 downto 0);
    A24 : in  std_logic_vector(ACC_W-1 downto 0);
    valid : in  std_logic;
    ready : out std_logic;
    C0  : out std_logic_vector(DATA_W-1 downto 0);
    C1  : out std_logic_vector(DATA_W-1 downto 0);
    C2  : out std_logic_vector(DATA_W-1 downto 0);
    C3  : out std_logic_vector(DATA_W-1 downto 0);
    C4  : out std_logic_vector(DATA_W-1 downto 0);
    C5  : out std_logic_vector(DATA_W-1 downto 0);
    C6  : out std_logic_vector(DATA_W-1 downto 0);
    C7  : out std_logic_vector(DATA_W-1 downto 0);
    C8  : out std_logic_vector(DATA_W-1 downto 0);
    C9  : out std_logic_vector(DATA_W-1 downto 0);
    C10 : out std_logic_vector(DATA_W-1 downto 0);
    C11 : out std_logic_vector(DATA_W-1 downto 0);
    C12 : out std_logic_vector(DATA_W-1 downto 0);
    C13 : out std_logic_vector(DATA_W-1 downto 0);
    C14 : out std_logic_vector(DATA_W-1 downto 0);
    C15 : out std_logic_vector(DATA_W-1 downto 0);
    C16 : out std_logic_vector(DATA_W-1 downto 0);
    C17 : out std_logic_vector(DATA_W-1 downto 0);
    C18 : out std_logic_vector(DATA_W-1 downto 0);
    C19 : out std_logic_vector(DATA_W-1 downto 0);
    C20 : out std_logic_vector(DATA_W-1 downto 0);
    C21 : out std_logic_vector(DATA_W-1 downto 0);
    C22 : out std_logic_vector(DATA_W-1 downto 0);
    C23 : out std_logic_vector(DATA_W-1 downto 0);
    C24 : out std_logic_vector(DATA_W-1 downto 0);
    C_valid  : out std_logic;
    C_ready  : in  std_logic;
    overflow : out std_logic
  );
end entity;

architecture rtl of tn_acc is
  type a25_t is array (0 to 24) of signed(ACC_W-1 downto 0);
  type o25_t is array (0 to 24) of signed(DATA_W-1 downto 0);
  constant HALF : signed(ACC_W-1 downto 0) := shift_left(to_signed(1, ACC_W), FRAC-1);
  constant OMAX : signed(ACC_W-1 downto 0) := resize(to_signed(2**(DATA_W-1)-1, DATA_W+1), ACC_W);
  constant OMIN : signed(ACC_W-1 downto 0) := resize(-to_signed(2**(DATA_W-1), DATA_W+1), ACC_W);
  signal acc  : a25_t := (others => (others => '0'));
  signal ain  : a25_t;
  signal hold : o25_t := (others => (others => '0'));
  signal cnt  : integer range 0 to NUM_ACCUMULATIONS-1 := 0;
  signal hold_v, ovf : std_logic := '0';
  signal rdy : std_logic;
begin
  rdy      <= '1' when cnt /= NUM_ACCUMULATIONS-1 or hold_v = '0' else '0';
  ready    <= rdy;
  C_valid  <= hold_v;
  overflow <= ovf;

  ain(0) <= signed(A0);
  ain(1) <= signed(A1);
  ain(2) <= signed(A2);
  ain(3) <= signed(A3);
  ain(4) <= signed(A4);
  ain(5) <= signed(A5);
  ain(6) <= signed(A6);
  ain(7) <= signed(A7);
  ain(8) <= signed(A8);
  ain(9) <= signed(A9);
  ain(10) <= signed(A10);
  ain(11) <= signed(A11);
  ain(12) <= signed(A12);
  ain(13) <= signed(A13);
  ain(14) <= signed(A14);
  ain(15) <= signed(A15);
  ain(16) <= signed(A16);
  ain(17) <= signed(A17);
  ain(18) <= signed(A18);
  ain(19) <= signed(A19);
  ain(20) <= signed(A20);
  ain(21) <= signed(A21);
  ain(22) <= signed(A22);
  ain(23) <= signed(A23);
  ain(24) <= signed(A24);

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
    variable take, fin, sat : boolean;
    variable sum : a25_t;
    variable q   : signed(ACC_W-1 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        cnt <= 0; hold_v <= '0'; ovf <= '0';
      else
        take := valid = '1' and rdy = '1';
        fin  := take and cnt = NUM_ACCUMULATIONS-1;
        if hold_v = '1' and C_ready = '1' then hold_v <= '0'; end if;
        if take then
          for e in 0 to 24 loop
            if cnt = 0 then sum(e) := ain(e) + HALF;      -- + 1/2 LSB: rounding
            else            sum(e) := acc(e) + ain(e); end if;
          end loop;
          acc <= sum;
          if fin then
            sat := false;
            for e in 0 to 24 loop
              q := shift_right(sum(e), FRAC);              -- floor(x + 1/2)
              if q > OMAX then    hold(e) <= OMAX(DATA_W-1 downto 0); sat := true;
              elsif q < OMIN then hold(e) <= OMIN(DATA_W-1 downto 0); sat := true;
              else                hold(e) <= q(DATA_W-1 downto 0);
              end if;
            end loop;
            if sat then ovf <= '1'; end if;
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
