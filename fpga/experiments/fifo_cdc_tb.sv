// Pointer coding across the clock boundary. The FIFO under test is rtl/st_async_fifo.v; the Makefile derives from it
//   SKEW   (all runs)  a pointer bit that changed less than 1 ns before the sampling edge is caught old or new at random,
//                      each bit on its own: routing skew plus metastability that resolves either way
//   BINARY             the pointers cross as plain binary instead of Gray code
// A corrupted binary pointer does not lose words here: the flags only test for equality, the wrong value lasts one
// cycle and the word is really there. It would break any fill level or almost-full flag, so those values are counted.
// Counted words are written on the camera clock, with line gaps; the reader stalls at random.
`timescale 1ps/1ps
module fifo_cdc_tb;
    reg wclk = 0, rclk = 0, rst = 0;
    always #18747 wclk = ~wclk;                 // 26.67 MHz, slowly drifting against the 100 MHz clock
    always #5000 rclk = ~rclk;
    reg [8:0] wd = 0; reg wr = 0; wire full, valid; wire [8:0] rd_d; reg rd = 0;
    st_async_fifo #(.DW(9), .AW(`AW)) dut (.wclk(wclk), .wrst_n(rst), .wr(wr), .wdata(wd), .full(full),
        .rclk(rclk), .rrst_n(rst), .rd(rd), .valid(valid), .rdata(rd_d));
    integer sent = 0, got = 0, bad = 0, lost = 0, stall = 0; reg [8:0] want = 0;
    initial begin #100000 rst = 1; end
    always @(negedge wclk) if (rst) begin       // like the sensor: change on the falling edge
        if (wr) begin wd = wd + 1; sent = sent + 1; end
        wr = (sent < `N) && ($time / 37494 % 846 < 752);
    end
    always @(posedge wclk) if (wr & full) lost = lost + 1;
    always @(negedge rclk) rd = (stall == 0);
    always @(posedge rclk) begin
        if (stall != 0) stall = stall - 1; else if ($urandom % 200 == 0) stall = $urandom % 60;
        if (rst & rd & valid) begin
            if (rd_d !== want) bad = bad + 1;
            want = rd_d + 1; got = got + 1;     // resynchronise, so that one slip counts once
        end
    end
    initial begin
        wait (rst); wait (sent == `N); #5000000;
        $display("%-7s depth %5d: sent %0d, received %0d, sequence errors %0d, dropped on full %0d, pointer values that never existed %0d", `NAME, 1 << `AW, sent, got, bad, lost, dut.odd);
        $finish;
    end
endmodule
