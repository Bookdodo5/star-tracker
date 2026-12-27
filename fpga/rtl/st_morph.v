// Optional 3x3 binary opening (erode, then dilate), bit-exact with morph_open_3x3() in centroid_extract.cpp:
// neighbours outside the image are ignored. Input describes pixel (sx-5, sy-5), output pixel (sx-7, sy-7),
// with the gray value and (for bypass) the raw mask delayed to match.
module st_morph #(
    parameter W = 752,
    parameter H = 480
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       flushp,        // invalidate everything in flight
    input  wire       ce,
    input  wire       enable,        // 0: pass the raw mask
    input  wire       in_v,
    input  wire [9:0] in_sx, in_sy,
    input  wire       in_mask,
    input  wire [7:0] in_gray,
    output reg        out_v,
    output reg [9:0]  out_sx, out_sy,
    output reg        out_fg,
    output reg [7:0]  out_gray
);
    localparam [9:0] WX = W, HX = H;
    function in_rng(input [9:0] s, input [9:0] off, input [9:0] n);
        in_rng = (s >= off) && (s < n + off);
    endfunction

    // ---- erosion: line memory {mask y-1, mask y-2, gray y-1, gray y-2}
    (* ram_style = "block" *) reg [17:0] lb1 [0:1023];
    reg [17:0] q1; reg v1, m1; reg [9:0] x1, y1; reg [7:0] g1;
    always @(posedge clk) if (ce) begin
        q1 <= lb1[in_sx]; m1 <= in_mask; x1 <= in_sx; y1 <= in_sy; g1 <= in_gray;
    end
    always @(posedge clk) if (ce & v1) lb1[x1] <= {m1, q1[17], g1, q1[15:8]};
    wire col_in = in_rng(x1, 10'd5, WX);
    reg v2, ca, r2; reg [9:0] x2, y2; reg [7:0] g2;
    always @(posedge clk) if (ce) begin
        ca <= ~col_in | ((m1     | ~in_rng(y1, 10'd5, HX)) &
                         (q1[17] | ~in_rng(y1, 10'd6, HX)) &
                         (q1[16] | ~in_rng(y1, 10'd7, HX)));
        r2 <= q1[16] & in_rng(y1, 10'd7, HX); g2 <= q1[7:0]; x2 <= x1; y2 <= y1;
    end
    reg v3, er, ca_1, ca_2; reg [1:0] r_sh; reg [15:0] g_sh; reg [9:0] x3, y3;
    always @(posedge clk) if (ce) begin
        ca_1 <= ca; ca_2 <= ca_1;
        er   <= ca & ca_1 & ca_2 & in_rng(x2, 10'd6, WX) & in_rng(y2, 10'd6, HX);   // pixel (sx-6, sy-6)
        r_sh <= {r_sh[0], r2}; g_sh <= {g_sh[7:0], g2};
        x3 <= x2; y3 <= y2;
    end
    reg r3; reg [7:0] g3;             // raw mask / gray of pixel (sx-7, sy-7), aligned with x3
    always @(posedge clk) if (ce) begin r3 <= r_sh[1]; g3 <= g_sh[15:8]; end

    // ---- dilation: line memory {eroded y-1, eroded y-2}
    (* ram_style = "distributed" *) reg [1:0] lb2 [0:1023];
    reg [1:0] q4; reg v4, e4, r4; reg [9:0] x4, y4; reg [7:0] g4;
    always @(posedge clk) if (ce) begin
        q4 <= lb2[x3]; e4 <= er; x4 <= x3; y4 <= y3; r4 <= r3; g4 <= g3;
    end
    always @(posedge clk) if (ce & v4) lb2[x4] <= {e4, q4[1]};
    reg v5, cd, r5; reg [9:0] x5, y5; reg [7:0] g5;
    always @(posedge clk) if (ce) begin
        cd <= e4 | (q4[1] & in_rng(y4, 10'd7, HX)) | (q4[0] & in_rng(y4, 10'd8, HX));
        r5 <= r4; g5 <= g4; x5 <= x4; y5 <= y4;
    end
    reg cd_1, cd_2;
    always @(posedge clk) if (ce) begin
        cd_1 <= (x5 == 0) ? 1'b0 : cd; cd_2 <= (x5 == 0) ? 1'b0 : cd_1;
        out_fg   <= (enable ? (cd | cd_1 | cd_2) : r5) & in_rng(x5, 10'd7, WX) & in_rng(y5, 10'd7, HX);
        out_gray <= g5; out_sx <= x5; out_sy <= y5;
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) {v1, v2, v3, v4, v5, out_v} <= 0;
        else if (flushp) {v1, v2, v3, v4, v5, out_v} <= 0;
        else if (ce) {out_v, v5, v4, v3, v2, v1} <= {v5, v4, v3, v2, v1, in_v};
endmodule
