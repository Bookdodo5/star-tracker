# Board model for xsdb. Runs vivado/program.tcl and vivado/regs.tcl unchanged in the real xsdb, with the commands that
# need a JTAG cable (connect, targets, rst, fpga, memmap, mrd, mwr, mask_write, configparams) replaced by a model of the board:
# the PS registers ps7_init.tcl writes and polls, and the PL registers of rtl/st_axil.v answering as the Vivado
# simulation did (its packet and pixel clock). Nothing here can reach a real board: those commands are deleted first.
#   xsdb xsdb_board.tcl ROOT program bare|linux
#   xsdb xsdb_board.tcl ROOT regs PACKET_FILE PIXCLK_KHZ
# ROOT is a copy of the fpga folder layout (vivado/, build/star_tracker.bit, build/star_tracker.xsa).
set root [file normalize [lindex $argv 0]]
set what [lindex $argv 1]
set label "$what [lindex $argv 2]"
foreach c {connect targets rst fpga memmap mrd mwr mask_write configparams} { catch {rename ::$c {}} }

set ::log {}; set ::target none; set ::mem [dict create]; set ::gt 0
set ::checks 0; set ::fails 0
proc check {cond what} { incr ::checks; if {![uplevel 1 [list expr $cond]]} { incr ::fails; puts "FAIL $what" } }
proc hw {line} { lappend ::log $line }
proc plain {arglist} { set r {}; foreach a $arglist { if {![string match -* $a]} { lappend r $a } }; return $r }

