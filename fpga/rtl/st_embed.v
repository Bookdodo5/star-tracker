// Star-graph embedding of one frame, written as a fixed-length 64-word packet.
//
// Nodes:    the (up to 20) brightest stars.
// Edges:    angular distance between every pair of the 16 brightest, from the pinhole model:
//               v = (cx-x, cy-y, f),  angle = atan2(|v1 x v2|, v1 . v2)
//           computed with a CORDIC, so no square root, division or arccosine is needed.
// Patterns: every star is linked to its first four fainter neighbours (brightness order) within `radius`.
//           star + 3 of those neighbours = one tetrad. All stars give their first tetrad, then all give their
//           second, ... until 10 are found. This mirrors how identifier/tools/export_tetra_db.py builds the
//           database (anchor + its brightest fainter neighbours inside the gather radius), which is why ten are
//           enough. Each tetrad carries the TETRA feature: five shortest edges / longest edge, 16 bit.
//
// Packet (little-endian 32-bit words):
//   0      A57A0000 | frame number[15:0]
//   1      time of the frame's first pixel [us]
//   2      [4:0] stars  [11:8] tetrads  [12] label overflow  [13] pixel FIFO overflow  [31:16] accepted components
//   3      sum of all other words (mod 2^32)
//   4..33  ten groups of {y0,x0} {y1,x1} {b1,b0}: x,y in 1/64 pixel, b = summed gray / 2; unused slots are 0
//   34..63 ten tetrads of {f0, d c b a} {f2,f1} {f4,f3}: 4-bit star indices, features ascending; unused = 0
module st_embed (
    input  wire        clk,
    input  wire        rst_n,
    // configuration
    input  wire [15:0] cx, cy,        // principal point, Q10.6 pixels
    input  wire [19:0] focal,         // focal length, Q14.6 pixels
    input  wire [26:0] radius,        // neighbour radius, 2^-26 rad
    // star list
    output wire        idle,
    input  wire        star_we,
    input  wire [4:0]  star_idx,
    input  wire [15:0] star_x, star_y,
    input  wire [16:0] star_b,
    input  wire        start,
    input  wire [4:0]  n_stars,
    input  wire [9:0]  n_comp,
    input  wire        lab_ovf, fifo_ovf,
    input  wire [15:0] frame_no,
    input  wire [31:0] frame_us,
    // packet memory
    output reg         pk_we,
    output reg  [5:0]  pk_addr,
    output reg  [31:0] pk_data,
    output reg         pk_done
);
    localparam [4:0] I_IDLE = 0, I_EN = 1, I_M0 = 2, I_M1 = 3, I_M2 = 4, I_M3 = 5, I_M4 = 6, I_CU = 7, I_C0 = 8,
                     I_C1 = 9, I_C2 = 10, I_EW = 11, I_TN = 12, I_TR = 13, I_TS = 14, I_TD = 15, I_TQ = 16, I_TW = 17,
                     I_ST = 18, I_HD = 19, I_FIN = 20, I_DV = 21, I_LD = 22, I_CS = 23;
    reg [4:0] st;
    assign idle = (st == I_IDLE);

    // ---- star table
    (* ram_style = "distributed" *) reg [48:0] stars [0:31];    // {b, y, x}
    reg  [4:0]  sa;
    wire [48:0] sq = stars[sa];
    always @(posedge clk) if (star_we) stars[star_idx] <= {star_b, star_y, star_x};

    reg [4:0]  n;  reg [3:0] n16m1;              // stars, min(stars,16) - 1
    reg [9:0]  ncomp; reg lov, fov; reg [15:0] fno; reg [31:0] fus;

    // ---- edges, indexed {i, j} with i < j
    (* ram_style = "distributed" *) reg [26:0] edges [0:255];
    reg  [7:0]  ea;   wire [26:0] eq = edges[ea];
    reg         ewe;  reg [7:0] ewa;  reg [26:0] ewd;
    always @(posedge clk) if (ewe) edges[ewa] <= ewd;
    // neighbour lists: a count and four 4-bit indices per star. The edges of star i come one after another, so its
    // list is collected in one register and stored when the last edge is done.
    (* ram_style = "distributed" *) reg [18:0] nbr [0:15];
    reg [15:0] nl;  reg [2:0] nc;
    reg        nwe; reg [3:0] nwa;  reg [18:0] nwd;
    always @(posedge clk) if (nwe) nbr[nwa] <= nwd;

    // ---- shared multiplier: 44 x 21 signed, 4 register stages
    reg  signed [43:0] ma, ma1;  reg signed [20:0] mb, mb1;
    reg  signed [64:0] mp0, mp;
    always @(posedge clk) begin ma1 <= ma; mb1 <= mb; mp0 <= ma1 * mb1; mp <= mp0; end

    // ---- vectors of the current pair
    reg [3:0] i, j;
    reg signed [16:0] xi, yi, xj, yj;
    wire signed [20:0] f = {1'b0, focal};
    reg [3:0] op;                                // product being started
    reg [3:0] wt;
    reg signed [43:0] cr_x, cr_y, cr_z, dt;      // cross and dot product

    // ---- CORDIC (vectoring). 26 iterations, three clocks each.
    localparam signed [20:0] K1 = 21'sd107922;   // CORDIC gain     1.646760 * 2^16
    localparam signed [20:0] K2 = 21'sd177722;   // gain squared    2.711819 * 2^16
    reg signed [47:0] cxr, cyr, sxr, syr;        // the two shifted values share one barrel shifter
    reg        shy;
    wire signed [47:0] sh = (shy ? cyr : cxr) >>> it;
    reg signed [28:0] cz;
    reg [4:0]  it;
    reg [1:0]  pass;                             // 0: |cx,cy|  1: |.,cz|  2: angle
    function [26:0] atn(input [4:0] k);          // atan(2^-k) * 2^26
        case (k)
        5'd0: atn = 27'd52707179;
        5'd1: atn = 27'd31114864;
        5'd2: atn = 27'd16440240;
        5'd3: atn = 27'd8345322;
        5'd4: atn = 27'd4188855;
        5'd5: atn = 27'd2096470;
        5'd6: atn = 27'd1048491;
        5'd7: atn = 27'd524277;
        5'd8: atn = 27'd262143;
        5'd9: atn = 27'd131072;
        5'd10: atn = 27'd65536;
        5'd11: atn = 27'd32768;
        5'd12: atn = 27'd16384;
        5'd13: atn = 27'd8192;
        5'd14: atn = 27'd4096;
        5'd15: atn = 27'd2048;
        5'd16: atn = 27'd1024;
        5'd17: atn = 27'd512;
        5'd18: atn = 27'd256;
        5'd19: atn = 27'd128;
        5'd20: atn = 27'd64;
        5'd21: atn = 27'd32;
        5'd22: atn = 27'd16;
        5'd23: atn = 27'd8;
        5'd24: atn = 27'd4;
        5'd25: atn = 27'd2;
        default: atn = 27'd0;
        endcase
    endfunction
    function signed [47:0] abs48(input signed [47:0] v); abs48 = v[47] ? -v : v; endfunction

    // ---- tetrads
    reg [1:0]  rnd;                              // which 3 of the 4 neighbours
    reg [3:0]  ta;  reg [3:0] nt;                // anchor, tetrads found
    reg [15:0] nbs; reg [2:0] nbn;
    reg [3:0]  t [0:3];
    reg [26:0] e [0:5];
    reg [2:0]  k;
    reg [2:0]  sp;                               // sort pass
    reg [15:0] feat [0:4];
    // divider: floor((2 * e * 65535 + emax) / (2 * emax))
    reg [44:0] num; reg [28:0] rem; reg [5:0] bitn; reg [15:0] quo;
    wire [28:0] trial = {rem[27:0], num[44]};
    wire [28:0] den   = {1'b0, e[5], 1'b0};
    wire        ge    = (trial >= den);
    wire [43:0] e2x   = {e[k], 17'd0} - {16'd0, e[k], 1'b0};     // 2 * e * 65535 = e * 2^17 - 2e

    reg [31:0] sum;
    reg [5:0]  wa;                               // next packet word
    reg [1:0]  wk;
    reg [3:0]  grp;
    reg [16:0] b0;
    wire near = !cz[28] && cz[26:0] <= radius && !nc[2];     // the edge just measured is a neighbour, list not full
    integer q;

    task put(input [5:0] a, input [31:0] d);
        begin pk_we <= 1; pk_addr <= a; pk_data <= d; sum <= sum + d; end
    endtask
    function [3:0] nb(input [15:0] v, input [1:0] s); nb = v[4*s +: 4]; endfunction

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= I_IDLE; sa <= 0; n <= 0; n16m1 <= 0; ncomp <= 0; lov <= 0; fov <= 0; fno <= 0; fus <= 0; ea <= 0; ewe <= 0;
            ewa <= 0; ewd <= 0; ma <= 0; mb <= 0; i <= 0; j <= 0; xi <= 0; yi <= 0; xj <= 0; yj <= 0; op <= 0; wt <= 0;
            cr_x <= 0; cr_y <= 0; cr_z <= 0; dt <= 0; cxr <= 0; cyr <= 0; sxr <= 0; syr <= 0; cz <= 0; it <= 0; pass <= 0;
            rnd <= 0; ta <= 0; nt <= 0; nbs <= 0; nbn <= 0; k <= 0; sp <= 0; num <= 0; rem <= 0; bitn <= 0; quo <= 0;
            sum <= 0; wa <= 0; wk <= 0; grp <= 0; b0 <= 0; pk_we <= 0; pk_addr <= 0; pk_data <= 0; pk_done <= 0;
            nl <= 0; nc <= 0; nwe <= 0; nwa <= 0; nwd <= 0; shy <= 0;
            for (q = 0; q < 6; q = q + 1) e[q] <= 0;
            for (q = 0; q < 5; q = q + 1) feat[q] <= 0;
            for (q = 0; q < 4; q = q + 1) t[q] <= 0;
        end else begin
            pk_we <= 0; pk_done <= 0; ewe <= 0; nwe <= 0;
            case (st)
            I_IDLE: if (start) begin
                n <= n_stars; ncomp <= n_comp; lov <= lab_ovf; fov <= fifo_ovf; fno <= frame_no; fus <= frame_us;
                n16m1 <= (n_stars > 5'd16) ? 4'd15 : n_stars[3:0] - 4'd1;
                nl <= 0; nc <= 0;
                sum <= 0; wa <= 6'd4; grp <= 0; wk <= 0; sa <= 0; nt <= 0; rnd <= 0; ta <= 0;
                st <= I_ST;
            end
            // ------------------------------------------------ star slots
            I_ST: begin
                sa <= sa + 5'd1;
                wk <= wk + 2'd1;
                case (wk)
                2'd0: begin put(wa, (sa < n) ? sq[31:0] : 32'd0); b0 <= (sa < n) ? sq[48:32] : 17'd0; end
                2'd1: begin put(wa, (sa < n) ? sq[31:0] : 32'd0);
                            quo <= (sa < n) ? sq[48:33] : 16'd0; sa <= sa; end
                default: begin
                    put(wa, {quo, b0[16:1]}); sa <= sa + 5'd1; wk <= 0; grp <= grp + 4'd1;
                    if (grp == 4'd9) begin i <= 0; j <= 4'd1; sa <= 0; st <= (n < 5'd4) ? I_TN : I_LD; end
                end
                endcase
                wa <= wa + 6'd1;
            end
            // ------------------------------------------------ edge (i, j)
            I_LD: begin                                       // sa = i
                xi <= $signed({1'b0, cx}) - $signed({1'b0, sq[15:0]});
                yi <= $signed({1'b0, cy}) - $signed({1'b0, sq[31:16]});
                sa <= {1'b0, j}; st <= I_EN;
            end
            I_EN: begin
                xj <= $signed({1'b0, cx}) - $signed({1'b0, sq[15:0]});
                yj <= $signed({1'b0, cy}) - $signed({1'b0, sq[31:16]});
                op <= 0; st <= I_M0;
            end
            I_M0: begin                                       // start product `op`
                case (op)
                4'd0: begin ma <= yi - yj; mb <= f; end       // cross.x = f (yi - yj)
                4'd1: begin ma <= xj - xi; mb <= f; end       // cross.y = f (xj - xi)
                4'd2: begin ma <= xi; mb <= yj; end           // cross.z = xi yj - xj yi
                4'd3: begin ma <= xj; mb <= yi; end
                4'd4: begin ma <= xi; mb <= xj; end           // dot     = xi xj + yi yj + f f
                4'd5: begin ma <= yi; mb <= yj; end
                4'd6: begin ma <= f;  mb <= f; end
                4'd7: begin ma <= cr_z; mb <= K1; end         // match the gain of CORDIC pass 0
                default: begin ma <= dt; mb <= K2; end        // match the gain of passes 0 and 1
                endcase
                wt <= 4'd4; st <= I_M1;
            end
            I_M1: begin wt <= wt - 4'd1; if (wt == 4'd1) st <= I_M2; end
            I_M2: begin
                case (op)
                4'd0: cr_x <= mp[43:0];
                4'd1: cr_y <= mp[43:0];
                4'd2: cr_z <= mp[43:0];
                4'd3: cr_z <= cr_z - mp[43:0];
                4'd4: dt <= mp[43:0];
                4'd5, 4'd6: dt <= dt + mp[43:0];
                4'd7: cr_z <= mp[59:16];
                default: dt <= mp[59:16];
                endcase
                op <= op + 4'd1; pass <= 0;
                st <= (op == 4'd8) ? I_CU : I_M0;
            end
            // cordic: load, iterate, unload
            I_CU: begin
                it <= 0; cz <= 0;
                case (pass)
                2'd0: begin cxr <= abs48({{4{cr_x[43]}}, cr_x}); cyr <= {{4{cr_y[43]}}, cr_y}; end
                2'd1: begin cyr <= {{4{cr_z[43]}}, cr_z}; end                 // cxr already holds pass 0
                default: begin cyr <= cxr; cxr <= {{4{dt[43]}}, dt}; end
                endcase
                st <= I_C0;
            end
            I_C0: begin sxr <= sh; shy <= 1; st <= I_CS; end
            I_CS: begin syr <= sh; shy <= 0; st <= I_C1; end
            I_C1: begin
                if (cyr[47]) begin cxr <= cxr - syr; cyr <= cyr + sxr; cz <= cz - $signed({2'b00, atn(it)}); end
                else         begin cxr <= cxr + syr; cyr <= cyr - sxr; cz <= cz + $signed({2'b00, atn(it)}); end
                it <= it + 5'd1;
                st <= (it == 5'd25) ? I_C2 : I_C0;
            end
            I_C2: begin
                pass <= pass + 2'd1;
                st <= (pass == 2'd2) ? I_EW : I_CU;
            end
            I_EW: begin
                ewe <= 1; ewa <= {i, j}; ewd <= cz[28] ? 27'd0 : cz[26:0];
                if (near) begin nl[4*nc[1:0] +: 4] <= j; nc <= nc + 3'd1; end
                if (j == n16m1) begin
                    nwe <= 1; nwa <= i; nwd <= {nc + {2'd0, near}, nl};
                    if (near) nwd[4*nc[1:0] +: 4] <= j;
                    nl <= 0; nc <= 0;
                    i <= i + 4'd1; j <= i + 4'd2; sa <= {1'b0, i} + 5'd1; end
                else begin j <= j + 4'd1; sa <= {1'b0, i}; end
                st <= (j == n16m1 && i + 4'd1 == n16m1) ? I_TN : I_LD;
            end
            // ------------------------------------------------ choose the next tetrad
            I_TN: begin
                // stars without fainter ones have no list (the memory holds an old frame's there)
                nbs <= nbr[ta][15:0]; nbn <= (n >= 5'd4 && ta < n16m1) ? nbr[ta][18:16] : 3'd0; t[0] <= ta;
                st <= (nt == 4'd10) ? I_HD : I_TR;
            end
            I_TR: begin
                case (rnd)
                2'd0:    begin t[1] <= nb(nbs, 0); t[2] <= nb(nbs, 1); t[3] <= nb(nbs, 2); end
                2'd1:    begin t[1] <= nb(nbs, 0); t[2] <= nb(nbs, 1); t[3] <= nb(nbs, 3); end
                2'd2:    begin t[1] <= nb(nbs, 0); t[2] <= nb(nbs, 2); t[3] <= nb(nbs, 3); end
                default: begin t[1] <= nb(nbs, 1); t[2] <= nb(nbs, 2); t[3] <= nb(nbs, 3); end
                endcase
                k <= 0;
                ta <= ta + 4'd1;
                if (ta == 4'd15) rnd <= rnd + 2'd1;
                if (nbn >= ((rnd == 0) ? 3'd3 : 3'd4)) st <= I_TS;
                else st <= (ta == 4'd15 && rnd == 2'd3) ? I_HD : I_TN;
            end
            // read the six edges, shifting them through e[]
            I_TS: begin
                case (k)
                3'd0: ea <= {t[0], t[1]};
                3'd1: ea <= {t[0], t[2]};
                3'd2: ea <= {t[0], t[3]};
                3'd3: ea <= {t[1], t[2]};
                3'd4: ea <= {t[1], t[3]};
                default: ea <= {t[2], t[3]};
                endcase
                for (q = 0; q < 5; q = q + 1) e[q] <= e[q+1];
                e[5] <= eq;                                    // the first of seven falls out again
                k <= k + 3'd1; sp <= 0;
                if (k == 3'd6) begin k <= 0; st <= I_TD; end
            end
            // bubble sort, ascending, with one comparator: e[] is a ring, each step sends the smaller of e[0], e[1] to
            // the tail and keeps the larger; the sixth step of a pass sends the largest after them
            I_TD: begin
                for (q = 1; q < 5; q = q + 1) e[q] <= e[q+1];
                if (k == 3'd5 || e[0] <= e[1]) begin e[5] <= e[0]; e[0] <= e[1]; end
                else e[5] <= e[1];
                k <= k + 3'd1;
                if (k == 3'd5) begin
                    k <= 0; sp <= sp + 3'd1;
                    if (sp == 3'd4) st <= I_TQ;
                end
            end
            I_TQ: begin
                num <= {1'b0, e2x} + {18'd0, e[5]}; rem <= 0; quo <= 0; bitn <= 6'd45;
                st <= (e[5] == 0) ? ((ta == 0 && rnd == 0) ? I_HD : I_TN) : I_DV;
            end
            I_DV: begin
                rem <= ge ? trial - den : trial; num <= {num[43:0], 1'b0}; quo <= {quo[14:0], ge};
                bitn <= bitn - 6'd1;
                if (bitn == 6'd1) begin
                    feat[k] <= {quo[14:0], ge}; k <= k + 3'd1; wk <= 0;
                    st <= (k == 3'd4) ? I_TW : I_TQ;
                end
            end
            I_TW: begin
                wk <= wk + 2'd1; wa <= wa + 6'd1;
                case (wk)
                2'd0: put(wa, {feat[0], t[3], t[2], t[1], t[0]});
                2'd1: put(wa, {feat[2], feat[1]});
                default: begin
                    put(wa, {feat[4], feat[3]}); nt <= nt + 4'd1;
                    st <= (ta == 0 && rnd == 0) ? I_HD : I_TN;        // all rounds used up
                end
                endcase
            end
            // ------------------------------------------------ clear unused tetrads, then the header
            I_HD: begin
                if (wa != 6'd0 && wa >= 6'd4) begin put(wa, 32'd0); wa <= wa + 6'd1; end
                else begin
                    wa <= wa + 6'd1;
                    case (wa[1:0])
                    2'd0: put(6'd0, {16'hA57A, fno});
                    2'd1: put(6'd1, fus);
                    2'd2: put(6'd2, {6'd0, ncomp, 2'd0, fov, lov, nt, 3'd0, n});
                    default: begin pk_we <= 1; pk_addr <= 6'd3; pk_data <= sum; st <= I_FIN; end
                    endcase
                end
            end
            I_FIN: begin pk_done <= 1; st <= I_IDLE; end
            default: st <= I_IDLE;
            endcase
        end
endmodule
