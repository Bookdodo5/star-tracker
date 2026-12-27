# ALINX AX7010 (xc7z010clg400-1). MT9V034 module on J10, wired as in the ax7010_camera project.
#            signal                         ball        J10 pin
set_property PACKAGE_PIN W19 [get_ports {cam_d[0]}]    ;# 3
set_property PACKAGE_PIN W18 [get_ports {cam_d[1]}]    ;# 4
set_property PACKAGE_PIN R14 [get_ports {cam_d[2]}]    ;# 5
set_property PACKAGE_PIN P14 [get_ports {cam_d[3]}]    ;# 6
set_property PACKAGE_PIN Y17 [get_ports {cam_d[4]}]    ;# 7
set_property PACKAGE_PIN Y16 [get_ports {cam_d[5]}]    ;# 8
set_property PACKAGE_PIN W15 [get_ports {cam_d[6]}]    ;# 9
set_property PACKAGE_PIN V15 [get_ports {cam_d[7]}]    ;# 10
set_property PACKAGE_PIN Y14 [get_ports cam_vsync]     ;# 11 FRAME_VALID
set_property PACKAGE_PIN W14 [get_ports cam_href]      ;# 12 LINE_VALID
set_property PACKAGE_PIN P18 [get_ports cam_scl]       ;# 13
set_property PACKAGE_PIN N17 [get_ports cam_sda]       ;# 14
set_property PACKAGE_PIN U15 [get_ports cam_rst_n]     ;# 15 RESET, active low
set_property PACKAGE_PIN U14 [get_ports cam_pclk]      ;# 16 clock capable
set_property PACKAGE_PIN P16 [get_ports cam_exp]       ;# 17 EXPOSURE, driven low
set_property PACKAGE_PIN P15 [get_ports cam_stb]       ;# 18 STANDBY, driven low
# J10 pin 1 = GND, pin 39 = 3.3 V. The module has its own oscillator.
set_property IOSTANDARD LVCMOS33 [get_ports cam_*]
set_property PULLUP TRUE [get_ports {cam_scl cam_sda}]
set_property PULLDOWN TRUE [get_ports {cam_pclk cam_vsync cam_href}]
set_property DRIVE 4 [get_ports {cam_scl cam_sda cam_rst_n cam_exp cam_stb}]
set_property SLEW SLOW [get_ports {cam_scl cam_sda cam_rst_n cam_exp cam_stb}]

# PL LED1..LED4, active low
set_property PACKAGE_PIN M14 [get_ports {led[0]}]      ;# blinks with the frames
set_property PACKAGE_PIN M15 [get_ports {led[1]}]      ;# last frame had at least 8 stars
set_property PACKAGE_PIN K16 [get_ports {led[2]}]      ;# camera pixel clock present
set_property PACKAGE_PIN J16 [get_ports {led[3]}]      ;# label memory or pixel FIFO overflowed in the last frame
set_property IOSTANDARD LVCMOS33 [get_ports {led[*]}]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
