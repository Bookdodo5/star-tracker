# Register access over JTAG, for the first power-up without Linux.
#   xsdb% source vivado/program.tcl ...   is a separate step; then:
#   xsdb -interactive vivado/regs.tcl
#   xsdb% st_check        id, camera on I2C, pixel clock
#   xsdb% st_run          starts the sensor with its power-up settings and prints the frame counter and a packet summary
set ST_BASE 0x43C00000
proc st_rd {offset} { global ST_BASE; return [expr {"0x[string trim [lindex [split [mrd -force [expr {$ST_BASE + $offset}]] :] 1]]" & 0xFFFFFFFF}] }
proc st_wr {offset value} { global ST_BASE; mwr -force [expr {$ST_BASE + $offset}] $value }
proc st_connect {} {
    connect
    targets -set -nocase -filter {name =~ "ARM*#0"}
    catch {memmap -addr 0x43C00000 -size 0x1000 -flags 3}
}
proc st_i2c_read {dev reg} {
    st_wr 0x30 [expr {0x80000000 | $dev << 24 | $reg << 16}]
    after 5
    if {[st_rd 0x0C] & 8} { return -1 }
    return [st_rd 0x30]
}
proc st_check {} {
    set id [st_rd 0]
    puts [format "id 0x%08X %s" $id [expr {$id == 0x5354524B ? "ok" : "WRONG: is the bitstream loaded?"}]]
    st_wr 0x08 0
    after 2
    st_wr 0x08 8          ;# release the camera reset
    after 10
    set found 0
    foreach dev {0x48 0x4C 0x58 0x5C} {
        set v [st_i2c_read $dev 0]
        if {$v >= 0} { puts [format "I2C 0x%02X answers, chip id 0x%04X %s" $dev $v [expr {$v == 0x1324 ? "= MT9V034" : "?"}]]; set found 1 }
    }
    if {!$found} { puts "no camera on I2C: check SCL (J10 13), SDA (14), RESET (15), 3.3 V and GND" }
    puts "pixel clock [st_rd 0x34] kHz (expect about 26667)"
}
proc st_run {} {
    st_wr 0x08 9
    after 500
    set dim [st_rd 0x38]
    puts "frame [expr {$dim & 0x7FF}] x [expr {$dim >> 16 & 0x7FF}] (expect 752 x 480), packets [st_rd 0x28]"
    set w0 [st_rd 0x100]; set w2 [st_rd 0x108]
    puts [format "packet header 0x%08X (expect 0xA57Axxxx), stars %d, tetrads %d" $w0 [expr {$w2 & 0x1F}] [expr {$w2 >> 8 & 0xF}]]
}
st_connect
puts "ready: st_check, st_run, st_rd OFFSET, st_wr OFFSET VALUE"
