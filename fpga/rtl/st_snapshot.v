// Copies four consecutive rows of the pixel stream into one block RAM, so the PS can collect a picture of a static
// scene over many frames (focus, wiring and exposure checks) without a frame buffer.
module st_snapshot #(
    parameter W = 752
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,         // take the four rows from `row` of the next frame that starts
    input  wire [8:0]  row,
    output reg         busy,
    input  wire        px_v,          // pixel accepted by the pipeline
    input  wire        px_sof,
    input  wire [7:0]  px,
    input  wire [9:0]  raddr,         // words; the rows are stored back to back from word 0
    output reg  [31:0] rdata
);
    localparam [9:0] LASTX = W - 1, LASTW = W - 1;      // 4 rows of W pixels = W words
    reg        v, sof;  reg [7:0] d;                    // registered tap: no load on the pipeline's handshake
    reg        live;                                    // inside the wanted frame
    reg [9:0]  x, waddr;  reg [8:0] y;  reg [23:0] sh;
    wire [9:0] cx = sof ? 10'd0 : x;
    wire [8:0] cy = sof ? 9'd0 : y;
    wire       take = v && busy && (sof || live) && (cy >= row) && (cy < row + 9'd4);
    wire       we = take && (cx[1:0] == 2'd3);
    (* ram_style = "block" *) reg [31:0] mem [0:1023];
    always @(posedge clk) begin
        if (we) mem[waddr] <= {d, sh};
        rdata <= mem[raddr];
    end
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            v <= 0; sof <= 0; d <= 0; live <= 0; x <= 0; y <= 0; waddr <= 0; sh <= 0; busy <= 0;
        end else begin
            v <= px_v; sof <= px_sof; d <= px;
            if (start) begin busy <= 1; live <= 0; waddr <= 0; end
            else if (v) begin
                if (cx == LASTX) begin x <= 0; y <= cy + 9'd1; end
                else begin x <= cx + 10'd1; y <= cy; end
                if (sof) begin live <= busy; waddr <= 0; end       // a frame cut short starts the copy over
                if (take) sh <= {d, sh[23:8]};
                if (we) begin
                    waddr <= waddr + 10'd1;
                    if (waddr == LASTW) begin busy <= 0; live <= 0; end
                end
            end
        end
endmodule
