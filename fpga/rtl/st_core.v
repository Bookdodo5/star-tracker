// Star tracker core: camera port + AXI4-Lite. Everything except the capture block runs on aclk.
module st_core #(
    parameter W = 752,
    parameter H = 480,
    parameter I2C_QDIV = 65,
    parameter CLK_MHZ  = 100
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
    output wire        s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output wire [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output wire        s_axi_rvalid,
    input  wire        s_axi_rready,
    output wire        irq,
    input  wire        cam_pclk,
    input  wire [7:0]  cam_d,
    input  wire        cam_vsync,
    input  wire        cam_href,
    output wire        cam_rst_n,
    output wire        scl_low,
    output wire        sda_low,
    input  wire        scl_i,
    input  wire        sda_i,
    output wire [3:0]  led            // 1 = on: heartbeat of frames, packet had >= 8 stars, camera clock seen, error
);
    wire [4:0]  ctrl;  wire [7:0] threshold;  wire [9:0] area_min, area_max;  wire [19:0] focal;
    wire [15:0] cx, cy;  wire [26:0] radius;
    wire        i2c_start, i2c_busy, i2c_nack;  wire [31:0] i2c_cmd;  wire [15:0] i2c_rdata;
    wire        inj_we;  wire [31:0] inj_data;
    wire        run = ctrl[0], use_inj = ctrl[4];
    assign cam_rst_n = ctrl[3];

    // ---------------------------------------------------------------- resets and CDC towards the camera clock
    (* ASYNC_REG = "TRUE" *) reg [1:0] prst_s;
    always @(posedge cam_pclk or negedge aresetn)
        if (!aresetn) prst_s <= 0; else prst_s <= {prst_s[0], 1'b1};
    (* ASYNC_REG = "TRUE" *) reg [1:0] pen_s;
    reg cam_en;                                   // registered so the synchroniser sees no glitches
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) cam_en <= 0; else cam_en <= run & ~use_inj;
    always @(posedge cam_pclk or negedge prst_s[1])
        if (!prst_s[1]) pen_s <= 0; else pen_s <= {pen_s[0], cam_en};

    wire cap_wr, cap_full, ovf_tgl, dim_tgl;  wire [8:0] cap_data;  wire [10:0] dim_w, dim_h;  wire [3:0] pdiv;
    st_cam_capture u_cap (
        .pclk(cam_pclk), .rst_n(prst_s[1]), .enable(pen_s[1]), .cam_d(cam_d), .cam_vsync(cam_vsync), .cam_href(cam_href),
        .wr(cap_wr), .wdata(cap_data), .full(cap_full), .ovf_tgl(ovf_tgl), .dim_tgl(dim_tgl), .dim_w(dim_w), .dim_h(dim_h),
        .div(pdiv));
    wire cam_v, cam_rd;  wire [8:0] cam_q;
    st_async_fifo #(.DW(9), .AW(11)) u_fifo (
        .wclk(cam_pclk), .wrst_n(prst_s[1]), .wr(cap_wr), .wdata(cap_data), .full(cap_full),
        .rclk(aclk), .rrst_n(aresetn), .rd(cam_rd), .valid(cam_v), .rdata(cam_q));

    // toggles from the camera clock; dim_* are stable for a whole frame after dim_tgl changes
    (* ASYNC_REG = "TRUE" *) reg [2:0] ovf_s, dim_s, div_s;
    reg [10:0] cam_w_r, cam_h_r;
    reg [16:0] ms_cnt;  reg [15:0] edges, khz;
    wire       ms_tick = (ms_cnt == CLK_MHZ * 1000 - 1);
    wire       div_edge = div_s[2] ^ div_s[1];
    wire       ovf_evt = ovf_s[2] ^ ovf_s[1];
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin
            ovf_s <= 0; dim_s <= 0; div_s <= 0; cam_w_r <= 0; cam_h_r <= 0; ms_cnt <= 0; edges <= 0; khz <= 0;
        end else begin
            ovf_s <= {ovf_s[1:0], ovf_tgl}; dim_s <= {dim_s[1:0], dim_tgl}; div_s <= {div_s[1:0], pdiv[3]};
            if (dim_s[2] ^ dim_s[1]) begin cam_w_r <= dim_w; cam_h_r <= dim_h; end
            ms_cnt <= ms_tick ? 17'd0 : ms_cnt + 17'd1;
            // div[3] toggles every 8 pixel clocks: toggles per ms * 8 = kHz
            if (ms_tick) begin khz <= {edges[12:0], 3'b000}; edges <= {15'd0, div_edge}; end
            else edges <= edges + {15'd0, div_edge};
        end

    // ---------------------------------------------------------------- pixel source: camera or test images from the PS
    reg [35:0] ij_sh;  reg [2:0] ij_n;  reg ij_first;      // up to four pixels waiting, 9 bits each
    reg [31:0] ij_buf; reg ij_bv;                          // one more word behind them
    reg [19:0] ij_cnt;                                      // pixels of the frame already queued
    wire       px_rdy;
    wire       ij_pop = px_rdy & (ij_n != 0) & use_inj;
    wire       ij_load = ij_bv && (ij_n == 0 || (ij_n == 1 && ij_pop));
    localparam [19:0] NPIX = W * H;
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin ij_sh <= 0; ij_n <= 0; ij_buf <= 0; ij_bv <= 0; ij_cnt <= 0; ij_first <= 0; end
        else if (!run || !use_inj) begin ij_n <= 0; ij_bv <= 0; ij_cnt <= 0; end
        else begin
            if (ij_load) begin
                ij_sh <= {1'b0, ij_buf[31:24], 1'b0, ij_buf[23:16], 1'b0, ij_buf[15:8], ij_cnt == 0, ij_buf[7:0]};
                ij_n  <= 3'd4; ij_bv <= 0;
                ij_cnt <= (ij_cnt + 20'd4 >= NPIX) ? 20'd0 : ij_cnt + 20'd4;
            end else if (ij_pop) begin ij_sh <= {9'd0, ij_sh[35:9]}; ij_n <= ij_n - 3'd1; end
            if (inj_we) begin ij_buf <= inj_data; ij_bv <= 1; end
        end
    wire       src_v = use_inj ? (ij_n != 0) : cam_v;
    wire [8:0] src_d = use_inj ? ij_sh[8:0] : cam_q;
    assign cam_rd = use_inj ? 1'b1 : px_rdy;               // the camera FIFO is drained while unused

    // ---------------------------------------------------------------- detection
    reg  clear;                                            // not running, or the source was just changed
    reg  use_inj_d;
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin clear <= 1; use_inj_d <= 0; end
        else begin use_inj_d <= use_inj; clear <= ~run | (use_inj ^ use_inj_d); end
    wire ccl_ready, ce, fstart, fabort;
    wire d_v, d_m;  wire [9:0] d_sx, d_sy;  wire [7:0] d_g;
    st_dog #(.W(W), .H(H)) u_dog (
        .clk(aclk), .rst_n(aresetn), .clear(clear), .threshold(threshold), .in_valid(src_v), .in_data(src_d),
        .in_ready(px_rdy), .ready(ccl_ready), .ce(ce), .frame_start(fstart), .frame_abort(fabort),
        .out_v(d_v), .out_sx(d_sx), .out_sy(d_sy), .out_mask(d_m), .out_gray(d_g));
    wire m_v, m_fg;  wire [9:0] m_sx, m_sy;  wire [7:0] m_g;
    st_morph #(.W(W), .H(H)) u_morph (
        .clk(aclk), .rst_n(aresetn), .flushp(clear | fabort), .ce(ce), .enable(ctrl[1]), .in_v(d_v), .in_sx(d_sx),
        .in_sy(d_sy), .in_mask(d_m), .in_gray(d_g), .out_v(m_v), .out_sx(m_sx), .out_sy(m_sy), .out_fg(m_fg), .out_gray(m_g));
    wire sink_idle, s_we, s_done, lab_ovf;  wire [4:0] s_idx, n_stars;  wire [15:0] s_x, s_y;  wire [16:0] s_b;
    wire [9:0] n_comp;
    st_ccl #(.W(W), .H(H)) u_ccl (
        .clk(aclk), .rst_n(aresetn), .restart(clear | fabort), .area_min(area_min), .area_max(area_max), .ce(ce),
        .ready(ccl_ready), .in_v(m_v), .in_sx(m_sx), .in_sy(m_sy), .in_fg(m_fg), .in_gray(m_g), .sink_idle(sink_idle),
        .star_we(s_we), .star_idx(s_idx), .star_x(s_x), .star_y(s_y), .star_b(s_b), .done(s_done), .n_stars(n_stars),
        .n_comp(n_comp), .lab_ovf(lab_ovf));

    // ---------------------------------------------------------------- picture rows for the PS
    wire snap_start, snap_busy;  wire [8:0] snap_row;  wire [9:0] snap_raddr;  wire [31:0] snap_rdata;
    st_snapshot #(.W(W)) u_snap (
        .clk(aclk), .rst_n(aresetn), .start(snap_start), .row(snap_row), .busy(snap_busy), .px_v(src_v & px_rdy & ~clear),
        .px_sof(src_d[8]), .px(src_d[7:0]), .raddr(snap_raddr), .rdata(snap_rdata));

    // ---------------------------------------------------------------- frame bookkeeping
    reg [31:0] us;  reg [6:0] us_div;  reg [31:0] frame_us;  reg [15:0] frame_no;  reg fovf;
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin us <= 0; us_div <= 0; frame_us <= 0; frame_no <= 0; fovf <= 0; end
        else begin
            us_div <= (us_div == CLK_MHZ - 1) ? 7'd0 : us_div + 7'd1;
            if (us_div == CLK_MHZ - 1) us <= us + 32'd1;
            if (fstart) begin frame_us <= us; frame_no <= frame_no + 16'd1; end
            if (ovf_evt) fovf <= 1; else if (s_done) fovf <= 0;
        end

    // ---------------------------------------------------------------- star graph embedding -> packet
    wire pk_we, pk_done;  wire [5:0] pk_addr;  wire [31:0] pk_data;
    st_embed u_embed (
        .clk(aclk), .rst_n(aresetn), .cx(cx), .cy(cy), .focal(focal), .radius(radius), .idle(sink_idle), .star_we(s_we),
        .star_idx(s_idx), .star_x(s_x), .star_y(s_y), .star_b(s_b), .start(s_done), .n_stars(n_stars), .n_comp(n_comp),
        .lab_ovf(lab_ovf), .fifo_ovf(fovf), .frame_no(frame_no), .frame_us(frame_us), .pk_we(pk_we), .pk_addr(pk_addr),
        .pk_data(pk_data), .pk_done(pk_done));

    st_axil #(.W(W), .H(H)) u_axil (
        .aclk(aclk), .aresetn(aresetn), .s_axi_awaddr(s_axi_awaddr), .s_axi_awvalid(s_axi_awvalid),
        .s_axi_awready(s_axi_awready), .s_axi_wdata(s_axi_wdata), .s_axi_wstrb(s_axi_wstrb), .s_axi_wvalid(s_axi_wvalid),
        .s_axi_wready(s_axi_wready), .s_axi_bresp(s_axi_bresp), .s_axi_bvalid(s_axi_bvalid), .s_axi_bready(s_axi_bready),
        .s_axi_araddr(s_axi_araddr), .s_axi_arvalid(s_axi_arvalid), .s_axi_arready(s_axi_arready), .s_axi_rdata(s_axi_rdata),
        .s_axi_rresp(s_axi_rresp), .s_axi_rvalid(s_axi_rvalid), .s_axi_rready(s_axi_rready),
        .ctrl(ctrl), .threshold(threshold), .area_min(area_min), .area_max(area_max), .focal(focal), .cx(cx), .cy(cy),
        .radius(radius), .i2c_start(i2c_start), .i2c_cmd(i2c_cmd), .i2c_busy(i2c_busy), .i2c_nack(i2c_nack),
        .i2c_rdata(i2c_rdata), .inj_we(inj_we), .inj_data(inj_data), .inj_ready(~ij_bv & ~inj_we), .ovf_evt(ovf_evt),
        .pclk_khz(khz), .cam_w(cam_w_r), .cam_h(cam_h_r), .snap_start(snap_start), .snap_row(snap_row),
        .snap_busy(snap_busy), .snap_raddr(snap_raddr), .snap_rdata(snap_rdata), .pk_we(pk_we), .pk_addr(pk_addr),
        .pk_data(pk_data), .pk_done(pk_done), .irq(irq));

    st_i2c #(.QDIV(I2C_QDIV)) u_i2c (
        .clk(aclk), .rst_n(aresetn), .start(i2c_start), .rd(i2c_cmd[31]), .dev(i2c_cmd[30:24]), .regad(i2c_cmd[23:16]),
        .wdata(i2c_cmd[15:0]), .busy(i2c_busy), .nack(i2c_nack), .rdata(i2c_rdata), .scl_low(scl_low), .sda_low(sda_low),
        .scl_i(scl_i), .sda_i(sda_i));

    reg led_ok, led_err;
    always @(posedge aclk or negedge aresetn)
        if (!aresetn) begin led_ok <= 0; led_err <= 0; end
        else if (s_done) begin led_ok <= (n_stars >= 5'd8); led_err <= lab_ovf | fovf; end
    assign led = {led_err, khz != 0, led_ok, frame_no[4]};
endmodule
