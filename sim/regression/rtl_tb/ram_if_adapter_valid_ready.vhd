--------------------------------------------------------------------------------
-- Standardized wrapper for valid/ready_r-style RAM_INTERFACE (v5b / v5b_fixed)
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity ram_interface_wrap is
  port (
    ap_clk              : in  std_logic;
    ap_rst_n            : in  std_logic;
    DDR                 : in  std_logic_vector(63 downto 0);
    tile_data           : in  std_logic_vector(1599 downto 0);
    tile_valid          : in  std_logic;
    tile_ready          : out std_logic;
    done                : out std_logic;

    m_axi_gmem_AWVALID  : out std_logic;
    m_axi_gmem_AWREADY  : in  std_logic;
    m_axi_gmem_AWADDR   : out std_logic_vector(63 downto 0);
    m_axi_gmem_AWID     : out std_logic_vector(0 downto 0);
    m_axi_gmem_AWLEN    : out std_logic_vector(7 downto 0);
    m_axi_gmem_AWSIZE   : out std_logic_vector(2 downto 0);
    m_axi_gmem_AWBURST  : out std_logic_vector(1 downto 0);

    m_axi_gmem_WVALID   : out std_logic;
    m_axi_gmem_WREADY   : in  std_logic;
    m_axi_gmem_WDATA    : out std_logic_vector(63 downto 0);
    m_axi_gmem_WSTRB    : out std_logic_vector(7 downto 0);
    m_axi_gmem_WLAST    : out std_logic;

    m_axi_gmem_ARVALID  : out std_logic;
    m_axi_gmem_BVALID   : in  std_logic;
    m_axi_gmem_BREADY   : out std_logic;
    m_axi_gmem_BRESP    : in  std_logic_vector(1 downto 0);
    m_axi_gmem_BID      : in  std_logic_vector(0 downto 0)
  );
end entity;

architecture rtl of ram_interface_wrap is
  signal done_v  : std_logic_vector(0 downto 0);
  signal valid_v : std_logic_vector(0 downto 0);
  signal ready_v : std_logic_vector(0 downto 0);
begin
  valid_v(0) <= tile_valid;

  u_ri : entity work.RAM_INTERFACE
    port map (
      ap_clk             => ap_clk,
      ap_rst_n           => ap_rst_n,
      m_axi_gmem_AWVALID => m_axi_gmem_AWVALID,
      m_axi_gmem_AWREADY => m_axi_gmem_AWREADY,
      m_axi_gmem_AWADDR  => m_axi_gmem_AWADDR,
      m_axi_gmem_AWID    => m_axi_gmem_AWID,
      m_axi_gmem_AWLEN   => m_axi_gmem_AWLEN,
      m_axi_gmem_AWSIZE  => m_axi_gmem_AWSIZE,
      m_axi_gmem_AWBURST => m_axi_gmem_AWBURST,
      m_axi_gmem_AWLOCK  => open,
      m_axi_gmem_AWCACHE => open,
      m_axi_gmem_AWPROT  => open,
      m_axi_gmem_AWQOS   => open,
      m_axi_gmem_AWREGION=> open,
      m_axi_gmem_AWUSER  => open,
      m_axi_gmem_WVALID  => m_axi_gmem_WVALID,
      m_axi_gmem_WREADY  => m_axi_gmem_WREADY,
      m_axi_gmem_WDATA   => m_axi_gmem_WDATA,
      m_axi_gmem_WSTRB   => m_axi_gmem_WSTRB,
      m_axi_gmem_WLAST   => m_axi_gmem_WLAST,
      m_axi_gmem_WID     => open,
      m_axi_gmem_WUSER   => open,
      m_axi_gmem_ARVALID => m_axi_gmem_ARVALID,
      m_axi_gmem_ARREADY => '1',
      m_axi_gmem_ARADDR  => open,
      m_axi_gmem_ARID    => open,
      m_axi_gmem_ARLEN   => open,
      m_axi_gmem_ARSIZE  => open,
      m_axi_gmem_ARBURST => open,
      m_axi_gmem_ARLOCK  => open,
      m_axi_gmem_ARCACHE => open,
      m_axi_gmem_ARPROT  => open,
      m_axi_gmem_ARQOS   => open,
      m_axi_gmem_ARREGION=> open,
      m_axi_gmem_ARUSER  => open,
      m_axi_gmem_RVALID  => '0',
      m_axi_gmem_RREADY  => open,
      m_axi_gmem_RDATA   => (others => '0'),
      m_axi_gmem_RLAST   => '0',
      m_axi_gmem_RID     => "0",
      m_axi_gmem_RUSER   => "0",
      m_axi_gmem_RRESP   => "00",
      m_axi_gmem_BVALID  => m_axi_gmem_BVALID,
      m_axi_gmem_BREADY  => m_axi_gmem_BREADY,
      m_axi_gmem_BRESP   => m_axi_gmem_BRESP,
      m_axi_gmem_BID     => m_axi_gmem_BID,
      m_axi_gmem_BUSER   => "0",
      DDR                => DDR,
      data               => tile_data,
      valid              => valid_v,
      ready_r            => ready_v,
      done               => done_v
    );

  tile_ready <= ready_v(0);
  done       <= done_v(0);
end architecture;
