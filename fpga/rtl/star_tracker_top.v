// Board top for the ALINX AX7010 (xc7z010clg400-1) with an MT9V034 module on J10.
// The PS7 lives in the block design "system" (vivado/create_project.tcl); it exports FCLK_CLK0 (100 MHz), its reset,
// an interrupt input and one AXI4-Lite master (0x43C00000, 4 KB).
module star_tracker_top (
    inout  wire [14:0] DDR_addr,
    inout  wire [2:0]  DDR_ba,
    inout  wire        DDR_cas_n, DDR_ck_n, DDR_ck_p, DDR_cke, DDR_cs_n,
    inout  wire [3:0]  DDR_dm,
    inout  wire [31:0] DDR_dq,
    inout  wire [3:0]  DDR_dqs_n, DDR_dqs_p,
    inout  wire        DDR_odt, DDR_ras_n, DDR_reset_n, DDR_we_n,
    inout  wire        FIXED_IO_ddr_vrn, FIXED_IO_ddr_vrp,
    inout  wire [53:0] FIXED_IO_mio,
    inout  wire        FIXED_IO_ps_clk, FIXED_IO_ps_porb, FIXED_IO_ps_srstb,
    input  wire        cam_pclk,
    input  wire [7:0]  cam_d,
    input  wire        cam_vsync,
    input  wire        cam_href,
    inout  wire        cam_scl,
    inout  wire        cam_sda,
    output wire        cam_rst_n,
    output wire        cam_exp,
    output wire        cam_stb,
    output wire [3:0]  led            // active low
);
    wire        aclk, aresetn, irq;
    wire [31:0] awaddr, wdata, araddr, rdata;  wire [3:0] wstrb;  wire [1:0] bresp, rresp;
    wire        awvalid, awready, wvalid, wready, bvalid, bready, arvalid, arready, rvalid, rready;
    system_wrapper u_ps (
        .DDR_addr(DDR_addr), .DDR_ba(DDR_ba), .DDR_cas_n(DDR_cas_n), .DDR_ck_n(DDR_ck_n), .DDR_ck_p(DDR_ck_p),
        .DDR_cke(DDR_cke), .DDR_cs_n(DDR_cs_n), .DDR_dm(DDR_dm), .DDR_dq(DDR_dq), .DDR_dqs_n(DDR_dqs_n),
        .DDR_dqs_p(DDR_dqs_p), .DDR_odt(DDR_odt), .DDR_ras_n(DDR_ras_n), .DDR_reset_n(DDR_reset_n), .DDR_we_n(DDR_we_n),
        .FIXED_IO_ddr_vrn(FIXED_IO_ddr_vrn), .FIXED_IO_ddr_vrp(FIXED_IO_ddr_vrp), .FIXED_IO_mio(FIXED_IO_mio),
        .FIXED_IO_ps_clk(FIXED_IO_ps_clk), .FIXED_IO_ps_porb(FIXED_IO_ps_porb), .FIXED_IO_ps_srstb(FIXED_IO_ps_srstb),
        .aclk(aclk), .aresetn(aresetn), .irq(irq),
        .M_AXI_LITE_awaddr(awaddr), .M_AXI_LITE_awprot(), .M_AXI_LITE_awvalid(awvalid), .M_AXI_LITE_awready(awready),
        .M_AXI_LITE_wdata(wdata), .M_AXI_LITE_wstrb(wstrb), .M_AXI_LITE_wvalid(wvalid), .M_AXI_LITE_wready(wready),
        .M_AXI_LITE_bresp(bresp), .M_AXI_LITE_bvalid(bvalid), .M_AXI_LITE_bready(bready),
        .M_AXI_LITE_araddr(araddr), .M_AXI_LITE_arprot(), .M_AXI_LITE_arvalid(arvalid), .M_AXI_LITE_arready(arready),
        .M_AXI_LITE_rdata(rdata), .M_AXI_LITE_rresp(rresp), .M_AXI_LITE_rvalid(rvalid), .M_AXI_LITE_rready(rready));

    wire pclk_ibuf, pclk;
    IBUF u_pclk_ibuf (.I(cam_pclk), .O(pclk_ibuf));
    BUFG u_pclk_bufg (.I(pclk_ibuf), .O(pclk));
    wire scl_low, sda_low, scl_i, sda_i;
    IOBUF u_scl (.IO(cam_scl), .I(1'b0), .O(scl_i), .T(~scl_low));
    IOBUF u_sda (.IO(cam_sda), .I(1'b0), .O(sda_i), .T(~sda_low));
    assign cam_exp = 1'b0;
    assign cam_stb = 1'b0;
    wire [3:0] led_on;
    assign led = ~led_on;

    st_core u_core (
        .aclk(aclk), .aresetn(aresetn),
        .s_axi_awaddr(awaddr[11:0]), .s_axi_awvalid(awvalid), .s_axi_awready(awready), .s_axi_wdata(wdata),
        .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready), .s_axi_bresp(bresp), .s_axi_bvalid(bvalid),
        .s_axi_bready(bready), .s_axi_araddr(araddr[11:0]), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready), .irq(irq),
        .cam_pclk(pclk), .cam_d(cam_d), .cam_vsync(cam_vsync), .cam_href(cam_href), .cam_rst_n(cam_rst_n),
        .scl_low(scl_low), .sda_low(sda_low), .scl_i(scl_i), .sda_i(sda_i), .led(led_on));
endmodule
