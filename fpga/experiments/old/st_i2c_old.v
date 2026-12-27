// I2C master for the MT9V034 two-wire bus: 8-bit register address, 16-bit data (MSB byte first).
//   write: S dev+W reg D[15:8] D[7:0] P          read: S dev+W reg Sr dev+R D[15:8](ACK) D[7:0](NACK) P
// The sensor never stretches the clock. Outputs are open drain: *_low = 1 pulls the line down.
module st_i2c_old #(
    parameter QDIV = 250              // clk cycles per quarter bit: 100 MHz / (4 * 250) = 100 kHz
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,         // ignored while busy
    input  wire        rd,
    input  wire [6:0]  dev,
    input  wire [7:0]  regad,
    input  wire [15:0] wdata,
    output reg         busy,
    output reg         nack,          // last transfer was not acknowledged
    output reg  [15:0] rdata,
    output reg         scl_low,
    output reg         sda_low,
    input  wire        sda_i
);
    localparam [2:0] IDLE = 0, STA = 1, BITS = 2, RSTA = 3, STO = 4;
    reg [2:0]  st;
    reg [15:0] div;
    reg [1:0]  ph;                    // quarter of the bit
    reg [3:0]  bitn;                  // 0..7 data (MSB first), 8 acknowledge
    reg [2:0]  byten;
    reg [7:0]  sh;
    reg        rd_l;
    reg [6:0]  dev_l; reg [7:0] reg_l; reg [15:0] dat_l;
    (* ASYNC_REG = "TRUE" *) reg [1:0] sda_s;
    wire tick = (div == QDIV - 1);
    wire rx_byte = rd_l && (byten >= 3'd3);
    wire last    = rd_l ? (byten == 3'd4) : (byten == 3'd3);
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= IDLE; div <= 0; ph <= 0; bitn <= 0; byten <= 0; sh <= 0; rd_l <= 0; dev_l <= 0; reg_l <= 0; dat_l <= 0;
            busy <= 0; nack <= 0; rdata <= 0; scl_low <= 0; sda_low <= 0; sda_s <= 2'b11;
        end else begin
            sda_s <= {sda_s[0], sda_i};
            if (st == IDLE) begin
                div <= 0; ph <= 0;
                if (start) begin
                    busy <= 1; nack <= 0; rd_l <= rd; dev_l <= dev; reg_l <= regad; dat_l <= wdata; st <= STA;
                end
            end else begin
                div <= tick ? 16'd0 : div + 16'd1;
                if (tick) begin
                    ph <= ph + 2'd1;
                    case (st)
                    STA: case (ph)                                  // SDA falls while SCL is high
                        2'd1: sda_low <= 1;
                        2'd3: begin scl_low <= 1; sh <= {dev_l, 1'b0}; bitn <= 0; byten <= 0; st <= BITS; end
                        default: ;
                    endcase
                    BITS: case (ph)
                        2'd0: sda_low <= (bitn == 4'd8) ? (rx_byte && !last) : (rx_byte ? 1'b0 : ~sh[7]);
                        2'd1: scl_low <= 0;
                        2'd2: begin                                  // middle of SCL high
                            if (bitn == 4'd8) begin if (!rx_byte && sda_s[1]) nack <= 1; end
                            else if (rx_byte) rdata <= {rdata[14:0], sda_s[1]};
                        end
                        default: begin
                            scl_low <= 1; sh <= {sh[6:0], 1'b0}; bitn <= bitn + 4'd1;
                            if (bitn == 4'd8) begin
                                bitn <= 0; byten <= byten + 3'd1;
                                if (nack || last) st <= STO;
                                else if (rd_l && byten == 3'd1) st <= RSTA;
                                else case (byten)
                                    3'd0: sh <= reg_l;
                                    3'd1: sh <= dat_l[15:8];
                                    default: sh <= dat_l[7:0];
                                endcase
                            end
                        end
                    endcase
                    RSTA: case (ph)
                        2'd0: sda_low <= 0;
                        2'd1: scl_low <= 0;
                        2'd2: sda_low <= 1;
                        default: begin scl_low <= 1; sh <= {dev_l, 1'b1}; st <= BITS; end
                    endcase
                    STO: case (ph)
                        2'd0: sda_low <= 1;
                        2'd1: scl_low <= 0;
                        2'd2: sda_low <= 0;
                        default: begin busy <= 0; st <= IDLE; end
                    endcase
                    default: st <= IDLE;
                    endcase
                end
            end
        end
endmodule
