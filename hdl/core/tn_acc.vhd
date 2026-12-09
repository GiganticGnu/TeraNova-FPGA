-- =============================================================================
-- hdl/core/tn_acc.vhd  --  since board step 4 (burst-datapath), branch teranova-steps
-- The accumulator exactly as it ran on the board in v6: ip_repo/MatMul5x5_Acc/src/
-- MatMul5x5_Accumulator.vhd of tag badr-zcu102-v6-fixed (rev 5, Badr: output
-- holding registers). Entity MatMul5x5_Accumulator -> tn_acc.
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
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

    -- Input matrix: 25 parallel 64-bit signals
    A0    : in  std_logic_vector(63 downto 0);
    A1    : in  std_logic_vector(63 downto 0);
    A2    : in  std_logic_vector(63 downto 0);
    A3    : in  std_logic_vector(63 downto 0);
    A4    : in  std_logic_vector(63 downto 0);
    A5    : in  std_logic_vector(63 downto 0);
    A6    : in  std_logic_vector(63 downto 0);
    A7    : in  std_logic_vector(63 downto 0);
    A8    : in  std_logic_vector(63 downto 0);
    A9    : in  std_logic_vector(63 downto 0);
    A10   : in  std_logic_vector(63 downto 0);
    A11   : in  std_logic_vector(63 downto 0);
    A12   : in  std_logic_vector(63 downto 0);
    A13   : in  std_logic_vector(63 downto 0);
    A14   : in  std_logic_vector(63 downto 0);
    A15   : in  std_logic_vector(63 downto 0);
    A16   : in  std_logic_vector(63 downto 0);
    A17   : in  std_logic_vector(63 downto 0);
    A18   : in  std_logic_vector(63 downto 0);
    A19   : in  std_logic_vector(63 downto 0);
    A20   : in  std_logic_vector(63 downto 0);
    A21   : in  std_logic_vector(63 downto 0);
    A22   : in  std_logic_vector(63 downto 0);
    A23   : in  std_logic_vector(63 downto 0);
    A24   : in  std_logic_vector(63 downto 0);

    valid : in  std_logic;
    ready : out std_logic;

    -- Output matrix
    C0    : out std_logic_vector(63 downto 0);
    C1    : out std_logic_vector(63 downto 0);
    C2    : out std_logic_vector(63 downto 0);
    C3    : out std_logic_vector(63 downto 0);
    C4    : out std_logic_vector(63 downto 0);
    C5    : out std_logic_vector(63 downto 0);
    C6    : out std_logic_vector(63 downto 0);
    C7    : out std_logic_vector(63 downto 0);
    C8    : out std_logic_vector(63 downto 0);
    C9    : out std_logic_vector(63 downto 0);
    C10   : out std_logic_vector(63 downto 0);
    C11   : out std_logic_vector(63 downto 0);
    C12   : out std_logic_vector(63 downto 0);
    C13   : out std_logic_vector(63 downto 0);
    C14   : out std_logic_vector(63 downto 0);
    C15   : out std_logic_vector(63 downto 0);
    C16   : out std_logic_vector(63 downto 0);
    C17   : out std_logic_vector(63 downto 0);
    C18   : out std_logic_vector(63 downto 0);
    C19   : out std_logic_vector(63 downto 0);
    C20   : out std_logic_vector(63 downto 0);
    C21   : out std_logic_vector(63 downto 0);
    C22   : out std_logic_vector(63 downto 0);
    C23   : out std_logic_vector(63 downto 0);
    C24   : out std_logic_vector(63 downto 0);

    C_valid : out std_logic;
    C_ready : in  std_logic
  );
end entity;

