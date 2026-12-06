`timescale 1ns / 1ps
// ============================================================================
// Kyber Compress / Decompress — per-coefficient streaming module
// ============================================================================
// Compress_q(x, d) = floor(((x << d) + q/2) / q) & ((1<<d)-1)
//   Hardware: Barrett multiply  floor(shifted * V >> 26)  then mask
// Decompress_q(y, d) = floor((q * y + 2^(d-1)) / 2^d)
//
// q = 3329,  V = 20159 = ceil(2^26 / 3329)
// Supported d values: 1, 4, 5, 10, 11
// Processes 256 coefficients, 1 per cycle (+ feeder gap).
// ============================================================================

module kyber_compress (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [3:0]  d_val,       // compression parameter d
    input  wire        mode,        // 0 = compress, 1 = decompress
    output wire        busy,
    output reg         done,
    // coefficient input  — 12-bit in both directions
    input  wire [11:0] din,
    input  wire        din_valid,
    output reg         din_next,
    // coefficient output — 12-bit (compressed: lower d bits valid)
    output reg  [11:0] dout,
    output reg         dout_valid,
    output wire [7:0]  coeff_idx
);

    /* ---------- constants ---------- */
    localparam [11:0] Q   = 12'd3329;
    localparam [11:0] Q_H = 12'd1664;      // floor(q/2)
    localparam [14:0] V   = 15'd20159;     // ceil(2^26 / q)

    /* ---------- FSM ---------- */
    localparam S_IDLE = 2'd0,
               S_RUN  = 2'd1,
               S_DONE = 2'd2;
    reg [1:0] state;
    reg [7:0] cnt;

    assign busy      = (state != S_IDLE);
    assign coeff_idx = cnt;

    /* ================================================================ */
    /*  Compress path                                                   */
    /*  shifted  = (din << d) + 1664           max 6 817 408  (23 bit)  */
    /*  product  = shifted * 20159             max ~137.4 G   (38 bit)  */
    /*  quotient = product[37:26]              max 2048       (12 bit)  */
    /*  result   = quotient & mask(d)                                   */
    /* ================================================================ */
    wire [22:0] shifted = ({11'd0, din} << d_val) + {11'd0, Q_H};

    wire [37:0] product = {15'd0, shifted} * {23'd0, V};

    wire [11:0] quotient = product[37:26];

    reg  [11:0] comp_mask;
    always @(*) begin
        case (d_val)
            4'd1:    comp_mask = 12'h001;
            4'd4:    comp_mask = 12'h00F;
            4'd5:    comp_mask = 12'h01F;
            4'd10:   comp_mask = 12'h3FF;
            4'd11:   comp_mask = 12'h7FF;
            default: comp_mask = 12'hFFF;
        endcase
    end

    wire [11:0] comp_result = quotient & comp_mask;

    /* ================================================================ */
    /*  Decompress path                                                 */
    /*  dmul     = q * din                     max 6 814 463  (23 bit)  */
    /*  drounded = dmul + 2^(d-1)                                       */
    /*  result   = drounded >> d                               (12 bit) */
    /* ================================================================ */
    wire [22:0] dmul = {11'd0, Q} * {11'd0, din};

    reg  [22:0] round_add;
    always @(*) begin
        case (d_val)
            4'd1:    round_add = 23'd1;       // 1 << 0
            4'd4:    round_add = 23'd8;       // 1 << 3
            4'd5:    round_add = 23'd16;      // 1 << 4
            4'd10:   round_add = 23'd512;     // 1 << 9
            4'd11:   round_add = 23'd1024;    // 1 << 10
            default: round_add = 23'd0;
        endcase
    end

    wire [22:0] drounded = dmul + round_add;
    wire [11:0] decomp_result = drounded >> d_val;

    /* ---------- output mux ---------- */
    wire [11:0] result_comb = mode ? decomp_result : comp_result;

    /* ---------- FSM ---------- */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            cnt        <= 8'd0;
            done       <= 1'b0;
            din_next   <= 1'b0;
            dout       <= 12'd0;
            dout_valid <= 1'b0;
        end else begin
            done       <= 1'b0;
            dout_valid <= 1'b0;
            din_next   <= 1'b0;

            case (state)
            S_IDLE: begin
                if (start) begin
                    state <= S_RUN;
                    cnt   <= 8'd0;
                end
            end
            S_RUN: begin
                // Guard with !din_next: after asserting din_next the
                // feeder needs one cycle to deassert din_valid, so we
                // must not re-process the stale data on that cycle.
                if (din_valid && !din_next) begin
                    dout       <= result_comb;
                    dout_valid <= 1'b1;
                    din_next   <= 1'b1;
                    if (cnt == 8'd255)
                        state <= S_DONE;
                    else
                        cnt <= cnt + 8'd1;
                end
            end
            S_DONE: begin
                done  <= 1'b1;
                state <= S_IDLE;
            end
            endcase
        end
    end

endmodule
