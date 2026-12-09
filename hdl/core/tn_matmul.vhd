-- =============================================================================
-- hdl/core/tn_matmul.vhd  --  since board step 9 (fixed-point), branch teranova-steps
-- Pipelined fixed-point multiplier v3 (ladder rung 9, sim/steps/9_fixed_point/,
-- = hdl/rung9/tn_matmul_v3.vhd of branch teranova-final).
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- MatMul5x5_PAR_IF  --  fixed-point pipelined 5x5 block multiplier
-- (ladder step 9_fixed_point, 2 Dec 2026). TeraNova FPGA project, Kai Janssen.
--
-- Same pipeline, handshake and latency as v2 (rung 6): a new block pair every
-- cycle, 4 stages, all moving on en = not (C_valid and not C_ready).
-- What changes is the number format:
--   inputs   A, B : signed fixed point, DATA_W bits with FRAC fraction bits
--                   (default Q8.8: 16 bits, 8 fraction bits, -128 .. +127.996)
--   products     : exact, 2*DATA_W bits (32 bits, Q16.16) -- each one fits ONE
--                   DSP48E2 (27 x 18 multiplier), instead of many for 64 bits
--   C(i,j)       : exact sum of 5 products (2*DATA_W+3 bits), sign-extended
--                   to ACC_W bits (48) for the accumulator
-- Nothing is rounded here; rounding to DATA_W bits happens once, at the end of
-- the accumulator, so the result is the correctly rounded exact product.
-- (FRAC only matters in the accumulator; it is a generic here for clarity.)
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity tn_matmul is
  generic (
    DATA_W : integer := 16;   -- bits per input value
    FRAC   : integer := 8;    -- fraction bits (not used in this block)
    ACC_W  : integer := 48    -- bits of the partial sums handed to the accumulator
  );
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    A0  : in  std_logic_vector(DATA_W-1 downto 0);
    A1  : in  std_logic_vector(DATA_W-1 downto 0);
    A2  : in  std_logic_vector(DATA_W-1 downto 0);
    A3  : in  std_logic_vector(DATA_W-1 downto 0);
    A4  : in  std_logic_vector(DATA_W-1 downto 0);
    A5  : in  std_logic_vector(DATA_W-1 downto 0);
    A6  : in  std_logic_vector(DATA_W-1 downto 0);
    A7  : in  std_logic_vector(DATA_W-1 downto 0);
    A8  : in  std_logic_vector(DATA_W-1 downto 0);
    A9  : in  std_logic_vector(DATA_W-1 downto 0);
    A10 : in  std_logic_vector(DATA_W-1 downto 0);
    A11 : in  std_logic_vector(DATA_W-1 downto 0);
    A12 : in  std_logic_vector(DATA_W-1 downto 0);
    A13 : in  std_logic_vector(DATA_W-1 downto 0);
    A14 : in  std_logic_vector(DATA_W-1 downto 0);
    A15 : in  std_logic_vector(DATA_W-1 downto 0);
    A16 : in  std_logic_vector(DATA_W-1 downto 0);
    A17 : in  std_logic_vector(DATA_W-1 downto 0);
    A18 : in  std_logic_vector(DATA_W-1 downto 0);
    A19 : in  std_logic_vector(DATA_W-1 downto 0);
    A20 : in  std_logic_vector(DATA_W-1 downto 0);
    A21 : in  std_logic_vector(DATA_W-1 downto 0);
    A22 : in  std_logic_vector(DATA_W-1 downto 0);
    A23 : in  std_logic_vector(DATA_W-1 downto 0);
    A24 : in  std_logic_vector(DATA_W-1 downto 0);
    B0  : in  std_logic_vector(DATA_W-1 downto 0);
    B1  : in  std_logic_vector(DATA_W-1 downto 0);
    B2  : in  std_logic_vector(DATA_W-1 downto 0);
    B3  : in  std_logic_vector(DATA_W-1 downto 0);
    B4  : in  std_logic_vector(DATA_W-1 downto 0);
    B5  : in  std_logic_vector(DATA_W-1 downto 0);
    B6  : in  std_logic_vector(DATA_W-1 downto 0);
    B7  : in  std_logic_vector(DATA_W-1 downto 0);
    B8  : in  std_logic_vector(DATA_W-1 downto 0);
    B9  : in  std_logic_vector(DATA_W-1 downto 0);
    B10 : in  std_logic_vector(DATA_W-1 downto 0);
    B11 : in  std_logic_vector(DATA_W-1 downto 0);
    B12 : in  std_logic_vector(DATA_W-1 downto 0);
    B13 : in  std_logic_vector(DATA_W-1 downto 0);
    B14 : in  std_logic_vector(DATA_W-1 downto 0);
    B15 : in  std_logic_vector(DATA_W-1 downto 0);
    B16 : in  std_logic_vector(DATA_W-1 downto 0);
    B17 : in  std_logic_vector(DATA_W-1 downto 0);
    B18 : in  std_logic_vector(DATA_W-1 downto 0);
    B19 : in  std_logic_vector(DATA_W-1 downto 0);
    B20 : in  std_logic_vector(DATA_W-1 downto 0);
    B21 : in  std_logic_vector(DATA_W-1 downto 0);
    B22 : in  std_logic_vector(DATA_W-1 downto 0);
    B23 : in  std_logic_vector(DATA_W-1 downto 0);
    B24 : in  std_logic_vector(DATA_W-1 downto 0);
    valid : in  std_logic;
    ready : out std_logic;
    C0  : out std_logic_vector(ACC_W-1 downto 0);
    C1  : out std_logic_vector(ACC_W-1 downto 0);
    C2  : out std_logic_vector(ACC_W-1 downto 0);
    C3  : out std_logic_vector(ACC_W-1 downto 0);
    C4  : out std_logic_vector(ACC_W-1 downto 0);
    C5  : out std_logic_vector(ACC_W-1 downto 0);
    C6  : out std_logic_vector(ACC_W-1 downto 0);
    C7  : out std_logic_vector(ACC_W-1 downto 0);
    C8  : out std_logic_vector(ACC_W-1 downto 0);
    C9  : out std_logic_vector(ACC_W-1 downto 0);
    C10 : out std_logic_vector(ACC_W-1 downto 0);
    C11 : out std_logic_vector(ACC_W-1 downto 0);
    C12 : out std_logic_vector(ACC_W-1 downto 0);
    C13 : out std_logic_vector(ACC_W-1 downto 0);
    C14 : out std_logic_vector(ACC_W-1 downto 0);
    C15 : out std_logic_vector(ACC_W-1 downto 0);
    C16 : out std_logic_vector(ACC_W-1 downto 0);
    C17 : out std_logic_vector(ACC_W-1 downto 0);
    C18 : out std_logic_vector(ACC_W-1 downto 0);
    C19 : out std_logic_vector(ACC_W-1 downto 0);
    C20 : out std_logic_vector(ACC_W-1 downto 0);
    C21 : out std_logic_vector(ACC_W-1 downto 0);
    C22 : out std_logic_vector(ACC_W-1 downto 0);
    C23 : out std_logic_vector(ACC_W-1 downto 0);
    C24 : out std_logic_vector(ACC_W-1 downto 0);
    C_valid : out std_logic;
    C_ready : in  std_logic
  );