architecture rtl of tn_acc is

  -- Accumulator registers (128-bit to hold sums of up to 5 64-bit values)
  signal acc0  : std_logic_vector(127 downto 0);
  signal acc1  : std_logic_vector(127 downto 0);
  signal acc2  : std_logic_vector(127 downto 0);
  signal acc3  : std_logic_vector(127 downto 0);
  signal acc4  : std_logic_vector(127 downto 0);
  signal acc5  : std_logic_vector(127 downto 0);
  signal acc6  : std_logic_vector(127 downto 0);
  signal acc7  : std_logic_vector(127 downto 0);
  signal acc8  : std_logic_vector(127 downto 0);
  signal acc9  : std_logic_vector(127 downto 0);
  signal acc10 : std_logic_vector(127 downto 0);
  signal acc11 : std_logic_vector(127 downto 0);
  signal acc12 : std_logic_vector(127 downto 0);
  signal acc13 : std_logic_vector(127 downto 0);
  signal acc14 : std_logic_vector(127 downto 0);
  signal acc15 : std_logic_vector(127 downto 0);
  signal acc16 : std_logic_vector(127 downto 0);
  signal acc17 : std_logic_vector(127 downto 0);
  signal acc18 : std_logic_vector(127 downto 0);
  signal acc19 : std_logic_vector(127 downto 0);
  signal acc20 : std_logic_vector(127 downto 0);
  signal acc21 : std_logic_vector(127 downto 0);
  signal acc22 : std_logic_vector(127 downto 0);
  signal acc23 : std_logic_vector(127 downto 0);
  signal acc24 : std_logic_vector(127 downto 0);

  -- Output holding registers to decouple accumulator internal reset from RAM_INTERFACE read window
  signal hold_C0  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C1  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C2  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C3  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C4  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C5  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C6  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C7  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C8  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C9  : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C10 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C11 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C12 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C13 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C14 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C15 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C16 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C17 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C18 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C19 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C20 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C21 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C22 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C23 : std_logic_vector(63 downto 0) := (others => '0');
  signal hold_C24 : std_logic_vector(63 downto 0) := (others => '0');

  -- Matrix counter: counts inputs from 0 to NUM_ACCUMULATIONS-1
  signal matrix_count : unsigned(31 downto 0);

  type state_type is (IDLE, ACCUMULATING, OUTPUT_VALID);
  signal state : state_type := IDLE;

  -- Function to add two 64-bit values and store in 128-bit accumulator
  function add_to_acc(acc : std_logic_vector(127 downto 0); 
                      val : std_logic_vector(63 downto 0)) 
    return std_logic_vector is
    variable acc_unsigned : unsigned(127 downto 0);
    variable val_unsigned : unsigned(127 downto 0);
    variable result       : unsigned(127 downto 0);
  begin
    acc_unsigned := unsigned(acc);
    val_unsigned := resize(unsigned(val), 128);
    result := acc_unsigned + val_unsigned;
    return std_logic_vector(result);
  end function;

