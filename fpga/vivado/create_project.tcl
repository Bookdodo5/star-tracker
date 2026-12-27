# Creates build/vivado/star_tracker.xpr. Written for Vivado 2023.2.
#   cd fpga; vivado -mode batch -source vivado/create_project.tcl        (or: make project)
set root [file normalize [file join [file dirname [info script]] ..]]
create_project star_tracker [file join $root build vivado] -part xc7z010clg400-1 -force
set_property target_language Verilog [current_project]
add_files -norecurse [lsort [glob [file join $root rtl *.v]]]
add_files -fileset constrs_1 -norecurse [list [file join $root constraints pins.xdc] [file join $root constraints timing.xdc]]
set_property PROCESSING_ORDER LATE [get_files timing.xdc]

# ---------------------------------------------------------------- block design: only the PS side
create_bd_design system
set ps7 [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 ps7]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "0" Master "Disable" Slave "Disable"} $ps7
# AX7010: 512 MB DDR3 (2 x MT41J128M16, 32 bit), QSPI, ETH0, USB0, SD0, UART1 (same as the ax7010_camera project)
set_property -dict [list \
    CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ {33.333333} \
    CONFIG.PCW_APU_PERIPHERAL_FREQMHZ {666.666666} \
    CONFIG.PCW_PRESET_BANK0_VOLTAGE {LVCMOS 3.3V} \
    CONFIG.PCW_PRESET_BANK1_VOLTAGE {LVCMOS 1.8V} \
    CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE {DDR 3} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41J128M16 HA-125} \
    CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {32 Bit} \
    CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ {533.333333} \
    CONFIG.PCW_QSPI_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_QSPI_GRP_SINGLE_SS_ENABLE {1} \
    CONFIG.PCW_ENET0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_ENET0_ENET0_IO {MIO 16 .. 27} \
    CONFIG.PCW_ENET0_GRP_MDIO_ENABLE {1} \
    CONFIG.PCW_ENET0_GRP_MDIO_IO {MIO 52 .. 53} \
    CONFIG.PCW_USB0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_USB0_USB0_IO {MIO 28 .. 39} \
    CONFIG.PCW_USB0_RESET_ENABLE {1} \
    CONFIG.PCW_USB0_RESET_IO {MIO 46} \
    CONFIG.PCW_SD0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_SD0_SD0_IO {MIO 40 .. 45} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_UART1_UART1_IO {MIO 48 .. 49} \
    CONFIG.PCW_GPIO_MIO_GPIO_ENABLE {1} \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
    CONFIG.PCW_IRQ_F2P_INTR {1} \
] $ps7

set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst]
set pc  [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter axi_lite]
set_property -dict [list CONFIG.SI_PROTOCOL {AXI3} CONFIG.MI_PROTOCOL {AXI4LITE}] $pc
set axi [create_bd_intf_port -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M_AXI_LITE]
set_property -dict [list CONFIG.PROTOCOL {AXI4LITE} CONFIG.ADDR_WIDTH {32} CONFIG.DATA_WIDTH {32}] $axi
create_bd_port -dir O -type clk aclk
create_bd_port -dir O -from 0 -to 0 -type rst aresetn
create_bd_port -dir I -type intr irq
set_property CONFIG.SENSITIVITY LEVEL_HIGH [get_bd_ports irq]

connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi_lite/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi_lite/M_AXI] $axi
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins ps7/M_AXI_GP0_ACLK] [get_bd_pins axi_lite/aclk] \
    [get_bd_pins rst/slowest_sync_clk] [get_bd_ports aclk]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst/ext_reset_in]
connect_bd_net [get_bd_pins rst/interconnect_aresetn] [get_bd_pins axi_lite/aresetn]
connect_bd_net [get_bd_pins rst/peripheral_aresetn] [get_bd_ports aresetn]
connect_bd_net [get_bd_ports irq] [get_bd_pins ps7/IRQ_F2P]
set_property -dict [list CONFIG.ASSOCIATED_BUSIF {M_AXI_LITE} CONFIG.ASSOCIATED_RESET {aresetn}] [get_bd_ports aclk]
assign_bd_address -offset 0x43C00000 -range 4K -target_address_space [get_bd_addr_spaces ps7/Data] \
    [get_bd_addr_segs M_AXI_LITE/Reg] -force
validate_bd_design
save_bd_design

set bd [get_files system.bd]
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]
set_property top star_tracker_top [current_fileset]
update_compile_order -fileset sources_1
puts "created [file join $root build vivado star_tracker.xpr]"
