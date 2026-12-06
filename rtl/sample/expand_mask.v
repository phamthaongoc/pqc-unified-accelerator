`timescale 1ns / 1ps
// ===========================================================================
// expand_mask.v — Dilithium ExpandMask sampler (y vectors for Sign)
// FIPS 204 Algorithm 36: ExpandMask / polyz_unpack
//
// Consumes 32-bit SHAKE-256 squeeze words, produces 256 coefficients in
// [0, q-1] representing values in [-(gamma1-1), gamma1].
//
// Algorithm:
//   Extract 20-bit values from the SHAKE256 stream (5 bytes → 2 coefficients).
//   coeff_signed = gamma1 - raw_20bit   → range [-(gamma1-1), gamma1]
//   Map to [0, q-1]: if negative → Q + coeff_signed
//
// For Dilithium-3: gamma1 = 2^19 = 524288, 20 bits per coefficient.
//
// Architecture:
//   64-bit shift register with bit-level tracking.
//   When >= 20 bits available, extract one coefficient.
//   When < 20 bits, fetch next 32-bit word from SHAKE.
//   Deterministic — no rejection, every 20 bits produce one coefficient.
// ===========================================================================

module expand_mask (
    input  wire        clk,
    input  wire        rst_n,
    // Control
    input  wire        start,
    output wire        busy,
    output reg         done,
    // SHAKE-256 squeeze port (consumer side)
    input  wire [31:0] din,
    input  wire        din_valid,
    output reg         din_next,
    // Coefficient output
    output reg  [22:0] coeff,
    output reg         coeff_valid,
    output wire  [7:0] coeff_idx
);

localparam [22:0] Q      = 23'd8380417;
localparam [19:0] GAMMA1 = 20'd524288;   // 2^19

// FSM states
localparam S_IDLE = 2'd0,
           S_RUN  = 2'd1,
           S_DONE = 2'd2;

reg [1:0]  state;
reg [63:0] sr;           // bit accumulator
reg [6:0]  sr_bits;      // valid bits in sr (0..64)
reg [7:0]  cnt;          // accepted coefficients (0..255)
reg [7:0]  coeff_idx_r;  // registered index — captures cnt BEFORE increment

assign busy      = (state != S_IDLE);
assign coeff_idx = coeff_idx_r;

// Current 20-bit raw value (LSB-first from shift register)
wire [19:0] raw = sr[19:0];

// Map: coeff_signed = gamma1 - raw
// If raw <= gamma1: result = gamma1 - raw (non-negative, fits in 23 bits)
// If raw >  gamma1: result = Q - (raw - gamma1) (wraps negative into [0, q-1])
wire [22:0] mapped = (raw <= GAMMA1) ?
                     (23'd524288 - {3'd0, raw}) :
                     (Q - ({3'd0, raw} - 23'd524288));

// ---------------------------------------------------------------------------
// Main FSM
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state       <= S_IDLE;
        sr          <= 64'd0;
        sr_bits     <= 7'd0;
        cnt         <= 8'd0;
        coeff_idx_r <= 8'd0;
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;
        coeff       <= 23'd0;
    end else begin
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;

        case (state)
        S_IDLE: begin
            if (start) begin
                state   <= S_RUN;
                sr      <= 64'd0;
                sr_bits <= 7'd0;
                cnt     <= 8'd0;
            end
        end

        S_RUN: begin
            if (sr_bits >= 7'd20) begin
                // Extract one coefficient (deterministic — always accepted)
                coeff       <= mapped;
                coeff_valid <= 1'b1;
                coeff_idx_r <= cnt;        // capture index BEFORE increment
                cnt         <= cnt + 8'd1;
                // Consume 20 bits
                sr       <= sr >> 20;
                sr_bits  <= sr_bits - 7'd20;
                if (cnt == 8'd255)
                    state <= S_DONE;
            end else if (din_valid && !din_next) begin  // FIX: guard against stale re-absorb during keccak advance
                // Need more bits: absorb 32-bit word
                sr       <= sr | ({32'd0, din} << sr_bits);
                sr_bits  <= sr_bits + 7'd32;
                din_next <= 1'b1;
            end
            // else: wait for SHAKE data
        end

        S_DONE: begin
            done  <= 1'b1;
            state <= S_IDLE;
        end

        default: state <= S_IDLE;
        endcase
    end
end

endmodule
