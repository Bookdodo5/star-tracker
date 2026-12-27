// Streaming 8-connected component labelling, component statistics, area filter, 20 brightest, centroid divide.
// Same result as the two-pass union-find in centroid_extract.cpp, including the order of equal-brightness
// components (raster order of their first pixel), but without a frame buffer.
//
//   pass 1 (while pixels stream): provisional labels + union table + per-label {area, sum x, sum y, sum gray}
//   pass 2 (after the frame):     fold child labels into their parents (a parent label is always smaller)
//   pass 3:                       filter by area, insertion-sort the 20 brightest, divide sums by area
module st_ccl #(
    parameter W    = 752,
    parameter H    = 480,
    parameter LW   = 10,              // label bits: 2^LW - 1 provisional labels per frame
    parameter NTOP = 20
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        restart,       // forget the current frame (abort / clear)
    input  wire [9:0]  area_min, area_max,       // area_max <= 511
    input  wire        ce,            // upstream pipeline advances (only when `ready`)
    output wire        ready,
    input  wire        in_v,
    input  wire [9:0]  in_sx, in_sy,  // pixel = (sx-7, sy-7)
    input  wire        in_fg,
    input  wire [7:0]  in_gray,
    // star list, brightest first
    input  wire        sink_idle,     // previous list has been consumed
    output reg         star_we,
    output reg  [4:0]  star_idx,
    output reg  [15:0] star_x, star_y,           // Q10.6 pixels, floor(64*sum/area)
    output reg  [16:0] star_b,
    output reg         done,          // one cycle, the list is complete
    output reg  [4:0]  n_stars,
    output reg  [9:0]  n_comp,        // components that passed the area filter
    output reg         lab_ovf        // ran out of labels in this frame
);
    localparam [9:0] WX = W, SXL = W + 7, SYL = H + 6;
    localparam [LW-1:0] LMAX = {LW{1'b1}};
    localparam AW_ = 10, XW = 19, YW = 18, BW = 17, SW = AW_ + XW + YW + BW;   // 64-bit statistics word

    localparam [4:0] S_GET = 0, S_P0 = 1, S_P1 = 2, S_FL0 = 3, S_FL1 = 4, S_FA = 5, S_FB = 6, S_UN = 7,
                     S_FD0 = 8, S_FD1 = 9, S_FD2 = 10, S_FD3 = 11, S_FD4 = 12, S_SC0 = 13, S_SC1 = 14, S_SC2 = 15,
                     S_SC3 = 16, S_WAIT = 17, S_DV0 = 18, S_DV1 = 19, S_DV2 = 20, S_END = 21, S_DR0 = 22, S_DR1 = 23,
                     S_FAW = 24, S_FBW = 25, S_FDW = 26;
    reg [4:0] st;

    // ---- memories
    (* ram_style = "block" *)       reg [LW-1:0] rowl [0:1023];       // labels of the previous / current row
    (* ram_style = "block" *)       reg [LW-1:0] par  [0:(1<<LW)-1];  // union table
    (* ram_style = "block" *)       reg [SW-1:0] acc  [0:(1<<LW)-1];  // per-label statistics
    reg [LW-1:0] rowl_q;
    reg [LW-1:0] par_a, par_q;               // par_q follows par_a one clock later
    reg          par_we;  reg [LW-1:0] par_wa, par_wd;
    reg [LW-1:0] acc_ra;  reg [SW-1:0] acc_q;
    reg          acc_we;  reg [LW-1:0] acc_wa; reg [SW-1:0] acc_wd;
    wire [9:0]   px = in_sx - 10'd7;                      // current pixel column
    wire         px_in = (in_sx >= 10'd7) && (px < WX);
    reg          rowl_we; reg [LW-1:0] rowl_wd; reg [9:0] rowl_wa;
    always @(posedge clk) begin
        rowl_q <= rowl[px + 10'd1];
        if (rowl_we) rowl[rowl_wa] <= rowl_wd;
        par_q <= par[par_a];
        if (par_we)  par[par_wa] <= par_wd;
        acc_q <= acc[acc_ra];
        if (acc_we)  acc[acc_wa] <= acc_wd;
    end

    function [SW-1:0] merge(input [SW-1:0] a, input [SW-1:0] b);
        reg [AW_:0] ar;
        begin
            ar = {1'b0, a[SW-1 -: AW_]} + {1'b0, b[SW-1 -: AW_]};
            merge[SW-1 -: AW_]     = ar[AW_] ? {AW_{1'b1}} : ar[AW_-1:0];  // saturates: such blobs are rejected
            merge[BW+YW +: XW]     = a[BW+YW +: XW] + b[BW+YW +: XW];
            merge[BW +: YW]        = a[BW +: YW] + b[BW +: YW];
            merge[0 +: BW]         = a[0 +: BW] + b[0 +: BW];
        end
    endfunction

    // ---- pass 1
    reg [LW-1:0] lW, lNW, lN, nextl;         // left, up-left, up; next free label
    reg          full_l;                     // all labels used
    reg [LW-1:0] run_l;  reg run_act, run_new;  reg [SW-1:0] run_s;
    reg [LW-1:0] ua, ub;
    wire [9:0]   xne = px + 10'd1;
    wire         ne_in = (in_sx >= 10'd6) && (xne < WX) && (in_sy > 10'd7);
    wire [LW-1:0] lNE = ne_in ? rowl_q : {LW{1'b0}};
    wire         fg   = in_v & in_fg & px_in;
    wire         none = (lW == 0) && (lNW == 0) && (lN == 0) && (lNE == 0);
    wire [LW-1:0] sel = (lW != 0) ? lW : (lNW != 0) ? lNW : (lN != 0) ? lN : lNE;
    wire         need_union = fg && (lN == 0) && (lNE != 0) && ((lW != 0) || (lNW != 0)) && (sel != lNE);
    wire [LW-1:0] lab = ~fg ? {LW{1'b0}} : ~none ? sel : full_l ? {LW{1'b0}} : nextl;
    wire [SW-1:0] pix = {{{(AW_-1){1'b0}}, 1'b1}, {{(XW-10){1'b0}}, px}, {{(YW-10){1'b0}}, in_sy - 10'd7},
                         {{(BW-8){1'b0}}, in_gray}};
    wire         flush_slow = run_act && (lab == 0) && ~run_new;     // run ended on an existing label
    wire         last = in_v && (in_sx == SXL) && (in_sy == SYL);
    wire         fst  = in_v && (in_sx == 0) && (in_sy == 0);
    // plain background: known from registers alone, so `ready` (the clock enable of the whole pipeline) stays fast
    wire         p1_fast = (st == S_P1) && ~in_fg && ~run_act && (in_sx != SXL);
    assign ready = (st == S_GET) || p1_fast;

    // ---- pass 2/3
    reg [LW-1:0] l;
    reg [LW-1:0] pl;
    wire [AW_-1:0] c_a = acc_q[SW-1 -: AW_];
    // the sorter holds {label, brightness}; the sums stay in `acc` until the divider needs them
    localparam TW = LW + BW;
    reg [TW-1:0] cand;  reg cand_ok;
    reg [TW-1:0] top [0:NTOP-1];
    reg [NTOP-1:0] gt;
    integer i;
    // ---- divider: 25-bit numerator (sum * 64), 10-bit denominator, 16-bit quotient
    reg [24:0] num;  reg [9:0] rem, den;  reg [4:0] bitn;  reg axis;  reg [15:0] quo;
    wire [10:0] trial = {rem, num[24]};
    wire        ge = (trial >= {1'b0, den});
    wire [10:0] diff = trial - {1'b0, den};

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= S_GET; {lW, lNW, lN} <= 0; nextl <= 1; full_l <= 0; run_act <= 0; run_new <= 0; run_l <= 0;
            run_s <= 0; ua <= 0; ub <= 0; par_a <= 0; par_we <= 0; par_wa <= 0; par_wd <= 0; acc_ra <= 0; acc_we <= 0;
            acc_wa <= 0; acc_wd <= 0; rowl_we <= 0; rowl_wd <= 0; rowl_wa <= 0; l <= 0; pl <= 0; cand <= 0;
            cand_ok <= 0; gt <= 0; num <= 0; rem <= 0; den <= 0; bitn <= 0; axis <= 0; quo <= 0; star_we <= 0;
            star_idx <= 0; star_x <= 0; star_y <= 0; star_b <= 0; done <= 0; n_stars <= 0; n_comp <= 0; lab_ovf <= 0;
            for (i = 0; i < NTOP; i = i + 1) top[i] <= 0;
        end else begin
            par_we <= 0; acc_we <= 0; rowl_we <= 0; star_we <= 0; done <= 0;
            case (st)
            S_GET: if (ce) st <= S_P0;
            S_P0: begin                      // item registers are stable, label memory is being read
                st <= S_P1;
                if (fst) begin
                    nextl <= 1; full_l <= 0; run_act <= 0; lab_ovf <= 0; {lW, lNW, lN} <= 0;
                end
            end
            S_P1: begin
                if (in_v) begin
                    lNW <= lN; lN <= lNE; lW <= lab;
                    if (px_in) begin rowl_we <= 1; rowl_wa <= px; rowl_wd <= lab; end
                    if (fg && none) begin
                        if (full_l) lab_ovf <= 1;
                        else begin
                            par_we <= 1; par_wa <= nextl; par_wd <= nextl;
                            if (nextl == LMAX) full_l <= 1; else nextl <= nextl + 1'b1;
                        end
                    end
                    if (lab != 0) begin
                        if (!run_act) begin run_act <= 1; run_l <= lab; run_new <= none; end
                    end else if (run_act) begin
                        run_act <= 0;
                        if (run_new) acc_we <= 1;
                    end
                    run_s <= merge(run_act ? run_s : {SW{1'b0}}, pix);     // unused when there is no run
                end
                // loaded in any case, only acc_we depends on the label just found: that decision comes late
                acc_ra <= run_l; acc_wa <= run_l; acc_wd <= run_s;
                ua <= sel; ub <= lNE; par_a <= sel;
                if (!in_v)            st <= ce ? S_P0 : S_GET;     // ce is only possible when p1_fast
                else if (flush_slow)  st <= S_FL0;
                else if (need_union)  st <= S_FAW;
                else if (last)        st <= S_FD0;
                else                  st <= ce ? S_P0 : S_GET;
                if (last) l <= full_l ? LMAX : nextl - 1'b1;
            end
            // add a finished run to its label's statistics
            S_FL0: st <= S_FL1;
            S_FL1: begin acc_we <= 1; acc_wd <= merge(acc_q, acc_wd); st <= last ? S_FD0 : S_GET; end
            // union: follow both labels to their roots, the smaller root wins
            S_FAW: st <= S_FA;
            S_FA: if (par_q == par_a) begin ua <= par_a; par_a <= ub; st <= S_FBW; end
                  else begin par_a <= par_q; st <= S_FAW; end
            S_FBW: st <= S_FB;
            S_FB: if (par_q == par_a) begin ub <= par_a; st <= S_UN; end
                  else begin par_a <= par_q; st <= S_FBW; end
            S_UN: begin
                par_we <= (ua != ub);
                if (ua < ub) begin par_wa <= ub; par_wd <= ua; end else begin par_wa <= ua; par_wd <= ub; end
                st <= S_GET;
            end
            // pass 2: labels high -> low, children first
            S_FD0: begin
                par_a <= l; acc_ra <= l;
                if (l == 0) begin
                    l <= 1; n_comp <= 0;
                    for (i = 0; i < NTOP; i = i + 1) top[i] <= 0;
                    st <= S_SC0;
                end else st <= S_FD1;
            end
            S_FD1: st <= S_FD2;
            S_FD2: begin pl <= par_q; acc_ra <= par_q; acc_wd <= acc_q; st <= (par_q == l) ? S_FD4 : S_FDW; end
            S_FDW: st <= S_FD3;
            S_FD3: begin acc_we <= 1; acc_wa <= pl; acc_wd <= merge(acc_q, acc_wd); st <= S_FD4; end
            S_FD4: begin l <= l - 1'b1; st <= S_FD0; end
            // pass 3: roots in raster order of their first pixel
            S_SC0: begin
                par_a <= l; acc_ra <= l;
                if (full_l ? (l == 0) : (l == nextl)) st <= S_WAIT; else st <= S_SC1;
            end
            S_SC1: st <= S_SC2;
            S_SC2: begin
                cand <= {l, acc_q[BW-1:0]};
                cand_ok <= (par_q == l) && (c_a >= area_min) && (c_a <= area_max) && (acc_q[BW-1:0] != 0);
                for (i = 0; i < NTOP; i = i + 1) gt[i] <= acc_q[BW-1:0] > top[i][BW-1:0];
                st <= S_SC3;
            end
            S_SC3: begin
                if (cand_ok) begin
                    n_comp <= n_comp + 1'b1;
                    for (i = 0; i < NTOP; i = i + 1)
                        if (gt[i]) begin
                            if (i == 0) top[i] <= cand;
                            else        top[i] <= gt[i-1] ? top[i-1] : cand;
                        end
                end
                l <= l + 1'b1; st <= S_SC0;
            end
            S_WAIT: if (sink_idle) begin n_stars <= 0; star_idx <= 0; axis <= 0; st <= S_DR0; end
            // centroids: floor(64 * sum / area)
            S_DR0: begin acc_ra <= top[0][BW +: LW]; st <= S_DR1; end
            S_DR1: st <= S_DV0;
            S_DV0: begin
                den <= acc_q[SW-1 -: AW_]; rem <= 0; quo <= 0; bitn <= 5'd25;
                num <= axis ? {1'b0, acc_q[BW +: YW], 6'd0} : {acc_q[BW+YW +: XW], 6'd0};
                star_b <= top[0][0 +: BW];
                st <= (n_stars == NTOP || top[0][BW-1:0] == 0) ? S_END : S_DV1;
            end
            S_DV1: begin
                rem <= ge ? diff[9:0] : trial[9:0]; num <= {num[23:0], 1'b0}; quo <= {quo[14:0], ge};
                bitn <= bitn - 5'd1;
                if (bitn == 5'd1) st <= S_DV2;
            end
            S_DV2: begin
                axis <= ~axis; st <= axis ? S_DR0 : S_DV0;
                if (!axis) star_x <= quo;
                else begin
                    star_y <= quo; star_we <= 1; star_idx <= n_stars; n_stars <= n_stars + 5'd1;
                    for (i = 0; i < NTOP - 1; i = i + 1) top[i] <= top[i+1];
                    top[NTOP-1] <= 0;
                end
            end
            S_END: begin done <= 1; st <= S_GET; end
            default: st <= S_GET;
            endcase
            if (restart && (st < S_FD0 || st == S_FAW || st == S_FBW)) begin st <= S_GET; run_act <= 0; end
        end
endmodule
