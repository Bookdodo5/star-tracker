# First stage boot loader for this XSA (it sets FCLK_CLK0 to 100 MHz).   xsct boot/make_fsbl.tcl   (or: make fsbl)
set root [file normalize [file join [file dirname [info script]] ..]]
set dir  [file join $root build fsbl]
file delete -force $dir
file mkdir $dir
hsi::open_hw_design [file join $root build star_tracker.xsa]
hsi::generate_app -os standalone -proc ps7_cortexa9_0 -app zynq_fsbl -sw fsbl -dir $dir -compile
file copy -force [file join $dir executable.elf] [file join $root build fsbl.elf]
puts "build/fsbl.elf"
