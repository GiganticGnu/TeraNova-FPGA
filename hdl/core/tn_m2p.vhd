-- =============================================================================
-- hdl/core/tn_m2p.vhd  --  since board step 9 (fixed-point), branch teranova-steps
-- matrix_to_ports, fixed-point version (sim/steps/9_fixed_point/matrix_to_ports_fx.vhd,
-- = hdl/rung9/tn_m2p.vhd of branch teranova-final): 25 values of W bits.
-- Board copy: the entity names are tn_* here; everything below this header
-- is the source named above.
-- =============================================================================
-- =============================================================================
-- matrix_to_ports  --  generic word width (ladder step 9_fixed_point, 2 Dec 2026)
-- TeraNova FPGA project, Kai Janssen.
-- Same function as the original matrix_to_ports: splits a 5x5 block (25 words,
-- word 0 in the MOST significant position) into 25 ports. The word width is
-- now the generic W (64 in the original, 16 for the fixed-point rung).
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity tn_m2p is
  generic (W : integer := 16);
  port (   M_in  : in  std_logic_vector(25*W-1 downto 0);
           Out0  : out std_logic_vector(W-1 downto 0);
           Out1  : out std_logic_vector(W-1 downto 0);
           Out2  : out std_logic_vector(W-1 downto 0);
           Out3  : out std_logic_vector(W-1 downto 0);
           Out4  : out std_logic_vector(W-1 downto 0);
           Out5  : out std_logic_vector(W-1 downto 0);
           Out6  : out std_logic_vector(W-1 downto 0);
           Out7  : out std_logic_vector(W-1 downto 0);
           Out8  : out std_logic_vector(W-1 downto 0);
           Out9  : out std_logic_vector(W-1 downto 0);
           Out10 : out std_logic_vector(W-1 downto 0);
           Out11 : out std_logic_vector(W-1 downto 0);
           Out12 : out std_logic_vector(W-1 downto 0);
           Out13 : out std_logic_vector(W-1 downto 0);
           Out14 : out std_logic_vector(W-1 downto 0);
           Out15 : out std_logic_vector(W-1 downto 0);
           Out16 : out std_logic_vector(W-1 downto 0);
           Out17 : out std_logic_vector(W-1 downto 0);
           Out18 : out std_logic_vector(W-1 downto 0);
           Out19 : out std_logic_vector(W-1 downto 0);
           Out20 : out std_logic_vector(W-1 downto 0);
           Out21 : out std_logic_vector(W-1 downto 0);
           Out22 : out std_logic_vector(W-1 downto 0);
           Out23 : out std_logic_vector(W-1 downto 0);
           Out24 : out std_logic_vector(W-1 downto 0));
end entity;

architecture rtl of tn_m2p is
begin
  Out0 <= M_in((24)*W+W-1 downto (24)*W);
  Out1 <= M_in((23)*W+W-1 downto (23)*W);
  Out2 <= M_in((22)*W+W-1 downto (22)*W);
  Out3 <= M_in((21)*W+W-1 downto (21)*W);
  Out4 <= M_in((20)*W+W-1 downto (20)*W);
  Out5 <= M_in((19)*W+W-1 downto (19)*W);
  Out6 <= M_in((18)*W+W-1 downto (18)*W);
  Out7 <= M_in((17)*W+W-1 downto (17)*W);
  Out8 <= M_in((16)*W+W-1 downto (16)*W);
  Out9 <= M_in((15)*W+W-1 downto (15)*W);
  Out10 <= M_in((14)*W+W-1 downto (14)*W);
  Out11 <= M_in((13)*W+W-1 downto (13)*W);
  Out12 <= M_in((12)*W+W-1 downto (12)*W);
  Out13 <= M_in((11)*W+W-1 downto (11)*W);
  Out14 <= M_in((10)*W+W-1 downto (10)*W);
  Out15 <= M_in((9)*W+W-1 downto (9)*W);
  Out16 <= M_in((8)*W+W-1 downto (8)*W);
  Out17 <= M_in((7)*W+W-1 downto (7)*W);
  Out18 <= M_in((6)*W+W-1 downto (6)*W);
  Out19 <= M_in((5)*W+W-1 downto (5)*W);
  Out20 <= M_in((4)*W+W-1 downto (4)*W);
  Out21 <= M_in((3)*W+W-1 downto (3)*W);
  Out22 <= M_in((2)*W+W-1 downto (2)*W);
  Out23 <= M_in((1)*W+W-1 downto (1)*W);
  Out24 <= M_in((0)*W+W-1 downto (0)*W);
end architecture;