begin

  -- Main control FSM
  process(clk, rst) is
  begin
    if rst = '1' then
      state        <= IDLE;
      ready        <= '1';
      C_valid      <= '0';
      matrix_count <= (others => '0');
      
      acc0  <= (others => '0'); acc1  <= (others => '0'); acc2  <= (others => '0');
      acc3  <= (others => '0'); acc4  <= (others => '0'); acc5  <= (others => '0');
      acc6  <= (others => '0'); acc7  <= (others => '0'); acc8  <= (others => '0');
      acc9  <= (others => '0'); acc10 <= (others => '0'); acc11 <= (others => '0');
      acc12 <= (others => '0'); acc13 <= (others => '0'); acc14 <= (others => '0');
      acc15 <= (others => '0'); acc16 <= (others => '0'); acc17 <= (others => '0');
      acc18 <= (others => '0'); acc19 <= (others => '0'); acc20 <= (others => '0');
      acc21 <= (others => '0'); acc22 <= (others => '0'); acc23 <= (others => '0');
      acc24 <= (others => '0');

      hold_C0  <= (others => '0'); hold_C1  <= (others => '0'); hold_C2  <= (others => '0');
      hold_C3  <= (others => '0'); hold_C4  <= (others => '0'); hold_C5  <= (others => '0');
      hold_C6  <= (others => '0'); hold_C7  <= (others => '0'); hold_C8  <= (others => '0');
      hold_C9  <= (others => '0'); hold_C10 <= (others => '0'); hold_C11 <= (others => '0');
      hold_C12 <= (others => '0'); hold_C13 <= (others => '0'); hold_C14 <= (others => '0');
      hold_C15 <= (others => '0'); hold_C16 <= (others => '0'); hold_C17 <= (others => '0');
      hold_C18 <= (others => '0'); hold_C19 <= (others => '0'); hold_C20 <= (others => '0');
      hold_C21 <= (others => '0'); hold_C22 <= (others => '0'); hold_C23 <= (others => '0');
      hold_C24 <= (others => '0');
      
    elsif rising_edge(clk) then
      
      case state is
        when IDLE =>
          ready   <= '1';
          C_valid <= '0';
          
          -- Accept new data when valid is asserted
          if valid = '1' then
            -- Add input matrix to accumulators
            acc0  <= add_to_acc(acc0,  A0);
            acc1  <= add_to_acc(acc1,  A1);
            acc2  <= add_to_acc(acc2,  A2);
            acc3  <= add_to_acc(acc3,  A3);
            acc4  <= add_to_acc(acc4,  A4);
            acc5  <= add_to_acc(acc5,  A5);
            acc6  <= add_to_acc(acc6,  A6);
            acc7  <= add_to_acc(acc7,  A7);
            acc8  <= add_to_acc(acc8,  A8);
            acc9  <= add_to_acc(acc9,  A9);
            acc10 <= add_to_acc(acc10, A10);
            acc11 <= add_to_acc(acc11, A11);
            acc12 <= add_to_acc(acc12, A12);
            acc13 <= add_to_acc(acc13, A13);
            acc14 <= add_to_acc(acc14, A14);
            acc15 <= add_to_acc(acc15, A15);
            acc16 <= add_to_acc(acc16, A16);
            acc17 <= add_to_acc(acc17, A17);
            acc18 <= add_to_acc(acc18, A18);
            acc19 <= add_to_acc(acc19, A19);
            acc20 <= add_to_acc(acc20, A20);
            acc21 <= add_to_acc(acc21, A21);
            acc22 <= add_to_acc(acc22, A22);
            acc23 <= add_to_acc(acc23, A23);
            acc24 <= add_to_acc(acc24, A24);
            
            -- Increment matrix counter
            if matrix_count = NUM_ACCUMULATIONS - 1 then
              -- Last matrix received, prepare to output
              state   <= OUTPUT_VALID;
              ready   <= '0';
              C_valid <= '1';
              hold_C0  <= add_to_acc(acc0,  A0)(63 downto 0);
              hold_C1  <= add_to_acc(acc1,  A1)(63 downto 0);
              hold_C2  <= add_to_acc(acc2,  A2)(63 downto 0);
              hold_C3  <= add_to_acc(acc3,  A3)(63 downto 0);
              hold_C4  <= add_to_acc(acc4,  A4)(63 downto 0);
              hold_C5  <= add_to_acc(acc5,  A5)(63 downto 0);
              hold_C6  <= add_to_acc(acc6,  A6)(63 downto 0);
              hold_C7  <= add_to_acc(acc7,  A7)(63 downto 0);
              hold_C8  <= add_to_acc(acc8,  A8)(63 downto 0);
              hold_C9  <= add_to_acc(acc9,  A9)(63 downto 0);
              hold_C10 <= add_to_acc(acc10, A10)(63 downto 0);
              hold_C11 <= add_to_acc(acc11, A11)(63 downto 0);
              hold_C12 <= add_to_acc(acc12, A12)(63 downto 0);
              hold_C13 <= add_to_acc(acc13, A13)(63 downto 0);
              hold_C14 <= add_to_acc(acc14, A14)(63 downto 0);
              hold_C15 <= add_to_acc(acc15, A15)(63 downto 0);
              hold_C16 <= add_to_acc(acc16, A16)(63 downto 0);
              hold_C17 <= add_to_acc(acc17, A17)(63 downto 0);
              hold_C18 <= add_to_acc(acc18, A18)(63 downto 0);
              hold_C19 <= add_to_acc(acc19, A19)(63 downto 0);
              hold_C20 <= add_to_acc(acc20, A20)(63 downto 0);
              hold_C21 <= add_to_acc(acc21, A21)(63 downto 0);
              hold_C22 <= add_to_acc(acc22, A22)(63 downto 0);
              hold_C23 <= add_to_acc(acc23, A23)(63 downto 0);
              hold_C24 <= add_to_acc(acc24, A24)(63 downto 0);
            else
              -- More matrices to accumulate
              matrix_count <= matrix_count + 1;
              state        <= ACCUMULATING;
              ready        <= '0';
            end if;
          end if;

        when ACCUMULATING =>
          ready   <= '1';
          C_valid <= '0';
          
          -- Accept next data when valid is asserted
          if valid = '1' then
            -- Add input matrix to accumulators
            acc0  <= add_to_acc(acc0,  A0);
            acc1  <= add_to_acc(acc1,  A1);
            acc2  <= add_to_acc(acc2,  A2);
            acc3  <= add_to_acc(acc3,  A3);
            acc4  <= add_to_acc(acc4,  A4);
            acc5  <= add_to_acc(acc5,  A5);
            acc6  <= add_to_acc(acc6,  A6);
            acc7  <= add_to_acc(acc7,  A7);
            acc8  <= add_to_acc(acc8,  A8);
            acc9  <= add_to_acc(acc9,  A9);
            acc10 <= add_to_acc(acc10, A10);
            acc11 <= add_to_acc(acc11, A11);
            acc12 <= add_to_acc(acc12, A12);
            acc13 <= add_to_acc(acc13, A13);
            acc14 <= add_to_acc(acc14, A14);
            acc15 <= add_to_acc(acc15, A15);
            acc16 <= add_to_acc(acc16, A16);
            acc17 <= add_to_acc(acc17, A17);
            acc18 <= add_to_acc(acc18, A18);
            acc19 <= add_to_acc(acc19, A19);
            acc20 <= add_to_acc(acc20, A20);
            acc21 <= add_to_acc(acc21, A21);
            acc22 <= add_to_acc(acc22, A22);
            acc23 <= add_to_acc(acc23, A23);
            acc24 <= add_to_acc(acc24, A24);
            
            -- Increment matrix counter
            if matrix_count = NUM_ACCUMULATIONS - 1 then
              -- Last matrix received, prepare to output
              state   <= OUTPUT_VALID;
              ready   <= '0';
              C_valid <= '1';
              hold_C0  <= add_to_acc(acc0,  A0)(63 downto 0);
              hold_C1  <= add_to_acc(acc1,  A1)(63 downto 0);
              hold_C2  <= add_to_acc(acc2,  A2)(63 downto 0);
              hold_C3  <= add_to_acc(acc3,  A3)(63 downto 0);
              hold_C4  <= add_to_acc(acc4,  A4)(63 downto 0);
              hold_C5  <= add_to_acc(acc5,  A5)(63 downto 0);
              hold_C6  <= add_to_acc(acc6,  A6)(63 downto 0);
              hold_C7  <= add_to_acc(acc7,  A7)(63 downto 0);
              hold_C8  <= add_to_acc(acc8,  A8)(63 downto 0);
              hold_C9  <= add_to_acc(acc9,  A9)(63 downto 0);
              hold_C10 <= add_to_acc(acc10, A10)(63 downto 0);
              hold_C11 <= add_to_acc(acc11, A11)(63 downto 0);
              hold_C12 <= add_to_acc(acc12, A12)(63 downto 0);
              hold_C13 <= add_to_acc(acc13, A13)(63 downto 0);
              hold_C14 <= add_to_acc(acc14, A14)(63 downto 0);
              hold_C15 <= add_to_acc(acc15, A15)(63 downto 0);
              hold_C16 <= add_to_acc(acc16, A16)(63 downto 0);
              hold_C17 <= add_to_acc(acc17, A17)(63 downto 0);
              hold_C18 <= add_to_acc(acc18, A18)(63 downto 0);
              hold_C19 <= add_to_acc(acc19, A19)(63 downto 0);
              hold_C20 <= add_to_acc(acc20, A20)(63 downto 0);
              hold_C21 <= add_to_acc(acc21, A21)(63 downto 0);
              hold_C22 <= add_to_acc(acc22, A22)(63 downto 0);
              hold_C23 <= add_to_acc(acc23, A23)(63 downto 0);
              hold_C24 <= add_to_acc(acc24, A24)(63 downto 0);
            else
              -- More matrices to accumulate
              matrix_count <= matrix_count + 1;
            end if;
          end if;

        when OUTPUT_VALID =>
          ready <= '0';
          
          -- Wait for downstream to accept the data
          if C_ready = '1' then
            C_valid      <= '0';
            ready        <= '1';
            state        <= IDLE;
            matrix_count <= (others => '0');
            
            -- Reset accumulators for next batch
            acc0  <= (others => '0'); acc1  <= (others => '0'); acc2  <= (others => '0');
            acc3  <= (others => '0'); acc4  <= (others => '0'); acc5  <= (others => '0');
            acc6  <= (others => '0'); acc7  <= (others => '0'); acc8  <= (others => '0');
            acc9  <= (others => '0'); acc10 <= (others => '0'); acc11 <= (others => '0');
            acc12 <= (others => '0'); acc13 <= (others => '0'); acc14 <= (others => '0');
            acc15 <= (others => '0'); acc16 <= (others => '0'); acc17 <= (others => '0');
            acc18 <= (others => '0'); acc19 <= (others => '0'); acc20 <= (others => '0');
            acc21 <= (others => '0'); acc22 <= (others => '0'); acc23 <= (others => '0');
            acc24 <= (others => '0');
          end if;

      end case;
    end if;
  end process;

  -- Output assignments from holding registers (decoupled from accumulator internal clear)
  C0  <= hold_C0;   C1  <= hold_C1;   C2  <= hold_C2;
  C3  <= hold_C3;   C4  <= hold_C4;   C5  <= hold_C5;
  C6  <= hold_C6;   C7  <= hold_C7;   C8  <= hold_C8;
  C9  <= hold_C9;   C10 <= hold_C10;  C11 <= hold_C11;
  C12 <= hold_C12;  C13 <= hold_C13;  C14 <= hold_C14;
  C15 <= hold_C15;  C16 <= hold_C16;  C17 <= hold_C17;
  C18 <= hold_C18;  C19 <= hold_C19;  C20 <= hold_C20;
  C21 <= hold_C21;  C22 <= hold_C22;  C23 <= hold_C23;
  C24 <= hold_C24;

end architecture;
