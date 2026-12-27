// The I2C master against the sensor model on wires with slow rising edges and noise spikes, old and new version.
// Every trial writes a random value to R0x0B, reads it back and compares.
//   +rise=NS   time from releasing a line until it reads high     +spike=NS  width of spikes on the FPGA's inputs (0: none)
`timescale 1ns/1ps
module i2c_tb;
    integer rise = 165, spike = 0, trials = 60, good = 0, i;
    reg clk = 0, rst = 0; always #5 clk = ~clk;
    reg start = 0, rdn = 0; reg [15:0] wdata = 0; wire busy, nack, scl_low, sda_low; wire [15:0] rdata;
    wire cam_sda_w; pullup (cam_sda_w);
    wire cam_scl_w; pullup (cam_scl_w);
    // the bus: low at once, high only after `rise`
    reg scl = 1, sda = 1;
    wire scl_drv = ~scl_low, sda_drv = ~sda_low & ~cam.sda_low;
    always @(scl_drv) if (!scl_drv) scl = 0; else begin : r1 fork begin #(rise); if (scl_drv) scl = 1; end join_none end
    always @(sda_drv) if (!sda_drv) sda = 0; else begin : r2 fork begin #(rise); if (sda_drv) sda = 1; end join_none end
    assign cam_scl_w = scl ? 1'bz : 1'b0;
    assign (strong0, strong1) cam_sda_w = sda;
    reg nc = 0, nd = 0;
    initial begin
        void'($value$plusargs("spike=%d", spike));
        if (spike > 0) forever begin
            #(200 + $urandom % 2000); if ($urandom & 1) nc = 1; else nd = 1;
            #(spike); nc = 0; nd = 0;
        end
    end
    mt9v034_model cam (.pclk(1'b0), .rst_n(1'b1), .d(), .fv(), .lv(), .scl(cam_scl_w), .sda(cam_sda_w));
    `DUT #(.QDIV(`QDIV)) dut (.clk(clk), .rst_n(rst), .start(start), .rd(rdn), .dev(7'h58), .regad(8'h0B), .wdata(wdata),
        .busy(busy), .nack(nack), .rdata(rdata), .scl_low(scl_low), .sda_low(sda_low),
`ifdef NEW
        .scl_i(scl ^ nc),
`endif
        .sda_i(sda ^ nd));
    task xfer(input r); begin
        @(negedge clk); rdn = r; start = 1; @(negedge clk); start = 0; wait (!busy); #3000;
    end endtask
    realtime t0; real us = 0; reg ok;
    reg [1023:0] vcd;
    initial begin
        if ($value$plusargs("vcd=%s", vcd)) begin $dumpfile(vcd); $dumpvars(1, i2c_tb); trials = 1; end
        void'($value$plusargs("rise=%d", rise));
        #100 rst = 1; #5000;
        for (i = 0; i < trials; i = i + 1) begin
            wdata = $urandom; t0 = $realtime;
            xfer(0); ok = !nack; xfer(1); ok = ok && !nack && rdata === wdata;
            us = us + ($realtime - t0 - 6000) / 1000; good = good + ok;
        end
        $display("%s rise %4d ns spikes %3d ns: %2d/%0d correct, write + read back %.0f us", `NAME, rise, spike, good, trials, us / trials);
        $finish;
    end
endmodule
