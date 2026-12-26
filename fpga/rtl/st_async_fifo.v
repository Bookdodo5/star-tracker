// Dual-clock FIFO, first-word-fall-through on the read side (block RAM, gray pointers).
// Reset: assert both resets together; each is synchronous to its own clock's release.
module st_async_fifo #(
    parameter DW = 9,
    parameter AW = 11
) (
    input  wire          wclk,
    input  wire          wrst_n,
    input  wire          wr,
    input  wire [DW-1:0] wdata,
    output wire          full,
    input  wire          rclk,
    input  wire          rrst_n,
    input  wire          rd,        // pop the word shown on rdata (only while valid)
    output wire          valid,
    output wire [DW-1:0] rdata
);
    (* ram_style = "block" *) reg [DW-1:0] mem [0:(1<<AW)-1];

    // ---- write side
    reg  [AW:0] wbin, wgray;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] rgray_w1, rgray_w2;
    wire [AW:0] wbin_n  = wbin + {{AW{1'b0}}, (wr & ~full)};
    wire [AW:0] wgray_n = wbin_n ^ (wbin_n >> 1);
    assign full = (wgray == {~rgray_w2[AW:AW-1], rgray_w2[AW-2:0]});
    always @(posedge wclk)
        if (wr & ~full) mem[wbin[AW-1:0]] <= wdata;
    always @(posedge wclk or negedge wrst_n)
        if (!wrst_n) begin
            wbin <= 0; wgray <= 0; rgray_w1 <= 0; rgray_w2 <= 0;
        end else begin
            wbin <= wbin_n; wgray <= wgray_n; rgray_w1 <= rgray; rgray_w2 <= rgray_w1;
        end

    // ---- read side: synchronous RAM read plus a two-word output buffer
    reg  [AW:0] rbin, rgray;
    (* ASYNC_REG = "TRUE" *) reg [AW:0] wgray_r1, wgray_r2;
    reg  [DW-1:0] ram_q, b0, b1;
    reg           ram_v;              // ram_q holds a word fetched last cycle
    reg  [1:0]    cnt;                // words in b0/b1
    wire          empty = (rgray == wgray_r2);
    wire          pop   = rd & valid;
    // words that will be held after this cycle must not exceed two
    wire [2:0]    held  = {1'b0, cnt} + {2'b0, ram_v} - {2'b0, pop};
    wire          fetch = ~empty & (held < 3'd2);
    wire [AW:0]   rbin_n = rbin + {{AW{1'b0}}, fetch};
    assign valid = (cnt != 0);
    assign rdata = b0;
    always @(posedge rclk)
        if (fetch) ram_q <= mem[rbin[AW-1:0]];
    always @(posedge rclk or negedge rrst_n)
        if (!rrst_n) begin
            rbin <= 0; rgray <= 0; wgray_r1 <= 0; wgray_r2 <= 0; ram_v <= 0; cnt <= 0; b0 <= 0; b1 <= 0;
        end else begin
            rbin <= rbin_n; rgray <= rbin_n ^ (rbin_n >> 1);
            wgray_r1 <= wgray; wgray_r2 <= wgray_r1;
            ram_v <= fetch;
            case ({pop, ram_v})
                2'b10: begin b0 <= b1; cnt <= cnt - 2'd1; end
                2'b01: begin if (cnt == 0) b0 <= ram_q; else b1 <= ram_q; cnt <= cnt + 2'd1; end
                2'b11: begin if (cnt == 1) b0 <= ram_q; else begin b0 <= b1; b1 <= ram_q; end end
                default: ;
            endcase
        end
endmodule
