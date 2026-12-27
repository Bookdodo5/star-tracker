# Synthesis, implementation, bitstream and XSA. Fails when timing is not met.
#   cd fpga; vivado -mode batch -source vivado/build.tcl [-tclargs JOBS]     (or: make bit)
# Results: build/star_tracker.bit, build/star_tracker.xsa, build/reports/*.rpt
set root [file normalize [file join [file dirname [info script]] ..]]
set jobs [expr {[llength $argv] > 0 ? [lindex $argv 0] : 3}]
set rpt  [file join $root build reports]
file mkdir $rpt
open_project [file join $root build vivado star_tracker.xpr]
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
reset_run synth_1
launch_runs synth_1 -jobs $jobs
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { error "synthesis failed, see build/vivado/star_tracker.runs/synth_1/runme.log" }
launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation failed, see build/vivado/star_tracker.runs/impl_1/runme.log" }

open_run impl_1
report_timing_summary -file [file join $rpt timing.rpt]
report_utilization    -file [file join $rpt utilization.rpt]
report_cdc            -file [file join $rpt cdc.rpt]
report_methodology    -file [file join $rpt methodology.rpt]
report_drc            -file [file join $rpt drc.rpt]
set wns [get_property SLACK [get_timing_paths -delay_type max]]
set whs [get_property SLACK [get_timing_paths -delay_type min]]
puts "TIMING: WNS=$wns WHS=$whs"
if {$wns < 0 || $whs < 0} { error "timing not met, no files exported; see build/reports/timing.rpt" }
file copy -force [file join $root build vivado star_tracker.runs impl_1 star_tracker_top.bit] [file join $root build star_tracker.bit]
write_hw_platform -fixed -include_bit -force -file [file join $root build star_tracker.xsa]
puts "BUILD OK: build/star_tracker.bit build/star_tracker.xsa"
