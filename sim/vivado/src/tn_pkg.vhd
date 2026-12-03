-- =============================================================================
-- tn_pkg  --  shared test data for the Vivado (XSim) ladder simulation
-- Library: tn_common.  TeraNova FPGA project, Kai Janssen, Nov 2026.
--
-- Same "hello" data set as helloworld.c and sim/run_perf.py:
--   A(i,j) = i*50 + j + 1     B(i,j) = i*50 + j + 2     (row major, k = i*50 + j)
-- The data are generated here instead of being read from a_b.hex, so the
-- simulation needs no data files (no path problems in the XSim run folder).
-- c_expected(i,j) is the exact result of C = A x B for this data set.
-- (Largest value 158 393 725, fits in a VHDL integer.)
--
-- Added 2 Dec 2026 for rung 9 (fixed point, Q8.8): the same 'hello' set as
-- sim/run_rtl_fx.py, as 16-bit raw values (value / 256 = real number):
--   A(k) = ((k mod 23) - 11) * 8      B(k) = ((k mod 19) - 9) * 12
-- fx_word_a/b(w) are the 64-bit words of the DDR image (four 16-bit values,
-- value 4w in bits 15..0), fx_c_expected(k) the raw Q8.8 result: exact sum,
-- + 1/2 LSB, floor(/256), saturated to 16 bits -- exactly what the PL computes.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package tn_pkg is
  constant N : integer := 50;
  function a_val(k : integer) return std_logic_vector;   -- 64-bit element k of A
  function b_val(k : integer) return std_logic_vector;   -- 64-bit element k of B
  function c_expected(k : integer) return std_logic_vector; -- 64-bit element k of C
  -- fixed-point (Q8.8) hello data for rung 9
  function fx_a(k : integer) return integer;
  function fx_b(k : integer) return integer;
  function fx_word_a(w : integer) return std_logic_vector;   -- 64-bit word w of A (4 values)
  function fx_word_b(w : integer) return std_logic_vector;
  function fx_c_expected(k : integer) return integer;         -- raw Q8.8 value k of C
  -- integer -> "x.yy" for a value given in hundredths (for the summary table)
  function fmt_x100(v : integer) return string;
end package;

package body tn_pkg is
  function a_val(k : integer) return std_logic_vector is
  begin
    return std_logic_vector(to_unsigned(k + 1, 64));
  end function;

  function b_val(k : integer) return std_logic_vector is
  begin
    return std_logic_vector(to_unsigned(k + 2, 64));
  end function;

  function c_expected(k : integer) return std_logic_vector is
    variable i, j, s : integer;
  begin
    i := k / N; j := k mod N; s := 0;
    for p in 0 to N-1 loop
      s := s + (i*N + p + 1) * (p*N + j + 2);
    end loop;
    return std_logic_vector(to_unsigned(s, 64));
  end function;

  function fmt_x100(v : integer) return string is
    variable f : integer := v mod 100;
  begin
    if f < 10 then
      return integer'image(v / 100) & ".0" & integer'image(f);
    else
      return integer'image(v / 100) & "." & integer'image(f);
    end if;
  end function;
  function fx_a(k : integer) return integer is
  begin
    return ((k mod 23) - 11) * 8;
  end function;

  function fx_b(k : integer) return integer is
  begin
    return ((k mod 19) - 9) * 12;
  end function;

  function fx_word_a(w : integer) return std_logic_vector is
    variable v : std_logic_vector(63 downto 0) := (others => '0');
  begin
    for l in 0 to 3 loop
      if 4*w + l < N*N then
        v(16*l+15 downto 16*l) := std_logic_vector(to_signed(fx_a(4*w + l), 16));
      end if;
    end loop;
    return v;
  end function;

  function fx_word_b(w : integer) return std_logic_vector is
    variable v : std_logic_vector(63 downto 0) := (others => '0');
  begin
    for l in 0 to 3 loop
      if 4*w + l < N*N then
        v(16*l+15 downto 16*l) := std_logic_vector(to_signed(fx_b(4*w + l), 16));
      end if;
    end loop;
    return v;
  end function;

  function fx_c_expected(k : integer) return integer is
    variable i, j, s, t, v : integer;
  begin
    i := k / N; j := k mod N; s := 0;
    for p in 0 to N-1 loop
      s := s + fx_a(i*N + p) * fx_b(p*N + j);
    end loop;
    t := s + 128;                                   -- + 1/2 LSB
    if t >= 0 then v := t / 256;                    -- floor (VHDL '/' rounds towards zero)
    else v := -((-t + 255) / 256); end if;
    if v > 32767 then v := 32767; elsif v < -32768 then v := -32768; end if;
    return v;
  end function;
end package body;
