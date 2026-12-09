-- =============================================================================
-- hdl/core/tn_matmul.vhd  --  since board step 6 (pipelined-compute), branch teranova-steps
-- Pipelined 5x5 block multiplier v2 (ladder rung 6,
-- sim/steps/6_pipelined_compute/MatMul5x5_PAR_IF_v2.vhd): a block pair every cycle.
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- MatMul5x5_PAR_IF  --  pipelined 5x5 block multiplier (ladder step 6, 2 Dec 2026)
-- TeraNova FPGA project, Kai Janssen.
--
-- Same entity, ports and handshake as the original MatMul5x5_PAR_IF (+ MatMul5x5),
-- so it drops into the chain unchanged. The original accepted a new block pair
-- only after a whole IDLE -> LOAD -> COMPUTE -> DONE -> OUTPUT round (6 cycles
-- per pair at best). This version accepts a new block pair EVERY cycle:
--
--   stage 1  input registers A, B                       (valid -> v1)
--   stage 2  125 products A(i,k) * B(k,j)               (v1 -> v2)
--   stage 3  products registered again                  (v2 -> v3)
--            (an extra register so that Vivado can move it into the DSP
--             pipeline of the wide multipliers; it costs one cycle of latency,
--             not throughput)
--   stage 4  C(i,j) = sum over k of the 5 products      (v3 -> C_valid)
--
-- All stages move together on one enable, en = not (C_valid and not C_ready),
-- and 'ready' = en: while the accumulator does not take the result, the whole
-- multiplier freezes and nothing is lost. Latency 4 cycles, throughput 1/cycle.
--
-- Arithmetic: the chain only ever passes on the LOW 64 bits of C (the
-- accumulator outputs acc(63 downto 0)), and the low 64 bits of a sum of
-- products depend only on the low 64 bits of each product. So each product
-- is computed modulo 2^64 (64 x 64 -> low 64 bits; identical for signed and
-- unsigned operands). The results are bit-identical to the original 128-bit
-- multiplier; the testbenches check this for all 2500 values.
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity tn_matmul is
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
    B0   : in  std_logic_vector(63 downto 0);
    B1   : in  std_logic_vector(63 downto 0);
    B2   : in  std_logic_vector(63 downto 0);
    B3   : in  std_logic_vector(63 downto 0);
    B4   : in  std_logic_vector(63 downto 0);
    B5   : in  std_logic_vector(63 downto 0);
    B6   : in  std_logic_vector(63 downto 0);
    B7   : in  std_logic_vector(63 downto 0);
    B8   : in  std_logic_vector(63 downto 0);
    B9   : in  std_logic_vector(63 downto 0);
    B10  : in  std_logic_vector(63 downto 0);
    B11  : in  std_logic_vector(63 downto 0);
    B12  : in  std_logic_vector(63 downto 0);
    B13  : in  std_logic_vector(63 downto 0);
    B14  : in  std_logic_vector(63 downto 0);
    B15  : in  std_logic_vector(63 downto 0);
    B16  : in  std_logic_vector(63 downto 0);
    B17  : in  std_logic_vector(63 downto 0);
    B18  : in  std_logic_vector(63 downto 0);
    B19  : in  std_logic_vector(63 downto 0);
    B20  : in  std_logic_vector(63 downto 0);
    B21  : in  std_logic_vector(63 downto 0);
    B22  : in  std_logic_vector(63 downto 0);
    B23  : in  std_logic_vector(63 downto 0);
    B24  : in  std_logic_vector(63 downto 0);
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

architecture rtl of tn_matmul is
  type w25_t  is array (0 to 24)  of unsigned(63 downto 0);
  type w125_t is array (0 to 124) of unsigned(63 downto 0);
  signal a_r, b_r, c_r : w25_t := (others => (others => '0'));
  signal p_r, p2_r     : w125_t := (others => (others => '0'));
  signal v1, v2, v3, cv : std_logic := '0';
  signal en : std_logic;
  signal ain, bin : w25_t;
  signal cout : w25_t;
