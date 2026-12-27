// MT9V034 on J10, as seen at the board pins. A port of the sensor model in ../sim/sim_core.h:
// the same row and frame timing (power-up blanking 94 x 45), outputs changing on the falling PIXCLK edge, 0xEE on D
// during blanking, and the same I2C slave (address 0x58, 8-bit register address, 16-bit data, R0x00 = 0x1324).
// Unlike sim_core.h it runs on the real open-drain wires (pull-ups in tb_top.sv), not on scl_low / sda_low.
// The picture comes from +dir=DIR: DIR/frame.mem, written by frame_tool gen.
`timescale 1ns / 1ps
module mt9v034_model #(
    parameter int W = 752,
    parameter int H = 480,
    parameter int HBLANK = 94,
    parameter int VBLANK = 45,
    parameter logic [6:0] DEV = 7'h58
) (
    input  wire       pclk,
    input  wire       rst_n,        // RESET_BAR from the PL
    output reg  [7:0] d   = 8'hEE,
    output reg        fv  = 1'b0,   // FRAME_VALID -> cam_vsync
    output reg        lv  = 1'b0,   // LINE_VALID  -> cam_href
    inout  wire       scl,
    inout  wire       sda
);
    logic [7:0]  img [W * H];
    logic [15:0] regs [256];
    int frames = 0, i2c_writes = 0;

    initial begin
        string dir;
        if (!$value$plusargs("dir=%s", dir)) dir = ".";
        foreach (img[i]) img[i] = 8'h00;
        $readmemh({dir, "/frame.mem"}, img);
        foreach (regs[i]) regs[i] = 16'h0000;
        regs[8'h00] = 16'h1324;
    end

    // ---------------------------------------------------------------- parallel output
    int cx = 0, cy = -1;
    always @(negedge pclk) begin
        int x;
        logic [15:0] tp;
        fv <= 1'b0; lv <= 1'b0; d <= 8'hEE;
        if (rst_n !== 1'b1) begin
            cx = 0; cy = -1;
        end else if (cy < 0) begin                       // vertical blanking
            if (++cx >= (W + HBLANK) * VBLANK) begin cx = 0; cy = 0; end
        end else begin
            fv <= 1'b1;
            x = cx - (HBLANK - 23);                      // 23 clocks from the last pixel to the end of the row period
            if (x >= 0 && x < W) begin
                tp = regs[8'h7F];
                lv <= 1'b1;
                d  <= (tp & 16'h2400) == 16'h2400 ? tp[9:2] : img[cy * W + x];
            end
            if (++cx == W + HBLANK) begin
                cx = 0;
                if (++cy == H) begin cy = -1; ++frames; end
            end
        end
    end

    // ---------------------------------------------------------------- I2C slave (never stretches SCL)
    reg sda_low = 1'b0;
    assign sda = sda_low ? 1'b0 : 1'bz;
    assign scl = 1'bz;
    int        bitn = -1, byten = 0;
    logic [7:0]  sh = 0, ra = 0, hi = 0;
    logic        sel = 0, rd = 0, mack = 0;
    logic [15:0] out = 0;

    always @(negedge sda) if (scl === 1'b1) begin        // START or repeated START
        bitn = 0; byten = 0; sel = 1; rd = 0; sh = 0; sda_low <= 1'b0;
    end
    always @(posedge sda) if (scl === 1'b1) begin        // STOP
        bitn = -1; sda_low <= 1'b0;
    end
    always @(posedge scl) if (bitn >= 0) begin
        if (bitn < 8) sh = {sh[6:0], sda === 1'b1}; else mack = sda !== 1'b1;
        ++bitn;
    end
    always @(negedge scl) if (bitn >= 0) begin
        logic low;
        low = sda_low;
        if (bitn == 8) begin                             // a byte is complete: acknowledge, or release for the master
            low = 1'b0;
            if (byten == 0) begin
                sel = sh[7:1] == DEV && rst_n === 1'b1; rd = sh[0]; low = sel;
                if (rd) out = regs[ra];
            end else if (sel && !rd) begin
                low = 1'b1;
                if (byten == 1) ra = sh;
                else if (byten == 2) hi = sh;
                else begin if (ra != 8'h0C) regs[ra] = {hi, sh}; ++i2c_writes; end
            end
        end else if (bitn == 9) begin
            bitn = 0; ++byten; low = 1'b0;
            if (rd && byten > 1 && !mack) sel = 0;
        end
        if (sel && rd && bitn < 8 && byten >= 1) low = !((byten == 1 ? out[15:8] : out[7:0]) >> (7 - bitn) & 1);
        sda_low <= #50 low;                              // 50 ns after SCL falls: data hold time
    end
endmodule
