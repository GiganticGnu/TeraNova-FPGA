--------------------------------------------------------------------------------
-- Protocol-correct AXI4 write-only slave memory model for accelerator integration
-- regression testing.
--
-- Features:
--   * 64-bit data width, configurable 64-bit base address (BASE_ADDR_HI/LO)
--   * Poisoned memory initialization (0xDEADBEEFDEADBEEF) on reset & clear
--   * Multiple outstanding write transactions (depth 32 AW + B queues)
--   * Configurable AWREADY and WREADY backpressure (none / periodic / LFSR)
--   * Variable & delayed B responses (B_LATENCY_MIN..B_LATENCY_MAX, seeded)
--   * Configurable AXI BRESP error injection (OKAY / SLVERR / DECERR) on any
--     selected external burst index and run number
--   * Built-in AXI4 protocol assertions (4KB boundary check, AW/W channel
--     stability under backpressure, WLAST beat count, AWSIZE/AWBURST, bounds)
--   * Hex file output dump (c_out_run1.hex / c_out_run2.hex) on dump pulse
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use ieee.std_logic_textio.all;

entity axi4_slave_mem_model is
  generic (
    WORDS            : integer := 2500;
    BASE_ADDR_HI     : integer := 4;       -- upper 32 bits of base address (default 0x00000004_00000000)
    BASE_ADDR_LO     : integer := 0;       -- lower 32 bits of base address
    B_LATENCY_MIN    : integer := 20;      -- minimum cycles from WLAST to BVALID
    B_LATENCY_MAX    : integer := 40;      -- maximum cycles from WLAST to BVALID
    AW_STALL_MODE    : integer := 0;       -- 0=always ready, 1=periodic, 2=LFSR random
    AW_STALL_PERIOD  : integer := 5;       -- stall every N cycles when mode=1
    W_STALL_MODE     : integer := 0;       -- 0=always ready, 1=periodic, 2=LFSR random
    W_STALL_PERIOD   : integer := 3;       -- stall every N cycles when mode=1
    STALL_SEED       : integer := 1337;    -- deterministic LFSR seed
    INJECT_ERR_CODE  : integer := 0;       -- 0=OKAY(00), 2=SLVERR(10), 3=DECERR(11)
    INJECT_ERR_BURST : integer := -1;      -- 0-based external burst index within run (-1 = disabled)
    INJECT_ERR_RUN   : integer := 1        -- 1-based run number on which to inject error
  );
  port (
    clk             : in  std_logic;
    rst             : in  std_logic;
    run_id          : in  integer;
    cycle_now       : in  integer;

    -- AXI4 Write Address Channel
    awvalid         : in  std_logic;
    awready         : out std_logic;
    awaddr          : in  std_logic_vector(63 downto 0);
    awlen           : in  std_logic_vector(7 downto 0);
    awsize          : in  std_logic_vector(2 downto 0);
    awburst         : in  std_logic_vector(1 downto 0);
    awid            : in  std_logic_vector(0 downto 0);

    -- AXI4 Write Data Channel
    wvalid          : in  std_logic;
    wready          : out std_logic;
    wdata           : in  std_logic_vector(63 downto 0);
    wstrb           : in  std_logic_vector(7 downto 0);
    wlast           : in  std_logic;

    -- AXI4 Write Response Channel
    bvalid          : out std_logic;
    bready          : in  std_logic;
    bresp           : out std_logic_vector(1 downto 0);
    bid             : out std_logic_vector(0 downto 0);

    -- Control & telemetry
    clear           : in  std_logic;
    dump            : in  std_logic;
    n_bursts        : out integer;
    n_beats         : out integer;
    n_bresp         : out integer;
    n_bresp_err     : out integer;
    len_min         : out integer;
    len_max         : out integer;
    max_outstanding : out integer;
    proto_errors    : out integer;
    addr_oob_errors : out integer;
    final_b_cycle   : out integer
  );
end entity;

