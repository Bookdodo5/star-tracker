// AXI4-Lite slave: control/status registers and the double-buffered star packet.
//
//  0x000 R  ID        0x5354524B "STRK"
//  0x004 R  GEOM      {height[15:0], width[15:0]}
//  0x008 RW CTRL      [0] run  [1] morphological opening  [2] interrupt enable  [3] camera reset released
//                     [4] pixels come from INJECT instead of the camera
//  0x00C RW STATUS    [0] new packet (write 1 to clear)  [1] pixel FIFO overflow (write 1 to clear)
//                     [2] I2C busy  [3] I2C not acknowledged  [4] INJECT can take a word
//  0x010 RW THRESH    [7:0] detection threshold, gray levels (reset 20)
//  0x014 RW AREA      {max[9:0] at 25:16, min[9:0] at 9:0} (reset 500, 4; max is limited to 511)
//  0x018 RW FOCAL     focal length, 1/64 pixel
//  0x01C RW CENTER    {cy, cx}, 1/64 pixel
//  0x020 RW RADIUS    neighbour radius, 2^-26 rad (reset 6.6443 deg)
//  0x024 RW LOCK      [0] 1 = keep the readable packet (PS sets it while reading)
//  0x028 R  FRAMES    packets produced
//  0x02C R  DROPPED   packets discarded because LOCK was set
//  0x030 RW I2C       write: [31] read [30:24] device [23:16] register [15:0] data, starts a transfer
//                     read:  [15:0] data of the last read
//  0x034 R  PIXCLK    camera pixel clock, kHz
//  0x038 R  CAMDIM    {lines[10:0] at 26:16, pixels[10:0] at 10:0} of the last camera frame
//  0x03C W  INJECT    four pixels, first in bits 7:0 (test images; the first word after run 0->1 starts a frame)
//  0x040 RW SNAP      write: [8:0] first row, copies four rows of the next frame; read: [31] still copying
//  0x100..0x1FC R     64-word star packet (see st_embed.v)
//  0x400..0xFFF R     the four snapshot rows, 1 byte per pixel, back to back
module st_axil #(
    parameter W = 752,
    parameter H = 480
) (
    input  wire        aclk,
    input  wire        aresetn,
    input  wire [11:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    output reg  [4:0]  ctrl,
    output reg  [7:0]  threshold,
    output reg  [9:0]  area_min, area_max,
    output reg  [19:0] focal,
    output reg  [15:0] cx, cy,
    output reg  [26:0] radius,
    output reg         i2c_start,
    output reg  [31:0] i2c_cmd,
    input  wire        i2c_busy, i2c_nack,
    input  wire [15:0] i2c_rdata,
    output reg         inj_we,
    output reg  [31:0] inj_data,
    input  wire        inj_ready,
    input  wire        ovf_evt,
    input  wire [15:0] pclk_khz,
    input  wire [10:0] cam_w, cam_h,

    output reg         snap_start,
    output reg  [8:0]  snap_row,
    input  wire        snap_busy,
    output wire [9:0]  snap_raddr,    // read data must follow one cycle later
    input  wire [31:0] snap_rdata,

    input  wire        pk_we,
    input  wire [5:0]  pk_addr,
    input  wire [31:0] pk_data,
    input  wire        pk_done,
    output wire        irq
);
    // defaults: 12 deg horizontal field over W pixels; the PS overwrites them
    localparam [19:0] FOCAL0  = 20'd228954;       // 3577.4 px * 64
    localparam [26:0] RADIUS0 = 27'd7782273;      // 6.6443 deg
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;

    // ---- write channel: address and data are taken together
    wire wr = s_axi_awvalid & s_axi_wvalid & ~s_axi_bvalid;
    assign s_axi_awready = wr;
    assign s_axi_wready  = wr;
    wire full_w = (s_axi_wstrb == 4'hF);          // registers accept 32-bit writes only
    wire [31:0] wd = s_axi_wdata;

    reg         new_pk, ovf, lock, front;
    reg  [31:0] frames, dropped;
    assign irq = new_pk & ctrl[2];

    // ---- packet memory: the engine fills the back half, the PS reads the front half
    (* ram_style = "distributed" *) reg [31:0] pkt [0:127];
    always @(posedge aclk) if (pk_we) pkt[{~front, pk_addr}] <= pk_data;

    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin
            s_axi_bvalid <= 0; ctrl <= 0; threshold <= 8'd20; area_min <= 10'd4; area_max <= 10'd500;
            focal <= FOCAL0; cx <= (W - 1) * 32; cy <= (H - 1) * 32; radius <= RADIUS0;
            i2c_start <= 0; i2c_cmd <= 0; inj_we <= 0; inj_data <= 0; new_pk <= 0; ovf <= 0; lock <= 0; front <= 0;
            frames <= 0; dropped <= 0; snap_start <= 0; snap_row <= 0;
        end else begin
            i2c_start <= 0; inj_we <= 0; snap_start <= 0;
            if (s_axi_bready) s_axi_bvalid <= 0;
            if (wr) begin
                s_axi_bvalid <= 1;
                if (full_w && s_axi_awaddr[11:6] == 0)
                    case (s_axi_awaddr[5:2])
                    4'h2: ctrl <= wd[4:0];
                    4'h3: begin if (wd[0]) new_pk <= 0; if (wd[1]) ovf <= 0; end
                    4'h4: threshold <= (wd[7:0] == 0) ? 8'd1 : wd[7:0];
                    4'h5: begin area_min <= wd[9:0]; area_max <= wd[25] ? 10'd511 : wd[25:16]; end
                    4'h6: focal <= wd[19:0];
                    4'h7: begin cx <= wd[15:0]; cy <= wd[31:16]; end
                    4'h8: radius <= wd[26:0];
                    4'h9: lock <= wd[0];
                    4'hC: if (!i2c_busy) begin i2c_cmd <= wd; i2c_start <= 1; end
                    4'hF: begin inj_we <= 1; inj_data <= wd; end
                    default: ;
                    endcase
                if (full_w && s_axi_awaddr[11:2] == 10'h010) begin snap_row <= wd[8:0]; snap_start <= 1; end
            end
            if (ovf_evt) ovf <= 1;
            if (pk_done) begin
                if (lock) dropped <= dropped + 1;
                else begin front <= ~front; new_pk <= 1; frames <= frames + 1; end
            end
        end

    // ---- read channel: two cycles, registered address then registered data
    reg        ar_v;
    reg [11:0] ar_a;
    assign s_axi_arready = ~ar_v & ~s_axi_rvalid;
    assign snap_raddr = s_axi_araddr[11:2] - 10'h100;      // block RAM reads while the address is being registered
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin ar_v <= 0; ar_a <= 0; s_axi_rvalid <= 0; s_axi_rdata <= 0; end
        else begin
            if (s_axi_arvalid & s_axi_arready) begin ar_v <= 1; ar_a <= s_axi_araddr; end
            if (s_axi_rvalid & s_axi_rready) s_axi_rvalid <= 0;
            if (ar_v) begin
                ar_v <= 0; s_axi_rvalid <= 1;
                if (ar_a[11:8] == 4'h1) s_axi_rdata <= pkt[{front, ar_a[7:2]}];
                else if (ar_a[11:10] != 0) s_axi_rdata <= snap_rdata;
                else if (ar_a[11:2] == 10'h010) s_axi_rdata <= {snap_busy | snap_start, 22'd0, snap_row};
                else if (ar_a[11:6] != 0) s_axi_rdata <= 0;
                else case (ar_a[5:2])
                    4'h0: s_axi_rdata <= 32'h5354524B;
                    4'h1: s_axi_rdata <= H * 65536 + W;
                    4'h2: s_axi_rdata <= {27'd0, ctrl};
                    // busy also covers the cycle between the command write and the engine starting
                    4'h3: s_axi_rdata <= {27'd0, inj_ready, i2c_nack, i2c_busy | i2c_start, ovf, new_pk};
                    4'h4: s_axi_rdata <= {24'd0, threshold};
                    4'h5: s_axi_rdata <= {6'd0, area_max, 6'd0, area_min};
                    4'h6: s_axi_rdata <= {12'd0, focal};
                    4'h7: s_axi_rdata <= {cy, cx};
                    4'h8: s_axi_rdata <= {5'd0, radius};
                    4'h9: s_axi_rdata <= {31'd0, lock};
                    4'hA: s_axi_rdata <= frames;
                    4'hB: s_axi_rdata <= dropped;
                    4'hC: s_axi_rdata <= {16'd0, i2c_rdata};
                    4'hD: s_axi_rdata <= {16'd0, pclk_khz};
                    4'hE: s_axi_rdata <= {5'd0, cam_h, 5'd0, cam_w};
                    default: s_axi_rdata <= 0;
                endcase
            end
        end
endmodule
