# Loads the PL over JTAG.
#   xsdb vivado/program.tcl linux     Linux is running on the board: only the PL is replaced. Stop every program that
#                                     uses the PL first, then start star_tracker_ps with --set-fclk.
#   xsdb vivado/program.tcl bare      no Linux (boot mode JTAG, or an empty card): also runs ps7_init. Then use regs.tcl.
# ps7_init on a running Linux crashes it, so the mode must be given.
set root [file normalize [file join [file dirname [info script]] ..]]
set mode [lindex $argv 0]
if {$mode ne "linux" && $mode ne "bare"} { error "usage: xsdb vivado/program.tcl linux|bare" }
set bit [file join $root build star_tracker.bit]
if {![file exists $bit]} { error "$bit not found: run make bit" }
connect
if {$mode eq "bare"} {
    set dir [file join $root build xsa]
    file mkdir $dir
    exec unzip -o -q [file join $root build star_tracker.xsa] ps7_init.tcl -d $dir
    source [file join $dir ps7_init.tcl]
    targets -set -nocase -filter {name =~ "APU*"}
    rst -system
    after 500
    targets -set -nocase -filter {name =~ "ARM*#0"}
    ps7_init
}
targets -set -nocase -filter {name =~ "xc7z*"}
fpga -file $bit
if {$mode eq "bare"} {
    targets -set -nocase -filter {name =~ "ARM*#0"}
    ps7_post_config
}
puts "PL loaded"