end entity;

architecture rtl of tn_matmul is
  constant PW : integer := 2 * DATA_W;       -- product width (32)
  constant SW : integer := 2 * DATA_W + 3;   -- width of a sum of 5 products (35)
  type in25_t  is array (0 to 24)  of signed(DATA_W-1 downto 0);
  type p125_t  is array (0 to 124) of signed(PW-1 downto 0);
  type s25_t   is array (0 to 24)  of signed(SW-1 downto 0);
  signal a_r, b_r : in25_t := (others => (others => '0'));
  signal ain, bin : in25_t;
  signal p_r, p2_r : p125_t := (others => (others => '0'));
  signal c_r : s25_t := (others => (others => '0'));
  signal v1, v2, v3, cv : std_logic := '0';
  signal en : std_logic;
begin
  assert ACC_W >= SW report "ACC_W too small for a sum of 5 products" severity failure;
  en      <= '1' when cv = '0' or C_ready = '1' else '0';
  ready   <= en;
  C_valid <= cv;

  ain(0) <= signed(A0); bin(0) <= signed(B0);
  ain(1) <= signed(A1); bin(1) <= signed(B1);
  ain(2) <= signed(A2); bin(2) <= signed(B2);
  ain(3) <= signed(A3); bin(3) <= signed(B3);
  ain(4) <= signed(A4); bin(4) <= signed(B4);
  ain(5) <= signed(A5); bin(5) <= signed(B5);
  ain(6) <= signed(A6); bin(6) <= signed(B6);
  ain(7) <= signed(A7); bin(7) <= signed(B7);
  ain(8) <= signed(A8); bin(8) <= signed(B8);
  ain(9) <= signed(A9); bin(9) <= signed(B9);
  ain(10) <= signed(A10); bin(10) <= signed(B10);
  ain(11) <= signed(A11); bin(11) <= signed(B11);
  ain(12) <= signed(A12); bin(12) <= signed(B12);
  ain(13) <= signed(A13); bin(13) <= signed(B13);
  ain(14) <= signed(A14); bin(14) <= signed(B14);
  ain(15) <= signed(A15); bin(15) <= signed(B15);
  ain(16) <= signed(A16); bin(16) <= signed(B16);
  ain(17) <= signed(A17); bin(17) <= signed(B17);
  ain(18) <= signed(A18); bin(18) <= signed(B18);
  ain(19) <= signed(A19); bin(19) <= signed(B19);
  ain(20) <= signed(A20); bin(20) <= signed(B20);
  ain(21) <= signed(A21); bin(21) <= signed(B21);
  ain(22) <= signed(A22); bin(22) <= signed(B22);
  ain(23) <= signed(A23); bin(23) <= signed(B23);
  ain(24) <= signed(A24); bin(24) <= signed(B24);

  C0 <= std_logic_vector(resize(c_r(0), ACC_W));
  C1 <= std_logic_vector(resize(c_r(1), ACC_W));
  C2 <= std_logic_vector(resize(c_r(2), ACC_W));
  C3 <= std_logic_vector(resize(c_r(3), ACC_W));
  C4 <= std_logic_vector(resize(c_r(4), ACC_W));
  C5 <= std_logic_vector(resize(c_r(5), ACC_W));
  C6 <= std_logic_vector(resize(c_r(6), ACC_W));
  C7 <= std_logic_vector(resize(c_r(7), ACC_W));
  C8 <= std_logic_vector(resize(c_r(8), ACC_W));
  C9 <= std_logic_vector(resize(c_r(9), ACC_W));
  C10 <= std_logic_vector(resize(c_r(10), ACC_W));
  C11 <= std_logic_vector(resize(c_r(11), ACC_W));
  C12 <= std_logic_vector(resize(c_r(12), ACC_W));
  C13 <= std_logic_vector(resize(c_r(13), ACC_W));
  C14 <= std_logic_vector(resize(c_r(14), ACC_W));
  C15 <= std_logic_vector(resize(c_r(15), ACC_W));
  C16 <= std_logic_vector(resize(c_r(16), ACC_W));
  C17 <= std_logic_vector(resize(c_r(17), ACC_W));
  C18 <= std_logic_vector(resize(c_r(18), ACC_W));
  C19 <= std_logic_vector(resize(c_r(19), ACC_W));
  C20 <= std_logic_vector(resize(c_r(20), ACC_W));
  C21 <= std_logic_vector(resize(c_r(21), ACC_W));
  C22 <= std_logic_vector(resize(c_r(22), ACC_W));
  C23 <= std_logic_vector(resize(c_r(23), ACC_W));
  C24 <= std_logic_vector(resize(c_r(24), ACC_W));

  process(clk)
    variable s : signed(SW-1 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        v1 <= '0'; v2 <= '0'; v3 <= '0'; cv <= '0';
      elsif en = '1' then
        -- stage 1: input registers
        v1 <= valid;
        if valid = '1' then a_r <= ain; b_r <= bin; end if;
        -- stage 2: 125 exact products
        v2 <= v1;
        if v1 = '1' then
          for i in 0 to 4 loop
            for j in 0 to 4 loop
              for k in 0 to 4 loop
                p_r((i*5+j)*5+k) <= a_r(i*5+k) * b_r(k*5+j);
              end loop;
            end loop;
          end loop;
        end if;
        -- stage 3: products registered again (DSP output register)
        v3 <= v2;
        if v2 = '1' then p2_r <= p_r; end if;
        -- stage 4: C(i,j) = sum of the 5 products, exact
        cv <= v3;
        if v3 = '1' then
          for e in 0 to 24 loop
            s := resize(p2_r(e*5), SW) + resize(p2_r(e*5+1), SW) + resize(p2_r(e*5+2), SW)
               + resize(p2_r(e*5+3), SW) + resize(p2_r(e*5+4), SW);
            c_r(e) <= s;
          end loop;
        end if;
      end if;
    end if;
  end process;
end architecture;
