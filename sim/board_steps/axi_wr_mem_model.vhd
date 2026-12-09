-- =============================================================================
-- axi_wr_mem_model  --  AXI4 write-only slave memory model, 128-bit data bus
-- TeraNova FPGA project, board steps (branch teranova-steps, 9 Dec 2026).
--
-- Like sim/axi_mem_model128.vhd, but it also accepts NARROW bursts, as the PS
-- (through SmartConnect) does:
--   AWSIZE = 4 (16 bytes per beat, address 16-byte aligned)  writers v4, v5, HLS
--   AWSIZE = 3 ( 8 bytes per beat, address  8-byte aligned)  writer v3
-- Beat k of a burst is at byte address start + k * 2^AWSIZE. Only the byte lanes
-- of that address may have their strobe on (for an 8-byte beat: the low half of
-- WDATA when address bit 3 = 0, the high half when it is 1); a strobe on another
-- lane is reported as an error. Only strobed bytes are written.
-- Checks (reported as errors): AWSIZE 3 or 4, INCR, aligned start, no burst
-- across a 4 KB boundary, WLAST on the last beat only.
--  * up to MAX_AW write addresses queued (AWREADY low when full), and, if
--    MAX_OUT > 0, at most MAX_OUT write transactions between AW and B (as
--    SmartConnect on the board, which takes 2 from the core's ports)
--  * WREADY high once a burst address is queued; low every W_STALL_N-th cycle
--  * each write response B_LATENCY cycles after the burst's WLAST
--  * 'dump' writes the memory (64-bit words) to c_out.hex, 'clear' zeroes it
--  * counts bursts, narrow bursts, beats, burst lengths, responses in flight
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use ieee.std_logic_textio.all;

entity axi_wr_mem_model is
  generic (WORDS : integer := 3072; B_LATENCY : integer := 20; W_STALL_N : integer := 0;
           MAX_AW : integer := 4; MAX_OUT : integer := 0);
  port (
    clk, rst : in std_logic;
    awvalid : in std_logic; awready : out std_logic;
    awaddr : in std_logic_vector(63 downto 0); awlen : in std_logic_vector(7 downto 0);
    awsize : in std_logic_vector(2 downto 0); awburst : in std_logic_vector(1 downto 0);
    wvalid : in std_logic; wready : out std_logic;
    wdata : in std_logic_vector(127 downto 0); wstrb : in std_logic_vector(15 downto 0); wlast : in std_logic;
    bvalid : out std_logic; bready : in std_logic;
    dump  : in std_logic;
    clear : in std_logic := '0';
    n_bursts, n_narrow, n_beats, len_min, len_max, max_outstanding, errors : out integer);
end entity;

architecture sim of axi_wr_mem_model is
  type mem_t is array (0 to WORDS-1) of std_logic_vector(63 downto 0);
  type int_arr is array (0 to 63) of integer;
  signal wready_i  : std_logic := '0';
  signal awready_i : std_logic := '0';
begin
  wready  <= wready_i;
  awready <= awready_i;

  process(clk)
    variable mem : mem_t := (others => (others => '0'));
    variable aq_addr, aq_len, aq_size : int_arr;   -- queued bursts: byte address, beats, log2 bytes
    variable aq_n : integer := 0;
    variable bq_due : int_arr;                     -- responses: due cycle
    variable bq_n : integer := 0;
    variable cur_beat : integer := 0;
    variable cyc : integer := 0;
    variable bursts, narrow, beats, lmin, lmax, errs : integer := 0;
    variable bv : std_logic := '0';
    variable resp_done, maxo : integer := 0;
    variable a, sz, ln, base16, lo_lane, hi_lane, byte_a, wi, bi : integer;
    variable w : std_logic_vector(63 downto 0);
    variable l : line;
    file fo : text;
    procedure err(msg : string) is
    begin
      report "AXI WRITE ERROR: " & msg severity error; errs := errs + 1;
    end procedure;
  begin
    if rising_edge(clk) then
      cyc := cyc + 1;
      if rst = '1' then
        aq_n := 0; bq_n := 0; cur_beat := 0; bv := '0';
      else
        -- write response handshake (BVALID of the previous cycle)
        if bv = '1' and bready = '1' then
          for q in 0 to 62 loop bq_due(q) := bq_due(q+1); end loop;
          bq_n := bq_n - 1; resp_done := resp_done + 1;
        end if;
        -- write address
        if awvalid = '1' and awready_i = '1' then
          a  := to_integer(unsigned(awaddr(30 downto 0)));
          ln := to_integer(unsigned(awlen)) + 1;
          sz := to_integer(unsigned(awsize));
          if sz /= 3 and sz /= 4 then err("AWSIZE is not 8 or 16 bytes"); sz := 4; end if;
          if awburst /= "01" then err("AWBURST is not INCR"); end if;
          if a mod (2**sz) /= 0 then err("write address not aligned to AWSIZE"); end if;
          if (a mod 4096) + ln * (2**sz) > 4096 then err("write burst crosses a 4 KB boundary"); end if;
          if sz = 3 then narrow := narrow + 1; end if;
          aq_addr(aq_n) := a; aq_len(aq_n) := ln; aq_size(aq_n) := sz;
          if bursts = 0 or ln < lmin then lmin := ln; end if;
          if ln > lmax then lmax := ln; end if;
          aq_n := aq_n + 1; bursts := bursts + 1;
          if bursts - resp_done > maxo then maxo := bursts - resp_done; end if;
        end if;
        -- write data
        if wvalid = '1' and wready_i = '1' and aq_n > 0 then
          a := aq_addr(0) + cur_beat * (2**aq_size(0));      -- byte address of this beat
          base16 := a - (a mod 16);
          if aq_size(0) = 4 then lo_lane := 0; hi_lane := 15;
          else lo_lane := a mod 16; hi_lane := lo_lane + 7; end if;
          for b in 0 to 15 loop
            if wstrb(b) = '1' then
              if b < lo_lane or b > hi_lane then
                err("strobe on a byte lane outside the beat's address");
              else
                byte_a := base16 + b;
                wi := (byte_a / 8) mod WORDS; bi := byte_a mod 8;
                w := mem(wi);
                w(8*bi+7 downto 8*bi) := wdata(8*b+7 downto 8*b);
                mem(wi) := w;
              end if;
            end if;
          end loop;
          beats := beats + 1;
          cur_beat := cur_beat + 1;
          if (wlast = '1') /= (cur_beat = aq_len(0)) then err("WLAST does not match AWLEN"); end if;
          if cur_beat = aq_len(0) then
            bq_due(bq_n) := cyc + B_LATENCY; bq_n := bq_n + 1;
            for q in 0 to 62 loop
              aq_addr(q) := aq_addr(q+1); aq_len(q) := aq_len(q+1); aq_size(q) := aq_size(q+1);
            end loop;
            aq_n := aq_n - 1; cur_beat := 0;
          end if;
        end if;
        if bq_n > 0 and cyc >= bq_due(0) then bv := '1'; else bv := '0'; end if;
      end if;
      bvalid <= bv;
      if rst = '0' and aq_n < MAX_AW and (MAX_OUT = 0 or bursts - resp_done < MAX_OUT) then
        awready_i <= '1';
      else
        awready_i <= '0';
      end if;
      if rst = '1' or aq_n = 0 or (W_STALL_N > 0 and (cyc mod W_STALL_N) = 0) then wready_i <= '0';
      else wready_i <= '1'; end if;
      max_outstanding <= maxo; n_bursts <= bursts; n_narrow <= narrow; n_beats <= beats;
      len_min <= lmin; len_max <= lmax; errors <= errs;
      if clear = '1' then mem := (others => (others => '0')); end if;
      if dump = '1' then
        file_open(fo, "c_out.hex", write_mode);
        for k in 0 to WORDS-1 loop hwrite(l, mem(k)); writeline(fo, l); end loop;
        file_close(fo);
      end if;
    end if;
  end process;
end architecture;
