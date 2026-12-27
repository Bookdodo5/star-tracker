# Runs tb_top in xsim inside the project of vivado/create_project.tcl (make project), with the block design's own
# simulation models. Adds a simulation set "sim_top" to that project; sources_1 and sim_1 stay as they are.
#   vivado -mode batch -source sim_vivado/run.tcl -tclargs OUT_DIR FRAMES        (or: make -C sim_vivado)
set here [file normalize [file dirname [info script]]]
set root [file normalize [file join $here ..]]
set out    [file normalize [lindex $argv 0]]
set frames [expr {[llength $argv] > 1 ? [lindex $argv 1] : 2}]
set xpr [file join $root build vivado star_tracker.xpr]
if {![file exists $xpr]} { error "$xpr not found: run make project first" }
open_project $xpr

if {[get_filesets -quiet sim_top] eq ""} { create_fileset -simset sim_top }
set fs [get_filesets sim_top]
set old [get_files -quiet -of_objects $fs -filter {FILE_TYPE == SystemVerilog}]
if {[llength $old]} { remove_files -fileset sim_top $old }
add_files -fileset sim_top -norecurse [list [file join $here mt9v034_model.sv] [file join $here tb_top.sv]]
set_property source_set sources_1 $fs
set_property top tb_top $fs
set_property top_lib xil_defaultlib $fs
update_compile_order -fileset sim_top

# Vivado writes the compile and elaborate scripts for the block design's simulation models; xsim itself is started
# here, so the plusargs reach it and it runs until the test bench calls $finish.
file delete -force [file join $out xsim_result.txt]
launch_simulation -simset sim_top -mode behavioral -scripts_only
set dir [file join $root build vivado star_tracker.sim sim_top behav xsim]
cd $dir
foreach step {compile elaborate} {
    puts "---- $step"
    if {[catch {exec bash ./$step.sh >@ stdout 2>@ stderr} msg]} { error "$step failed, see $dir/$step.log" }
}
puts "---- simulate"
catch {exec xsim tb_top_behav -R -testplusarg dir=$out -testplusarg frames=$frames -log [file join $out xsim_simulate.log] >@ stdout 2>@ stderr}
set r [file join $out xsim_result.txt]
if {![file exists $r]} { error "the simulation did not finish (no $r)" }
set f [open $r]; lassign [split [string trim [read $f]]] checks failures; close $f
puts "XSIM RESULT: $checks checks, $failures failures"
if {$failures != 0} { error "xsim test failed" }
