`timescale 1ns / 1ps
// ===========================================================================
// kyber_parse.v — Kyber A-matrix rejection sampler (Parse)
// FIPS 203 Algorithm 7: SampleNTT  (nee "Parse" in round-3 Kyber)
//
// Consumes 32-bit SHAKE-128 squeeze words, produces 256 coefficients in
// [0, q-1] where q = 3329.
//
// Algorithm (from byte stream B):
//   Loop over consecutive 3-byte groups (b0, b1, b2):
//     d1 = b0  + 256 * (b1 mod 16)   = {b1[3:0], b0}    (12-bit)
//     d2 = b1/16 + 16 * b2           = {b2, b1[7:4]}     (12-bit)
//     if d1 < 3329: accept d1
//     if d2 < 3329: accept d2
//   Until 256 coefficients collected.
//
// Architecture:
//   Byte shift-register (64-bit, max ~8 bytes in flight).  When >= 3 bytes
//   available, extract d1 and d2 in separate clock cycles (TEST1 / TEST2).
//   When < 3 bytes, fetch next 32-bit word from SHAKE.  Two candidates
//   tested per 3-byte group.
// ===========================================================================

module kyber_parse (
    input  wire        clk,
    input  wire        rst_n,
    // Control
    input  wire        start,       // pulse: begin sampling
    output wire        busy,
    output reg         done,
    // SHAKE-128 squeeze port (consumer side)
    input  wire [31:0] din,         // keccak_top.dout
    input  wire        din_valid,   // keccak_top.dout_valid
    output reg         din_next,    // keccak_top.dout_next (pulse)
    // Coefficient output
    output reg  [11:0] coeff,       // unsigned [0, 3328]
    output reg         coeff_valid,
    output wire  [7:0] coeff_idx    // 0 .. 255
);

// Kyber modulus
localparam [11:0] Q = 12'd3329;

// FSM states
localparam S_IDLE  = 2'd0,
           S_TEST1 = 2'd1,   // test candidate d1
           S_TEST2 = 2'd2,   // test candidate d2
           S_DONE  = 2'd3;

reg  [1:0]  state;
reg  [63:0] sr;             // byte shift-register
reg  [3:0]  sr_bytes;       // valid bytes in sr (0..8)
reg  [7:0]  cnt;            // accepted coefficients (0..255)
reg  [7:0]  coeff_idx_r;    // registered index — captures cnt BEFORE increment

assign busy      = (state != S_IDLE);
assign coeff_idx = coeff_idx_r;

// ---------------------------------------------------------------------------
// Candidate extraction from bottom 3 bytes of sr
// ---------------------------------------------------------------------------
wire [7:0]  b0 = sr[7:0];
wire [7:0]  b1 = sr[15:8];
wire [7:0]  b2 = sr[23:16];

wire [11:0] d1 = {b1[3:0], b0};       // b0 + 256*(b1 mod 16)
wire [11:0] d2 = {b2, b1[7:4]};       // floor(b1/16) + 16*b2

wire accept1 = (d1 < Q);
wire accept2 = (d2 < Q);

// ---------------------------------------------------------------------------
// Main FSM
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state       <= S_IDLE;
        sr          <= 64'd0;
        sr_bytes    <= 4'd0;
        cnt         <= 8'd0;
        coeff_idx_r <= 8'd0;
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;
        coeff       <= 12'd0;
    end else begin
        // Defaults: single-cycle pulses
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;

        case (state)
        // -----------------------------------------------------------------
        S_IDLE: begin
            if (start) begin
                state    <= S_TEST1;
                sr       <= 64'd0;
                sr_bytes <= 4'd0;
                cnt      <= 8'd0;
            end
        end

        // -----------------------------------------------------------------
        // TEST1: check d1 = {b1[3:0], b0}
        // -----------------------------------------------------------------
        S_TEST1: begin
            if (sr_bytes >= 4'd3) begin
                if (accept1) begin
                    coeff       <= d1;
                    coeff_valid <= 1'b1;
                    coeff_idx_r <= cnt;        // capture index BEFORE increment
                    cnt         <= cnt + 8'd1;
                    if (cnt == 8'd255) begin
                        // 256th coefficient — done
                        sr       <= sr >> 24;
                        sr_bytes <= sr_bytes - 4'd3;
                        state    <= S_DONE;
                    end else begin
                        state <= S_TEST2;
                    end
                end else begin
                    // d1 rejected — try d2
                    state <= S_TEST2;
                end
            end else if (din_valid) begin
                // Need more bytes: absorb 4 bytes from SHAKE
                sr       <= sr | ({32'd0, din} << {sr_bytes, 3'b000});
                sr_bytes <= sr_bytes + 4'd4;
                din_next <= 1'b1;
            end
            // else: wait for SHAKE data
        end

        // -----------------------------------------------------------------
        // TEST2: check d2 = {b2, b1[7:4]}   (sr not yet consumed)
        // -----------------------------------------------------------------
        S_TEST2: begin
            if (accept2) begin
                coeff       <= d2;
                coeff_valid <= 1'b1;
                coeff_idx_r <= cnt;            // capture index BEFORE increment
                cnt         <= cnt + 8'd1;
            end
            // Always consume 3 bytes after testing both candidates
            sr       <= sr >> 24;
            sr_bytes <= sr_bytes - 4'd3;
            if (accept2 && (cnt == 8'd255)) begin
                state <= S_DONE;
            end else begin
                state <= S_TEST1;
            end
        end

        // -----------------------------------------------------------------
        S_DONE: begin
            done  <= 1'b1;
            state <= S_IDLE;
        end

        default: state <= S_IDLE;
        endcase
    end
end

endmodule