architecture sim of axi4_slave_mem_model is
  constant POISON_WORD : std_logic_vector(63 downto 0) := X"DEADBEEFDEADBEEF";
  constant Q_DEPTH     : integer := 64;
  constant BASE_ADDR   : unsigned(63 downto 0) :=
    to_unsigned(BASE_ADDR_HI, 32) & to_unsigned(BASE_ADDR_LO, 32);
  constant MEM_BYTES   : unsigned(63 downto 0) := to_unsigned(WORDS * 8, 64);

  type mem_t is array (0 to WORDS - 1) of std_logic_vector(63 downto 0);

  type aw_rec_t is record
    addr_word : integer;
    len_beats : integer;
    burst_idx : integer;
    id        : std_logic;
    oob       : boolean;
  end record;
  type aw_q_t is array (0 to Q_DEPTH - 1) of aw_rec_t;

  type b_rec_t is record
    due_cyc : integer;
    resp    : std_logic_vector(1 downto 0);
    id      : std_logic;
  end record;
  type b_q_t is array (0 to Q_DEPTH - 1) of b_rec_t;

  signal awready_s : std_logic := '0';
  signal wready_s  : std_logic := '0';
  signal bvalid_s  : std_logic := '0';
  signal bresp_s   : std_logic_vector(1 downto 0) := "00";
  signal bid_s     : std_logic_vector(0 downto 0) := "0";

  function lfsr_next(x : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable fb : std_logic;
    variable r  : std_logic_vector(31 downto 0);
  begin
    fb := x(31) xor x(21) xor x(1) xor x(0);
    r  := x(30 downto 0) & fb;
    if r = X"00000000" then
      r := X"A5A55A5A";
    end if;
    return r;
  end function;

  function err_code_to_slv(code : integer) return std_logic_vector is
  begin
    case code is
      when 1 => return "01"; -- EXOKAY
      when 2 => return "10"; -- SLVERR
      when 3 => return "11"; -- DECERR
      when others => return "00"; -- OKAY
    end case;
  end function;

begin
  awready <= awready_s;
  wready  <= wready_s;
  bvalid  <= bvalid_s;
  bresp   <= bresp_s;
  bid     <= bid_s;

  process (clk)
    variable mem       : mem_t := (others => POISON_WORD);
    variable aw_q      : aw_q_t;
    variable aw_hd     : integer := 0;
    variable aw_tl     : integer := 0;
    variable aw_cnt    : integer := 0;

    variable b_q       : b_q_t;
    variable b_hd      : integer := 0;
    variable b_tl      : integer := 0;
    variable b_cnt     : integer := 0;

    variable beat_idx  : integer := 0;
    variable out_cnt   : integer := 0;
    variable lcyc      : integer := 0;

    variable bursts_v  : integer := 0;
    variable beats_v   : integer := 0;
    variable bresp_v   : integer := 0;
    variable berr_v    : integer := 0;
    variable lmin_v    : integer := 999999;
    variable lmax_v    : integer := 0;
    variable mout_v    : integer := 0;
    variable perr_v    : integer := 0;
    variable oob_v     : integer := 0;
    variable last_bc_v : integer := 0;

    -- Protocol stability monitors
    variable prev_aw_stall : boolean := false;
    variable prev_awaddr   : std_logic_vector(63 downto 0) := (others => '0');
    variable prev_awlen    : std_logic_vector(7 downto 0) := (others => '0');
    variable prev_w_stall  : boolean := false;
    variable prev_wdata    : std_logic_vector(63 downto 0) := (others => '0');
    variable prev_wstrb    : std_logic_vector(7 downto 0) := (others => '0');
    variable prev_wlast    : std_logic := '0';

    -- LFSR state for deterministic stalls & variable B latency
    variable lfsr : std_logic_vector(31 downto 0) :=
      std_logic_vector(to_unsigned((STALL_SEED mod 2147483647) + 1, 32));

    -- Working variables
    variable aw_rdy_n, w_rdy_n : std_logic;
    variable addr_u    : unsigned(63 downto 0);
    variable off_u     : unsigned(63 downto 0);
    variable len_i     : integer;
    variable end_4k    : integer;
    variable oob_flag  : boolean;
    variable w_idx     : integer;
    variable word_tmp  : std_logic_vector(63 downto 0);
    variable b_lat     : integer;
    variable b_span    : integer;
    variable resp_code : std_logic_vector(1 downto 0);
    variable cur_aw    : aw_rec_t;
    variable b_done_now : boolean;

    file f : text;
    variable l : line;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        mem := (others => POISON_WORD);
        aw_hd := 0; aw_tl := 0; aw_cnt := 0;
        b_hd  := 0; b_tl  := 0; b_cnt  := 0;
        beat_idx := 0; out_cnt := 0; lcyc := 0;
        bursts_v := 0; beats_v := 0; bresp_v := 0; berr_v := 0;
        lmin_v := 999999; lmax_v := 0; mout_v := 0;
        perr_v := 0; oob_v := 0; last_bc_v := 0;
        prev_aw_stall := false; prev_w_stall := false;
        lfsr := std_logic_vector(to_unsigned((STALL_SEED mod 2147483647) + 1, 32));
        awready_s <= '0';
        wready_s  <= '0';
        bvalid_s  <= '0';
        bresp_s   <= "00";
        bid_s     <= "0";
      elsif clear = '1' then
        mem := (others => POISON_WORD);
        aw_hd := 0; aw_tl := 0; aw_cnt := 0;
        b_hd  := 0; b_tl  := 0; b_cnt  := 0;
        beat_idx := 0; out_cnt := 0;
        bursts_v := 0; beats_v := 0; bresp_v := 0; berr_v := 0;
        lmin_v := 999999; lmax_v := 0; mout_v := 0;
        perr_v := 0; oob_v := 0; last_bc_v := 0;
        prev_aw_stall := false; prev_w_stall := false;
        awready_s <= '0';
        wready_s  <= '0';
        bvalid_s  <= '0';
        bresp_s   <= "00";
        bid_s     <= "0";
      else
        lcyc := lcyc + 1;
        lfsr := lfsr_next(lfsr);

        -- -----------------------------------------------------------------
        -- AXI4 stability checks for stalled AW and W channels
        -- -----------------------------------------------------------------
        if prev_aw_stall then
          if awvalid /= '1' or awaddr /= prev_awaddr or awlen /= prev_awlen then
            report "AXI4_PROTO_ERR: AW channel changed while stalled (AWREADY=0)" severity error;
            perr_v := perr_v + 1;
          end if;
        end if;
        if prev_w_stall then
          if wvalid /= '1' or wdata /= prev_wdata or wstrb /= prev_wstrb or wlast /= prev_wlast then
            report "AXI4_PROTO_ERR: W channel changed while stalled (WREADY=0)" severity error;
            perr_v := perr_v + 1;
          end if;
        end if;

        -- -----------------------------------------------------------------
        -- 1. Retire active B response if handshake completes
        -- -----------------------------------------------------------------
        b_done_now := false;
        if bvalid_s = '1' and bready = '1' then
          b_done_now := true;
          bresp_v := bresp_v + 1;
          if bresp_s /= "00" then
            berr_v := berr_v + 1;
          end if;
          last_bc_v := cycle_now;
          if out_cnt > 0 then
            out_cnt := out_cnt - 1;
          end if;
          b_hd  := (b_hd + 1) mod Q_DEPTH;
          b_cnt := b_cnt - 1;
          bvalid_s <= '0';
        end if;

        -- -----------------------------------------------------------------
        -- 2. Accept AW request
        -- -----------------------------------------------------------------
        if awvalid = '1' and awready_s = '1' then
          addr_u := unsigned(awaddr);
          len_i  := to_integer(unsigned(awlen)) + 1;

          -- Check AWSIZE (8 bytes = "011") and AWBURST (INCR = "01")
          if awsize /= "011" then
            report "AXI4_PROTO_ERR: unexpected AWSIZE /= 011" severity error;
            perr_v := perr_v + 1;
          end if;
          if awburst /= "01" then
            report "AXI4_PROTO_ERR: unexpected AWBURST /= 01 (INCR)" severity error;
            perr_v := perr_v + 1;
          end if;

          -- Check 4KB boundary crossing
          end_4k := to_integer(addr_u(11 downto 0)) + len_i * 8;
          if end_4k > 4096 then
            report "AXI4_PROTO_ERR: AW burst crosses 4KB boundary" severity error;
            perr_v := perr_v + 1;
          end if;

          -- Check address range [BASE_ADDR, BASE_ADDR + WORDS*8)
          oob_flag := false;
          if addr_u < BASE_ADDR or (addr_u - BASE_ADDR) + to_unsigned(len_i * 8, 64) > MEM_BYTES then
            oob_flag := true;
            oob_v := oob_v + 1;
            report "AXI4_ADDR_OOB: AWADDR outside target matrix buffer" severity error;
            w_idx := 0;
          else
            off_u := addr_u - BASE_ADDR;
            if off_u(2 downto 0) /= "000" then
              report "AXI4_PROTO_ERR: unaligned 64-bit AWADDR" severity error;
              perr_v := perr_v + 1;
            end if;
            w_idx := to_integer(off_u(31 downto 3));
          end if;

          aw_q(aw_tl).addr_word := w_idx;
          aw_q(aw_tl).len_beats := len_i;
          aw_q(aw_tl).burst_idx := bursts_v;
          aw_q(aw_tl).id        := awid(0);
          aw_q(aw_tl).oob       := oob_flag;
          aw_tl  := (aw_tl + 1) mod Q_DEPTH;
          aw_cnt := aw_cnt + 1;

          bursts_v := bursts_v + 1;
          if len_i < lmin_v then lmin_v := len_i; end if;
          if len_i > lmax_v then lmax_v := len_i; end if;

          out_cnt := out_cnt + 1;
          if out_cnt > mout_v then mout_v := out_cnt; end if;
        end if;

        -- -----------------------------------------------------------------
        -- 3. Accept W data beat for head AW transaction
        -- -----------------------------------------------------------------
        if wvalid = '1' and wready_s = '1' then
          if aw_cnt = 0 then
            report "AXI4_PROTO_ERR: W beat accepted with empty AW queue" severity error;
            perr_v := perr_v + 1;
          else
            cur_aw := aw_q(aw_hd);
            w_idx  := cur_aw.addr_word + beat_idx;
            if (not cur_aw.oob) and w_idx >= 0 and w_idx < WORDS then
              word_tmp := mem(w_idx);
              for b in 0 to 7 loop
                if wstrb(b) = '1' then
                  word_tmp(8 * b + 7 downto 8 * b) := wdata(8 * b + 7 downto 8 * b);
                end if;
              end loop;
              mem(w_idx) := word_tmp;
            end if;

            beats_v  := beats_v + 1;
            beat_idx := beat_idx + 1;

            if beat_idx = cur_aw.len_beats then
              if wlast /= '1' then
                report "AXI4_PROTO_ERR: WLAST /= 1 on final beat of burst" severity error;
                perr_v := perr_v + 1;
              end if;
              -- Schedule B response with deterministic variable latency
              b_span := B_LATENCY_MAX - B_LATENCY_MIN;
              if b_span > 0 then
                b_lat := B_LATENCY_MIN + (to_integer(unsigned(lfsr(15 downto 0))) mod (b_span + 1));
              else
                b_lat := B_LATENCY_MIN;
              end if;
              if b_lat < 1 then
                b_lat := 1;
              end if;

              if cur_aw.oob then
                resp_code := "11"; -- DECERR on out-of-range
              elsif INJECT_ERR_CODE /= 0 and run_id = INJECT_ERR_RUN and cur_aw.burst_idx = INJECT_ERR_BURST then
                resp_code := err_code_to_slv(INJECT_ERR_CODE);
              else
                resp_code := "00"; -- OKAY
              end if;

              b_q(b_tl).due_cyc := lcyc + b_lat;
              b_q(b_tl).resp    := resp_code;
              b_q(b_tl).id      := cur_aw.id;
              b_tl  := (b_tl + 1) mod Q_DEPTH;
              b_cnt := b_cnt + 1;

              aw_hd    := (aw_hd + 1) mod Q_DEPTH;
              aw_cnt   := aw_cnt - 1;
              beat_idx := 0;
            else
              if wlast = '1' then
                report "AXI4_PROTO_ERR: premature WLAST before AWLEN+1 beats" severity error;
                perr_v := perr_v + 1;
              end if;
            end if;
          end if;
        end if;

        -- -----------------------------------------------------------------
        -- 4. Present next due B response (keep stable once BVALID=1)
        -- -----------------------------------------------------------------
        if (bvalid_s = '0' or b_done_now) then
          if b_cnt > 0 and lcyc >= b_q(b_hd).due_cyc then
            bvalid_s <= '1';
            bresp_s  <= b_q(b_hd).resp;
            bid_s(0) <= b_q(b_hd).id;
          else
            bvalid_s <= '0';
          end if;
        end if;

        -- -----------------------------------------------------------------
        -- 5. Compute next-cycle AWREADY and WREADY backpressure
        -- -----------------------------------------------------------------
        aw_rdy_n := '1';
        if aw_cnt >= Q_DEPTH - 2 or b_cnt >= Q_DEPTH - 2 then
          aw_rdy_n := '0';
        elsif AW_STALL_MODE = 1 and AW_STALL_PERIOD > 1 then
          if (lcyc mod AW_STALL_PERIOD) = 0 then
            aw_rdy_n := '0';
          end if;
        elsif AW_STALL_MODE = 2 then
          if unsigned(lfsr(7 downto 0)) < 96 then -- ~37.5% stall rate
            aw_rdy_n := '0';
          end if;
        end if;

        w_rdy_n := '1';
        if aw_cnt = 0 then
          w_rdy_n := '0';
        elsif W_STALL_MODE = 1 and W_STALL_PERIOD > 1 then
          if (lcyc mod W_STALL_PERIOD) = 0 then
            w_rdy_n := '0';
          end if;
        elsif W_STALL_MODE = 2 then
          if unsigned(lfsr(15 downto 8)) < 96 then -- ~37.5% stall rate
            w_rdy_n := '0';
          end if;
        end if;

        awready_s <= aw_rdy_n;
        wready_s  <= w_rdy_n;

        -- Record channel state for next-cycle stability check
        prev_aw_stall := (awvalid = '1' and awready_s = '0');
        prev_awaddr   := awaddr;
        prev_awlen    := awlen;
        prev_w_stall  := (wvalid = '1' and wready_s = '0');
        prev_wdata    := wdata;
        prev_wstrb    := wstrb;
        prev_wlast    := wlast;

        -- -----------------------------------------------------------------
        -- 6. Dump memory contents to hex file when requested
        -- -----------------------------------------------------------------
        if dump = '1' then
          if run_id = 1 then
            file_open(f, "c_out_run1.hex", write_mode);
          else
            file_open(f, "c_out_run2.hex", write_mode);
          end if;
          for k in 0 to WORDS - 1 loop
            hwrite(l, mem(k));
            writeline(f, l);
          end loop;
          file_close(f);
        end if;
      end if;

      -- Telemetry outputs
      n_bursts        <= bursts_v;
      n_beats         <= beats_v;
      n_bresp         <= bresp_v;
      n_bresp_err     <= berr_v;
      if lmin_v = 999999 then len_min <= 0; else len_min <= lmin_v; end if;
      len_max         <= lmax_v;
      max_outstanding <= mout_v;
      proto_errors    <= perr_v;
      addr_oob_errors <= oob_v;
      final_b_cycle   <= last_bc_v;
    end if;
  end process;
end architecture;