begin
  en      <= '1' when cv = '0' or C_ready = '1' else '0';
  ready   <= en;
  C_valid <= cv;

  ain(0) <= unsigned(A0); bin(0) <= unsigned(B0);
  ain(1) <= unsigned(A1); bin(1) <= unsigned(B1);
  ain(2) <= unsigned(A2); bin(2) <= unsigned(B2);
  ain(3) <= unsigned(A3); bin(3) <= unsigned(B3);
  ain(4) <= unsigned(A4); bin(4) <= unsigned(B4);
  ain(5) <= unsigned(A5); bin(5) <= unsigned(B5);
  ain(6) <= unsigned(A6); bin(6) <= unsigned(B6);
  ain(7) <= unsigned(A7); bin(7) <= unsigned(B7);
  ain(8) <= unsigned(A8); bin(8) <= unsigned(B8);
  ain(9) <= unsigned(A9); bin(9) <= unsigned(B9);
  ain(10) <= unsigned(A10); bin(10) <= unsigned(B10);
  ain(11) <= unsigned(A11); bin(11) <= unsigned(B11);
  ain(12) <= unsigned(A12); bin(12) <= unsigned(B12);
  ain(13) <= unsigned(A13); bin(13) <= unsigned(B13);
  ain(14) <= unsigned(A14); bin(14) <= unsigned(B14);
  ain(15) <= unsigned(A15); bin(15) <= unsigned(B15);
  ain(16) <= unsigned(A16); bin(16) <= unsigned(B16);
  ain(17) <= unsigned(A17); bin(17) <= unsigned(B17);
  ain(18) <= unsigned(A18); bin(18) <= unsigned(B18);
  ain(19) <= unsigned(A19); bin(19) <= unsigned(B19);
  ain(20) <= unsigned(A20); bin(20) <= unsigned(B20);
  ain(21) <= unsigned(A21); bin(21) <= unsigned(B21);
  ain(22) <= unsigned(A22); bin(22) <= unsigned(B22);
  ain(23) <= unsigned(A23); bin(23) <= unsigned(B23);
  ain(24) <= unsigned(A24); bin(24) <= unsigned(B24);

  C0 <= std_logic_vector(c_r(0));
  C1 <= std_logic_vector(c_r(1));
  C2 <= std_logic_vector(c_r(2));
  C3 <= std_logic_vector(c_r(3));
  C4 <= std_logic_vector(c_r(4));
  C5 <= std_logic_vector(c_r(5));
  C6 <= std_logic_vector(c_r(6));
  C7 <= std_logic_vector(c_r(7));
  C8 <= std_logic_vector(c_r(8));
  C9 <= std_logic_vector(c_r(9));
  C10 <= std_logic_vector(c_r(10));
  C11 <= std_logic_vector(c_r(11));
  C12 <= std_logic_vector(c_r(12));
  C13 <= std_logic_vector(c_r(13));
  C14 <= std_logic_vector(c_r(14));
  C15 <= std_logic_vector(c_r(15));
  C16 <= std_logic_vector(c_r(16));
  C17 <= std_logic_vector(c_r(17));
  C18 <= std_logic_vector(c_r(18));
  C19 <= std_logic_vector(c_r(19));
  C20 <= std_logic_vector(c_r(20));
  C21 <= std_logic_vector(c_r(21));
  C22 <= std_logic_vector(c_r(22));
  C23 <= std_logic_vector(c_r(23));
  C24 <= std_logic_vector(c_r(24));

  process(clk)
    variable prod : unsigned(127 downto 0);
    variable s    : unsigned(63 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        v1 <= '0'; v2 <= '0'; v3 <= '0'; cv <= '0';
      elsif en = '1' then
        -- stage 1
        v1 <= valid;
        if valid = '1' then
          a_r <= ain;
          b_r <= bin;
        end if;
        -- stage 2: 125 products, low 64 bits (registers only load valid data:
        -- a clock enable, which also saves power when the pipeline is empty)
        v2 <= v1;
        if v1 = '1' then
          for i in 0 to 4 loop
            for j in 0 to 4 loop
              for k in 0 to 4 loop
                prod := a_r(i*5+k) * b_r(k*5+j);
                p_r((i*5+j)*5+k) <= prod(63 downto 0);
              end loop;
            end loop;
          end loop;
        end if;
        -- stage 3
        v3 <= v2;
        if v2 = '1' then p2_r <= p_r; end if;
        -- stage 4: sums
        cv <= v3;
        if v3 = '1' then
          for e in 0 to 24 loop
            s := p2_r(e*5) + p2_r(e*5+1) + p2_r(e*5+2) + p2_r(e*5+3) + p2_r(e*5+4);
            c_r(e) <= s;
          end loop;
        end if;
      end if;
    end if;
  end process;
end architecture;
