// Raster scanner + difference-of-boxes detector.
// Bit-exact with centroid_extract.cpp: fine = floor(mean 3x3), coarse = floor(mean 11x11), both boxes
// clamped to the image; mask = (fine - coarse >= threshold).
//
// The scanner walks (W+8) x (H+7) positions: the extra columns/rows flush the windows of this block and
// of st_morph. Every register advances only on `ce`, so a slow consumer or an empty FIFO simply stalls it.
module st_dog #(
    parameter W = 752,
    parameter H = 480
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,         // drop the current frame (pipeline disabled / source changed)
    input  wire [7:0]  threshold,     // >= 1
    input  wire        in_valid,
    input  wire [8:0]  in_data,       // {sof, pixel}
    output wire        in_ready,
    input  wire        ready,         // consumer can take one more scan position
    output wire        ce,
    output wire        frame_start,   // one cycle: first pixel of a frame accepted
    output reg         frame_abort,   // one cycle: a frame was cut short by the next one
    output reg         out_v,
    output reg  [9:0]  out_sx,        // scan position; the pixel described is (sx-5, sy-5)
    output reg  [9:0]  out_sy,
    output reg         out_mask,
    output reg  [7:0]  out_gray
);
    localparam [9:0] WX = W, HX = H, SXL = W + 7, SYL = H + 6;
    localparam [4:0] FLUSH = 5'd16;   // steps that push the last scan positions through the pipeline

    // ------------------------------------------------------------------ scanner
    reg [9:0] sx, sy;
    reg [4:0] flush;
    // decoded from the next position and registered: they start the longest path of the pipeline (FIFO read enable)
    reg  in_col, in_row, first;       // sx < W, sy < H, position (0, 0)
    wire in_img = in_col & in_row;
    wire sof    = in_data[8];
    wire run    = (flush == 0);
    wire abort  = run & in_img & ~first & in_valid & sof;
    wire take   = run & in_img & in_valid & (first ? sof : ~sof);
    wire junk   = run & first & in_valid & ~sof;
    wire idle   = ~run | ~in_img;                        // positions that need no input pixel
    assign ce          = ready & ~clear & (take | idle);
    assign in_ready    = (ce & take) | junk | clear;
    assign frame_start = ce & take & first;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            sx <= 0; sy <= 0; flush <= 0; frame_abort <= 0; in_col <= 1; in_row <= 1; first <= 1;
        end else begin
            frame_abort <= abort & ~clear;
            if (clear | abort) begin sx <= 0; sy <= 0; flush <= 0; in_col <= 1; in_row <= 1; first <= 1; end
            else if (ce) begin
                if (!run) flush <= flush - 5'd1;
                else if (sx == SXL) begin
                    sx <= 0; in_col <= 1;
                    if (sy == SYL) begin sy <= 0; flush <= FLUSH; in_row <= 1; first <= 1; end
                    else begin sy <= sy + 10'd1; if (sy == HX - 10'd1) in_row <= 0; end
                end else begin sx <= sx + 10'd1; first <= 0; if (sx == WX - 10'd1) in_col <= 0; end
            end
        end

    // ------------------------------------------------------------------ P0: line memory read
    // word = {column sum of the last 11 rows, rows y-1 .. y-11}
    (* ram_style = "block" *) reg [99:0] lb [0:1023];
    reg  [99:0] q;
    reg         v1; reg [9:0] x1, y1; reg [7:0] p1;
    always @(posedge clk) if (ce) begin
        q  <= lb[sx];
        x1 <= sx; y1 <= sy; p1 <= in_img ? in_data[7:0] : 8'd0;
    end

    // ------------------------------------------------------------------ P1: vertical sums
    wire [7:0]  old11 = (y1 >= 10'd11) ? q[87:80] : 8'd0;          // row y-11 leaves the window
    wire [11:0] csum  = ((y1 == 0) ? 12'd0 : q[99:88]) + {4'd0, p1} - {4'd0, old11};
    wire [7:0]  r4 = q[31:24], r5 = q[39:32];                       // rows y-4, y-5
    wire [7:0]  r6 = (y1 >= 10'd6) ? q[47:40] : 8'd0;               // row y-6
    always @(posedge clk) if (ce & v1) lb[x1] <= {csum, q[79:0], p1};
    reg v2; reg [9:0] x2, y2; reg [11:0] c11; reg [9:0] c3; reg [7:0] g2;
    always @(posedge clk) if (ce) begin
        x2 <= x1; y2 <= y1; c11 <= csum; g2 <= r5;
        c3 <= {2'd0, r4} + {2'd0, r5} + {2'd0, r6};
    end

    // ------------------------------------------------------------------ P2: horizontal sums
    reg [131:0] sh11;                 // c11 of columns x-1 .. x-11
    reg [59:0]  sh3;                  // c3  of columns x-1 .. x-6
    reg [39:0]  shg;                  // gray of columns x-1 .. x-5
    reg [15:0]  s121;
    reg [11:0]  s9;
    reg v3; reg [9:0] x3, y3; reg [7:0] g3;
    wire line0 = (x2 == 0);
    wire [59:0] sh3m = line0 ? 60'd0 : sh3;
    always @(posedge clk) if (ce) begin
        sh11 <= line0 ? {120'd0, c11} : {sh11[119:0], c11};
        sh3  <= {sh3m[49:0], c3};
        shg  <= {shg[31:0], g2};
        s121 <= line0 ? {4'd0, c11} : s121 + {4'd0, c11} - {4'd0, sh11[131:120]};
        s9   <= {2'd0, sh3m[39:30]} + {2'd0, sh3m[49:40]} + {2'd0, sh3m[59:50]};   // columns x-4, x-5, x-6
        g3   <= shg[39:32];
        x3 <= x2; y3 <= y2;
    end

    // ------------------------------------------------------------------ P3: box sizes at the image border
    // centre c = scan - 5; pixels before/after the centre inside the image, limited to 5 (coarse) / 1 (fine)
    wire [9:0] cx = x3 - 10'd5, cy = y3 - 10'd5;
    wire [9:0] rx = (WX - 10'd1) - cx, ry = (HX - 10'd1) - cy;
    function [2:0] lim5(input [9:0] n); lim5 = (n > 10'd5) ? 3'd5 : n[2:0]; endfunction
    reg v4; reg [9:0] x4, y4; reg [7:0] g4; reg [15:0] s121_4; reg [11:0] s9_4;
    reg [2:0] nx, ny;                 // box width/height - 6 (0..5) when the centre is inside
    reg       fx, fy;                 // fine box is 3 wide / high (else 2)
    reg       in4;
    always @(posedge clk) if (ce) begin
        nx <= lim5(cx) + lim5(rx) - 3'd5;
        ny <= lim5(cy) + lim5(ry) - 3'd5;
        fx <= (cx != 0) && (rx != 0);
        fy <= (cy != 0) && (ry != 0);
        in4 <= (x3 >= 10'd5) && (x3 < WX + 10'd5) && (y3 >= 10'd5) && (y3 < HX + 10'd5);
        x4 <= x3; y4 <= y3; g4 <= g3; s121_4 <= s121; s9_4 <= s9;
    end

    // ------------------------------------------------------------------ P4: reciprocal lookup
    // floor(s/a) = (s * ceil(2^22/a)) >> 22 is exact for s < 2^15, a <= 128 (and 2^16 for s < 2^12, a <= 16)
    function [16:0] recip(input [2:0] a, input [2:0] b);
        case ({a, b})
        6'o00: recip = 17'd116509; 6'o01: recip = 17'd99865; 6'o02: recip = 17'd87382;
        6'o03: recip = 17'd77673;  6'o04: recip = 17'd69906; 6'o05: recip = 17'd63551;
        6'o10: recip = 17'd99865;  6'o11: recip = 17'd85599; 6'o12: recip = 17'd74899;
        6'o13: recip = 17'd66577;  6'o14: recip = 17'd59919; 6'o15: recip = 17'd54472;
        6'o20: recip = 17'd87382;  6'o21: recip = 17'd74899; 6'o22: recip = 17'd65536;
        6'o23: recip = 17'd58255;  6'o24: recip = 17'd52429; 6'o25: recip = 17'd47663;
        6'o30: recip = 17'd77673;  6'o31: recip = 17'd66577; 6'o32: recip = 17'd58255;
        6'o33: recip = 17'd51782;  6'o34: recip = 17'd46604; 6'o35: recip = 17'd42367;
        6'o40: recip = 17'd69906;  6'o41: recip = 17'd59919; 6'o42: recip = 17'd52429;
        6'o43: recip = 17'd46604;  6'o44: recip = 17'd41944; 6'o45: recip = 17'd38131;
        6'o50: recip = 17'd63551;  6'o51: recip = 17'd54472; 6'o52: recip = 17'd47663;
        6'o53: recip = 17'd42367;  6'o54: recip = 17'd38131; 6'o55: recip = 17'd34664;
        default: recip = 17'd0;
        endcase
    endfunction
    reg v5; reg [9:0] x5, y5; reg [7:0] g5; reg in5;
    reg [16:0] m121, m9; reg [15:0] s121_5; reg [11:0] s9_5;
    always @(posedge clk) if (ce) begin
        m121 <= recip(ny, nx);
        m9   <= (fx & fy) ? 17'd7282 : (fx | fy) ? 17'd10923 : 17'd16384;
        s121_5 <= s121_4; s9_5 <= s9_4; x5 <= x4; y5 <= y4; g5 <= g4; in5 <= in4;
    end

    // ------------------------------------------------------------------ P5: divide (one multiplier each)
    reg v6; reg [9:0] x6, y6; reg [7:0] g6; reg in6;
    (* use_dsp = "yes" *) reg [32:0] pr121;
    (* use_dsp = "yes" *) reg [28:0] pr9;
    always @(posedge clk) if (ce) begin
        pr121 <= s121_5 * m121;
        pr9   <= s9_5 * m9;
        x6 <= x5; y6 <= y5; g6 <= g5; in6 <= in5;
    end

    // ------------------------------------------------------------------ P6: threshold
    wire [8:0] fine = {1'b0, pr9[23:16]}, coarse = {1'b0, pr121[29:22]};
    always @(posedge clk) if (ce) begin
        out_mask <= in6 && (fine >= coarse + {1'b0, threshold});
        out_gray <= g6; out_sx <= x6; out_sy <= y6;
    end

    // valid bits: an aborted frame's leftovers are invalidated at once
    always @(posedge clk or negedge rst_n)
        if (!rst_n) {v1, v2, v3, v4, v5, v6, out_v} <= 0;
        else if (clear | abort) {v1, v2, v3, v4, v5, v6, out_v} <= 0;
        else if (ce) {out_v, v6, v5, v4, v3, v2, v1} <= {v6, v5, v4, v3, v2, v1, run};
endmodule
