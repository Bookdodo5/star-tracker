// MT9V034 parallel port -> pixel FIFO words {sof, pixel}. Runs on the sensor's PIXCLK.
// The sensor changes its outputs around the falling PIXCLK edge, so everything is sampled on the rising edge.
module st_cam_capture (
    input  wire        pclk,
    input  wire        rst_n,        // released synchronously to pclk
    input  wire        enable,       // synchronous to pclk
    input  wire [7:0]  cam_d,
    input  wire        cam_vsync,    // FRAME_VALID
    input  wire        cam_href,     // LINE_VALID
    output reg         wr,
    output reg  [8:0]  wdata,        // [8] first pixel of a frame
    input  wire        full,
    output reg         ovf_tgl,      // toggles for every pixel lost to a full FIFO
    output reg         dim_tgl,      // toggles when dim_w / dim_h hold a new frame's size
    output reg  [10:0] dim_w,        // pixels in the last line
    output reg  [10:0] dim_h,        // lines in the last frame
    output reg  [3:0]  div            // free running, div[3] is used to measure PIXCLK
);
    (* IOB = "TRUE" *) reg [7:0] d_q;
    (* IOB = "TRUE" *) reg       fv_q;
    (* IOB = "TRUE" *) reg       lv_q;
    always @(posedge pclk) begin
        d_q <= cam_d; fv_q <= cam_vsync; lv_q <= cam_href;
    end

    reg fv_d, lv_d, armed, sof;
    reg [10:0] px, ln;
    wire act = fv_q & lv_q;
    always @(posedge pclk or negedge rst_n)
        if (!rst_n) begin
            fv_d <= 0; lv_d <= 0; armed <= 0; sof <= 0; wr <= 0; wdata <= 0; ovf_tgl <= 0; dim_tgl <= 0;
            dim_w <= 0; dim_h <= 0; px <= 0; ln <= 0; div <= 0;
        end else begin
            div  <= div + 4'd1;
            fv_d <= fv_q; lv_d <= act;
            // start only at a frame boundary, never in the middle of a frame
            if (!fv_q) begin armed <= enable; sof <= 1'b1; end
            wr    <= act & armed;
            wdata <= {sof, d_q};
            if (act & armed) sof <= 1'b0;
            if (wr & full) ovf_tgl <= ~ovf_tgl;
            // frame geometry, for bring-up
            if (act) px <= lv_d ? px + 11'd1 : 11'd1;
            if (lv_d & ~act) begin dim_w <= px; ln <= ln + 11'd1; end
            if (fv_d & ~fv_q) begin
                dim_h <= ln + {10'd0, lv_d}; ln <= 0; dim_tgl <= ~dim_tgl;
            end
        end
endmodule