# ---------------------------------------------------------------- JTAG commands
proc connect {args} { hw connect; return tcfchan#0 }
proc targets {args} {
    set i [lsearch -exact $args -filter]
    if {$i >= 0 && [regexp {=~\s*"([^"]+)"} [lindex $args [expr {$i + 1}]] -> pat]} { set ::target $pat; hw "target $pat" }
    return ""
}
proc rst {args} { hw "rst $args on $::target" }
proc fpga {args} {
    set f [lindex $args end]
    hw "fpga [file tail $f] on $::target"
    check [file exists $f] "fpga -file $f: no such file"
    check [string match -nocase "xc7z*" $::target] "fpga must run on the xc7z target, not $::target"
}
proc memmap {args} { hw "memmap $args" }
proc configparams {args} { return [expr {[llength $args] == 1 ? 0 : ""}] }
proc mwr {args} {
    lassign [plain $args] a v
    set a [expr {$a & 0xFFFFFFFF}]; set v [expr {$v & 0xFFFFFFFF}]
    check [string match "ARM*" $::target] [format "mwr 0x%08X on target %s (memory needs the ARM core)" $a $::target]
    hw [format "mwr %08X %08X" $a $v]
    reg_write $a $v
}
proc mask_write {a mask v} {                                    ;# an xsdb built-in that ps7_init.tcl relies on
    set a [expr {$a & 0xFFFFFFFF}]
    mwr -force $a [expr {([reg_read $a] & ~$mask | $v & $mask) & 0xFFFFFFFF}]
}
proc mrd {args} {
    lassign [plain $args] a
    set a [expr {$a & 0xFFFFFFFF}]
    return [format "%08X:   %08X\n" $a [reg_read $a]]          ;# the format of the real mrd
}

# ---------------------------------------------------------------- PS registers
proc reg_read {a} {
    set a [expr {$a & 0xFFFFFFFF}]
    if {$a >= 0x43C00000 && $a < 0x43C01000} { return [pl_read [expr {$a - 0x43C00000}]] }
    # PLL_STATUS: all three PLLs locked; DDRIOB DCI done; DDRC in normal mode; PS version 3.x;
    # the global timer, counting fast so that mask_delay ends. (No comments inside a switch body: they become cases.)
    switch -- [format 0x%08X $a] {
        0xF800010C { return 0x7 }
        0xF8000B74 { return 0x2000 }
        0xF8006054 { return 0x1 }
        0xF8007080 { return 0x20000000 }
        0xF8F00200 { incr ::gt 1000000; return $::gt }
    }
    return [expr {[dict exists $::mem $a] ? [dict get $::mem $a] : 0}]
}
proc reg_write {a v} {
    set a [expr {$a & 0xFFFFFFFF}]
    if {$a >= 0x43C00000 && $a < 0x43C01000} { pl_write [expr {$a - 0x43C00000}] $v; return }
    if {$a == 0xF8F00200} { set ::gt 0 }
    dict set ::mem $a $v
}

# ---------------------------------------------------------------- PL registers (rtl/st_axil.v)
set ::ctrl 0; set ::status 0; set ::i2c 0; set ::cam [dict create 0 0x1324]; set ::packet {}; set ::pixclk 0
proc pl_read {off} {
    set running [expr {$::ctrl & 1}]
    if {$off >= 0x100 && $off < 0x200} { return [expr {$running ? [lindex $::packet [expr {($off - 0x100) / 4}]] : 0}] }
    switch -- [format 0x%03X $off] {
        0x000 { return 0x5354524B }
        0x004 { return [expr {480 << 16 | 752}] }
        0x008 { return $::ctrl }
        0x00C { return $::status }
        0x028 { return [expr {$running ? 2 : 0}] }
        0x030 { return $::i2c }
        0x034 { return $::pixclk }
        0x038 { return [expr {$running ? (480 << 16 | 752) : 0}] }
    }
    return 0
}
proc pl_write {off v} {
    switch -- [format 0x%03X $off] {
        0x008 { set ::ctrl $v }
        0x00C { set ::status [expr {$::status & ~$v}] }
        0x030 {
            set dev [expr {$v >> 24 & 0x7F}]; set reg [expr {$v >> 16 & 0xFF}]
            set ack [expr {$dev == 0x58 && ($::ctrl & 8)}]     ;# the sensor answers only out of reset
            set ::status [expr {$ack ? $::status & ~8 : $::status | 8}]
            if {$ack && ($v >> 31)} { set ::i2c [expr {[dict exists $::cam $reg] ? [dict get $::cam $reg] : 0}] }
            if {$ack && !($v >> 31) && $reg != 0} { dict set ::cam $reg [expr {$v & 0xFFFF}] }
        }
    }
}

# ---------------------------------------------------------------- runs
rename puts _puts
set ::out {}
proc puts {args} { lappend ::out [lindex $args end]; _puts {*}$args }
proc first {pattern} { return [lsearch -glob $::log $pattern] }
proc writes {} { return [lsearch -all -glob $::log "mwr *"] }

if {$what eq "program"} {
    set mode [lindex $argv 2]
    set argv [list $mode]
    if {[catch {source [file join $root vivado program.tcl]} msg]} { check 0 "program.tcl $mode: $msg" }
    _puts "hardware commands: [join [lsearch -all -inline -not -glob $::log {mwr *}] {; }] ([llength [writes]] memory writes)"
    check {[first "fpga star_tracker.bit on xc7z*"] >= 0} "no fpga -file on the xc7z target"
    check {[lsearch -exact $::out "PL loaded"] >= 0} "program.tcl did not reach the end"
    if {$mode eq "bare"} {
        set w [writes]
        check {[first "rst -system on APU*"] >= 0} "no rst -system on the APU"
        check {[llength $w] > 100} "ps7_init wrote only [llength $w] registers"
        check {[first "rst -system*"] < [lindex $w 0] && [lindex $w 0] < [first "fpga *"]} "order: rst -system, ps7_init, fpga"
        check {[first "mwr F8000900 *"] > [first "fpga *"]} "ps7_post_config (level shifters) must follow the bitstream"
        # FCLK_CLK0 from what ps7_init wrote: source PLL (FDIV x 33.333 MHz) / DIVISOR0 / DIVISOR1
        set c [reg_read 0xF8000170]
        set pll [lindex {0xF8000108 0xF8000108 0xF8000100 0xF8000104} [expr {$c >> 4 & 3}]]
        set div [expr {($c >> 8 & 0x3F) * ($c >> 20 & 0x3F)}]
        set mhz [expr {$div ? 33.333333 * ([reg_read $pll] >> 12 & 0x7F) / $div : 0.0}]
        _puts [format "ps7_init: FCLK_CLK0 = %.3f MHz, level shifters 0x%X, FPGA_RST_CTRL 0x%X" $mhz [reg_read 0xF8000900] [reg_read 0xF8000240]]
        check {abs($mhz - 100) < 0.5} [format "FCLK_CLK0 is %.3f MHz after ps7_init, not 100" $mhz]
        check {([reg_read 0xF8000900] & 0xF) == 0xF} "PS-PL level shifters not enabled"
        check {[reg_read 0xF8000240] == 0} "PL resets still asserted"
    } else {
        check {[first "rst *"] < 0} "linux mode must not reset the system"
        check {[llength [writes]] == 0} "linux mode must not write PS registers (ps7_init on a running Linux crashes it)"
    }
} elseif {$what eq "regs"} {
    set f [open [lindex $argv 2]]; set ::packet [string trim [read $f]]; close $f
    set words {}; foreach w $::packet { lappend words [expr {"0x$w"}] }; set ::packet $words      ;# Tcl 8.5: no lmap
    set ::pixclk [lindex $argv 3]
    if {[catch {
        source [file join $root vivado regs.tcl]
        st_check
        st_run
    } msg]} { check 0 "regs.tcl: $msg" }
    set w0 [lindex $::packet 0]; set w2 [lindex $::packet 2]
    check {[first "memmap -addr 0x43C00000*"] >= 0} "regs.tcl did not map the PL window"
    check {[lsearch -exact $::out "id 0x5354524B ok"] >= 0} "st_check: id line"
    check {[llength [lsearch -all -glob $::out "I2C * answers*"]] == 1} "st_check: exactly one I2C device must answer"
    check {[lsearch -exact $::out "I2C 0x58 answers, chip id 0x1324 = MT9V034"] >= 0} "st_check: camera line"
    check {[lsearch -glob $::out "pixel clock $::pixclk kHz*"] >= 0} "st_check: pixel clock line"
    check {[lsearch -glob $::out "frame 752 x 480 *"] >= 0} "st_run: frame size line"
    set want [format "packet header 0x%08X (expect 0xA57Axxxx), stars %d, tetrads %d" $w0 [expr {$w2 & 0x1F}] [expr {$w2 >> 8 & 0xF}]]
    check {[lsearch -exact $::out $want] >= 0} "st_run: expected \"$want\""
}
_puts "XSDB $label: $::checks checks, $::fails failures"
exit [expr {$::fails ? 1 : 0}]
