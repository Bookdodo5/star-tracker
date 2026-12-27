# Read after the PS7 constraints (create_project.tcl marks this file LATE): they define clk_fpga_0, 100 MHz.
create_clock -name cam_pclk -period 37.000 [get_ports cam_pclk]

# The sensor changes its outputs around the falling PIXCLK edge; the margins include the jumper wires.
set_input_delay -clock cam_pclk -clock_fall -max  6.0 [get_ports {cam_d[*] cam_vsync cam_href}]
set_input_delay -clock cam_pclk -clock_fall -min -4.0 [get_ports {cam_d[*] cam_vsync cam_href}]

# Every crossing goes through gray pointers, toggles or two-stage synchronisers. Bounding the delay (instead of
# ignoring the paths) keeps the skew between the bits of a gray pointer below one period of either clock.
set_max_delay -datapath_only -from [get_clocks clk_fpga_0] -to [get_clocks cam_pclk]   10.000
set_max_delay -datapath_only -from [get_clocks cam_pclk]   -to [get_clocks clk_fpga_0] 10.000

# static, slow (100 kHz) or asynchronous by design
set_false_path -to   [get_ports {led[*] cam_rst_n cam_exp cam_stb cam_scl cam_sda}]
set_false_path -from [get_ports {cam_scl cam_sda}]
