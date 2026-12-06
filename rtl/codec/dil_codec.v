`timescale 1ns / 1ps
// ============================================================================
// Dilithium Coefficient Encode / Decode
// ============================================================================
// Handles all packing-level coefficient transforms for Dilithium:
//
//  enc_mode | Operation          | Bits | Center     | Encode formula
//  ---------+--------------------+------+------------+----------------------------
//     0     | t0  (Power2Round)  |  13  | 4096       | 4096 + t1*8192 - r
//     1     | t1  (Power2Round)  |  10  | —          | (r + 4095) >> 13
//     2     | s   (eta = 2)      |   3  | 2          | self-inverse centering
//     3     | s   (eta = 4)      |   4  | 4          | self-inverse centering
//     4     | w1  (6-bit, lv2)   |   6  | — (ident.) | passthrough
//     5     | w1  (4-bit, lv3/5) |   4  | — (ident.) | passthrough
//     6     | z   (gamma1=2^17)  |  18  | 131072     | self-inverse centering
//     7     | z   (gamma1=2^19)  |  20  | 524288     | self-inverse centering
//
// For self-inverse modes (s, z): encode == decode (same formula).
// For t0: encode uses Power2Round; decode uses centering around 4096.
// For t1: encode = right-shift; decode = left-shift.
// For w1: identity in both directions.
//
// Processes 256 coefficients, 1 per cycle.
// q = 8 380 417
// ============================================================================

module dil_codec (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [2:0]  enc_mode,       // see table above
    input  wire        direction,      // 0 = encode, 1 = decode
    output wire        busy,
    output reg         done,
    // coefficient I/O — 23-bit
    input  wire [22:0] din,
    input  wire        din_valid,
    output reg         din_next,
    output reg  [22:0] dout,
    output reg         dout_valid,
    output wire [7:0]  coeff_idx
);

    /* ---------- constants ---------- */
    localparam [22:0] Q         = 23'd8380417;
    localparam [22:0] T0_C      = 23'd4096;       // 1 << 12
    localparam [22:0] ETA2      = 23'd2;
    localparam [22:0] ETA4      = 23'd4;
    localparam [22:0] GAMMA1_17 = 23'd131072;     // 1 << 17
    localparam [22:0] GAMMA1_19 = 23'd524288;     // 1 << 19

    localparam M_T0    = 3'd0,
               M_T1    = 3'd1,
               M_S_E2  = 3'd2,
               M_S_E4  = 3'd3,
               M_W1_6  = 3'd4,
               M_W1_4  = 3'd5,
               M_Z_18  = 3'd6,
               M_Z_20  = 3'd7;

    /* ---------- FSM ---------- */
    localparam S_IDLE = 2'd0,
               S_RUN  = 2'd1,
               S_DONE = 2'd2;
    reg [1:0] state;
    reg [7:0] cnt;

    assign busy      = (state != S_IDLE);
    assign coeff_idx = cnt;

    /* ---------- t1 intermediate (used by t0 and t1 encode) ---------- */
    wire [22:0] t1_enc = (din + 23'd4095) >> 13;   // Power2Round high

    /* ---------- combinational result ---------- */
    reg [22:0] result_comb;

    always @(*) begin
        result_comb = 23'd0;

        case (enc_mode)
        /* ---- t0 ---- */
        M_T0: begin
            if (direction == 1'b0) begin
                // Encode: 4096 + t1*8192 - din
                // Always in [0, 8191] for valid coefficients
                result_comb = T0_C + (t1_enc << 13) - din;
            end else begin
                // Decode: centering around 4096
                if (din > T0_C)
                    result_comb = Q - din + T0_C;
                else
                    result_comb = T0_C - din;
            end
        end

        /* ---- t1 ---- */
        M_T1: begin
            if (direction == 1'b0)
                result_comb = t1_enc;           // 10-bit value
            else
                result_comb = din << 13;        // reconstruct t1*2^13
        end

        /* ---- s, eta=2 (self-inverse) ---- */
        M_S_E2: begin
            if (din > ETA2)
                result_comb = ETA2 + Q - din;
            else
                result_comb = ETA2 - din;
        end

        /* ---- s, eta=4 (self-inverse) ---- */
        M_S_E4: begin
            if (din > ETA4)
                result_comb = ETA4 + Q - din;
            else
                result_comb = ETA4 - din;
        end

        /* ---- w1, 6-bit / 4-bit (identity) ---- */
        M_W1_6, M_W1_4: begin
            result_comb = din;
        end

        /* ---- z, gamma1 = 2^17 (self-inverse) ---- */
        M_Z_18: begin
            if (din > GAMMA1_17)
                result_comb = GAMMA1_17 + Q - din;
            else
                result_comb = GAMMA1_17 - din;
        end

        /* ---- z, gamma1 = 2^19 (self-inverse) ---- */
        M_Z_20: begin
            if (din > GAMMA1_19)
                result_comb = GAMMA1_19 + Q - din;
            else
                result_comb = GAMMA1_19 - din;
        end

        default: result_comb = din;
        endcase
    end

    /* ---------- FSM ---------- */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            cnt        <= 8'd0;
            done       <= 1'b0;
            din_next   <= 1'b0;
            dout       <= 23'd0;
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
