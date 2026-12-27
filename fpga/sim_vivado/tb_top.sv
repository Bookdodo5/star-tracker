// Vivado simulation of the whole board design: star_tracker_top with the real block design "system"
// (processing_system7 as Xilinx's Zynq-7000 VIP, axi_protocol_converter, proc_sys_reset), the IBUF/BUFG/IOBUF cells
// of the top and an MT9V034 model on the J10 pins. ../sim (Verilator) covers st_core alone; this covers what lies
// around it: the address map 0x43C00000, FCLK_CLK0 = 100 MHz, the reset, AXI3 -> AXI4-Lite, IRQ_F2P, the open-drain
// I2C pins, the camera clock buffer and the LED polarity.
//
// The PS side replays vivado/regs.tcl (st_check, then st_run) through the VIP's GP0 master, then reads packets as
// StarTracker::poll_packet() does. The packets go to DIR/packet_N.txt for frame_tool check (stars against
// extract_centroids(), attitude against the rendered truth).
//   plusargs: +dir=DIR (frame.mem in, packet_N.txt and xsim_result.txt out)   +frames=N (packets to collect, default 2)
`timescale 1ns / 1ps
`define PS tb_top.dut.u_ps.system_i.ps7.inst
module tb_top;
    localparam int W = 752, H = 480, HBLANK = 94, VBLANK = 45;
    localparam real PCLK_NS = 37.5;                                   // 26.67 MHz, the module's oscillator
    localparam [31:0] BASE = 32'h43C0_0000;
    localparam [11:0] ID = 12'h000, GEOM = 12'h004, CTRL = 12'h008, STATUS = 12'h00C, THRESH = 12'h010, AREA = 12'h014,
                      LOCK = 12'h024, FRAMES = 12'h028, DROPPED = 12'h02C, I2C = 12'h030, PIXCLK = 12'h034,
                      CAMDIM = 12'h038, PACKET = 12'h100;

    localparam logic [7:0] DEVS [4] = '{8'h48, 8'h4C, 8'h58, 8'h5C};   // the addresses regs.tcl tries
    string dir;
    int frames, checks = 0, failures = 0;

    task automatic check(input bit ok, input string what);
        ++checks;
        if (!ok) begin ++failures; $display("[%0t] FAIL %s", $time, what); end
    endtask

    // ---------------------------------------------------------------- board
    reg ps_clk = 1'b0, ps_por_n = 1'b0;
    always #15.0 ps_clk = ~ps_clk;                                    // 33.333 MHz PS_CLK
    wire FIXED_IO_ps_clk = ps_clk, FIXED_IO_ps_porb = ps_por_n, FIXED_IO_ps_srstb = ps_por_n;

    reg cam_pclk = 1'b0;
    initial begin #3; forever #(PCLK_NS / 2) cam_pclk = ~cam_pclk; end
    wire [7:0] cam_d;
    wire       cam_vsync, cam_href, cam_rst_n, cam_exp, cam_stb;
    wire [3:0] led;
    tri1       cam_scl, cam_sda;                                      // pull-ups of the camera module

    star_tracker_top dut (
        .DDR_addr(), .DDR_ba(), .DDR_cas_n(), .DDR_ck_n(), .DDR_ck_p(), .DDR_cke(), .DDR_cs_n(), .DDR_dm(), .DDR_dq(),
        .DDR_dqs_n(), .DDR_dqs_p(), .DDR_odt(), .DDR_ras_n(), .DDR_reset_n(), .DDR_we_n(),
        .FIXED_IO_ddr_vrn(), .FIXED_IO_ddr_vrp(), .FIXED_IO_mio(),
        .FIXED_IO_ps_clk(FIXED_IO_ps_clk), .FIXED_IO_ps_porb(FIXED_IO_ps_porb), .FIXED_IO_ps_srstb(FIXED_IO_ps_srstb),
        .cam_pclk(cam_pclk), .cam_d(cam_d), .cam_vsync(cam_vsync), .cam_href(cam_href), .cam_scl(cam_scl),
        .cam_sda(cam_sda), .cam_rst_n(cam_rst_n), .cam_exp(cam_exp), .cam_stb(cam_stb), .led(led));

    mt9v034_model #(.W(W), .H(H), .HBLANK(HBLANK), .VBLANK(VBLANK)) cam (
        .pclk(cam_pclk), .rst_n(cam_rst_n), .d(cam_d), .fv(cam_vsync), .lv(cam_href), .scl(cam_scl), .sda(cam_sda));

    // ---------------------------------------------------------------- PS accesses through the VIP (GP0)
    task automatic rd(input [11:0] off, output [31:0] v);
        reg [2047:0] data; reg [1:0] resp;
        `PS.read_data(BASE + off, 4, data, resp);
        v = data[31:0];
        check(resp == 2'b00, $sformatf("read 0x%03X: response %0d", off, resp));
    endtask
    task automatic wr(input [11:0] off, input [31:0] v);
        reg [1:0] resp;
        `PS.write_data(BASE + off, 4, {2016'd0, v}, resp);
        check(resp == 2'b00, $sformatf("write 0x%03X: response %0d", off, resp));
    endtask

    // st_i2c_read / StarTracker::i2c(): start, wait for the busy flag to drop, look at the acknowledge
    task automatic i2c(input [31:0] cmd, output bit nack, output [15:0] data);
        reg [31:0] s, v;
        wr(I2C, cmd);
        #1000;
        for (int i = 0; i < 200; ++i) begin rd(STATUS, s); if (!s[2]) break; #20000; end
        check(!s[2], $sformatf("I2C command 0x%08X still busy", cmd));
        nack = s[3];
        rd(I2C, v);
        data = v[15:0];
    endtask

    // ---------------------------------------------------------------- watchdog
    initial begin
        #400_000_000;                                                  // 400 ms of simulated time
        $display("FAIL watchdog: the test did not finish");
        ++failures;
        finish();
    end

    task automatic finish();
        int f;
        f = $fopen({dir, "/xsim_result.txt"}, "w");
        $fdisplay(f, "%0d %0d", checks, failures);
        $fclose(f);
        $display("XSIM: %0d checks, %0d failures: %s", checks, failures, failures ? "FAIL" : "PASS");
        $finish;
    endtask

    // ---------------------------------------------------------------- test
    initial begin
        reg [31:0] v, s, words [64], sum, t_us [$], fr [$];
        reg [15:0] data;
        reg [15:0] irqs;
        reg [2047:0] burst; reg [1:0] resp;
        bit nack, timeout;
        realtime t0, period;
        int f;

        if (!$value$plusargs("dir=%s", dir)) dir = ".";
        if (!$value$plusargs("frames=%d", frames)) frames = 2;
        `PS.set_debug_level_info(0);
        `PS.set_stop_on_error(1);

        // power-on reset, then the PL resets as the FSBL / Linux leave them
        repeat (20) @(posedge ps_clk);
        ps_por_n = 1'b1;
        `PS.fpga_soft_reset(32'h1);
        repeat (40) @(posedge ps_clk);
        `PS.fpga_soft_reset(32'h0);
        wait (dut.aresetn === 1'b1);
        $display("[%0t] PL out of reset", $time);

        // FCLK_CLK0: CLK_MHZ, the I2C divider, the microsecond timer and ps/board_check.cpp assume 100 MHz
        @(posedge dut.aclk); t0 = $realtime;
        repeat (1000) @(posedge dut.aclk);
        period = ($realtime - t0) / 1000;
        $display("FCLK_CLK0 period %.4f ns (%.3f MHz)", period, 1000.0 / period);
        check(period > 9.99 && period < 10.01, $sformatf("FCLK_CLK0 is %.3f MHz, not 100", 1000.0 / period));
        check(cam_exp === 1'b0 && cam_stb === 1'b0, "EXPOSURE and STANDBY must be driven low");
        check(cam_rst_n === 1'b0, "the camera must stay in reset until CTRL[3]");
        check(led[3] === 1'b1 && led[1] === 1'b1, "LED 2 and 4 must be off (active low) after reset");

        // ---- st_check
        rd(ID, v);
        $display("id 0x%08X", v);
        check(v == 32'h5354524B, $sformatf("ID at 0x%08X is 0x%08X: address map or protocol converter", BASE, v));
        rd(GEOM, v);
        check(v == {16'(H), 16'(W)}, $sformatf("GEOM 0x%08X", v));
        wr(THRESH, 32'h33); rd(THRESH, v);
        check(v[7:0] == 8'h33, $sformatf("THRESH reads back 0x%02X after writing 0x33", v[7:0]));
        wr(THRESH, 20);
        wr(AREA, 500 << 16 | 4);
        wr(CTRL, 0);
        #2000;
        check(cam_rst_n === 1'b0, "cam_rst_n with CTRL = 0");
        wr(CTRL, 8);                                                   // release the camera reset
        #100;
        check(cam_rst_n === 1'b1, "cam_rst_n with CTRL = 8");
        #100_000;
        for (int k = 0; k < 4; ++k) begin
            automatic logic [7:0] dev = DEVS[k];
            i2c(32'h8000_0000 | dev << 24, nack, data);
            if (!nack) $display("I2C 0x%02X answers, chip id 0x%04X", dev, data);
            check(nack == (dev != 8'h58), $sformatf("I2C device 0x%02X: acknowledge %0d", dev, !nack));
            if (dev == 8'h58) check(data == 16'h1324, $sformatf("chip id 0x%04X, expected 0x1324 (MT9V034)", data));
        end
        i2c(32'h58_0B_01E0, nack, data);                               // a register write, as cam_write() does
        check(!nack, "I2C write not acknowledged");
        i2c(32'h8000_0000 | 32'h58_0B_0000, nack, data);
        check(!nack && data == 16'h01E0, $sformatf("I2C register 0x0B reads back 0x%04X, wrote 0x01E0", data));
        check(cam.regs[8'h0B] == 16'h01E0, "the sensor model did not receive the write");
        #2_000_000;                                                    // counted over whole milliseconds; the PS waits 7.5 ms
        rd(PIXCLK, v);
        $display("pixel clock %0d kHz (expect about 26667)", v);
        check(v > 26600 && v < 26730, $sformatf("PIXCLK %0d kHz", v));
        check(led[2] === 1'b0, "LED 3 (pixel clock present) must be on");

        // ---- st_run, with the interrupt enabled as the PS program would use it
        wr(STATUS, 3);
        wr(CTRL, 32'h0D);                                              // run, interrupt enable, camera on
        for (int k = 0; k < frames; ++k) begin
            timeout = 0;
            fork
                `PS.wait_interrupt(0, irqs);
                begin #60_000_000; timeout = 1; end
            join_any
            disable fork;
            check(!timeout, $sformatf("no interrupt for packet %0d within 60 ms", k));
            if (timeout) break;
            rd(STATUS, s);
            check(s[0], "STATUS[0] (new packet) not set with the interrupt");
            check(!s[1], "pixel FIFO overflow");
            wr(STATUS, 1);                                             // clear first, as poll_packet() does
            repeat (4) @(posedge dut.aclk);
            `PS.read_interrupt(irqs);
            check(irqs[0] === 1'b0, "IRQ_F2P[0] still high after clearing STATUS[0]");
            wr(LOCK, 1);
            for (int i = 0; i < 64; ++i) rd(PACKET + 4 * i, words[i]);
            // the same words in one 64-byte AXI3 burst: the protocol converter must split it into single beats
            `PS.read_data(BASE + PACKET, 64, burst, resp);
            check(resp == 2'b00, "burst read response");
            for (int i = 0; i < 16; ++i)
                check(burst[32 * i +: 32] == words[i], $sformatf("burst word %0d 0x%08X, single read 0x%08X", i, burst[32 * i +: 32], words[i]));
            wr(LOCK, 0);
            sum = 0;
            for (int i = 0; i < 64; ++i) if (i != 3) sum += words[i];
            check(words[0][31:16] == 16'hA57A, $sformatf("packet header 0x%08X", words[0]));
            check(sum == words[3], "packet checksum");
            $display("[%0t] packet %0d: header 0x%08X, time %0d us, stars %0d, tetrads %0d, components %0d", $time, k,
                     words[0], words[1], words[2][4:0], words[2][11:8], words[2][31:16]);
            t_us.push_back(words[1]); fr.push_back(words[0][15:0]);
            f = $fopen($sformatf("%s/packet_%0d.txt", dir, k), "w");
            for (int i = 0; i < 64; ++i) $fdisplay(f, "%08x", words[i]);
            $fclose(f);
            repeat (4) @(posedge dut.aclk);
            check(led[1] === (words[2][4:0] >= 8 ? 1'b0 : 1'b1), "LED 2 does not follow the star count");
            check(led[3] === 1'b1, "LED 4 (overflow) is on");
            // LED 1 is bit 4 of the frame number (st_core.v): it changes every 16 frames, active low
            check(led[0] === ~words[0][4], $sformatf("LED 1 is %b with frame number %0d", led[0], words[0][15:0]));
        end

        rd(CAMDIM, v);
        $display("frame %0d x %0d (expect %0d x %0d)", v[10:0], v[26:16], W, H);
        check(v[10:0] == W && v[26:16] == H, $sformatf("CAMDIM 0x%08X", v));
        rd(FRAMES, v);
        check(v >= frames, $sformatf("FRAMES %0d", v));
        rd(DROPPED, v);
        check(v == 0, $sformatf("DROPPED %0d", v));
        if (t_us.size() >= 2) begin
            // one frame period of the sensor, measured by the PL's microsecond timer (counts FCLK_CLK0 cycles)
            automatic real want = (W + HBLANK) * (H + VBLANK) * PCLK_NS / 1000.0;
            for (int k = 1; k < t_us.size(); ++k) begin
                automatic real dt = real'(t_us[k] - t_us[k - 1]) - want;
                check(16'(fr[k] - fr[k - 1]) == 1, $sformatf("frame numbers %0d then %0d", fr[k - 1], fr[k]));
                check(dt <= 2.0 && dt >= -2.0,
                      $sformatf("frames %0d us apart, sensor period %.1f us", t_us[k] - t_us[k - 1], want));
            end
            $display("frame period %0d us by the PL timer, %.1f us by the sensor timing", t_us[1] - t_us[0], want);
        end
        wr(CTRL, 0);
        finish();
    end
endmodule
