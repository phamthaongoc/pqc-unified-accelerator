`timescale 1ns / 1ps
// ===========================================================================
// rej_uniform.v — Dilithium rejection-uniform sampler (matrix A)
// FIPS 204 Algorithm 30: CoeffFromThreeBytes + RejNTTPoly loop
//
// Consumes 32-bit SHAKE-128 squeeze words, produces 256 coefficients in
// [0, q-1] where q = 8380417.
//
// Algorithm:
//   Extract 3 bytes → 24-bit little-endian value z → clear bit 23 →
//   if z < q: accept as coefficient, else reject.
//   Repeat until 256 coefficients collected.
//
// Architecture:
//   Byte shift-register (64-bit, max ~6 bytes in flight).  When >= 3 bytes
//   available, extract candidate and test.  When < 3 bytes, fetch next
//   32-bit word from SHAKE.  One candidate tested per clock cycle.
// ===========================================================================

module rej_uniform (
    input  wire        clk,
    input  wire        rst_n,
    // Control
    input  wire        start,
    output wire        busy,
    output reg         done,
    // SHAKE-128 squeeze port (consumer side)
    input  wire [31:0] din,
    input  wire        din_valid,
    output reg         din_next,
    // Coefficient output
    output reg  [22:0] coeff,       // unsigned [0, q-1]
    output reg         coeff_valid,
    output wire  [7:0] coeff_idx
);

// Dilithium modulus
localparam [22:0] Q = 23'd8380417;

// FSM states
localparam S_IDLE = 2'd0,
           S_RUN  = 2'd1,
           S_DONE = 2'd2;

reg [1:0]  state;
reg [63:0] sr;          // byte accumulator (max ~6 bytes)
reg [3:0]  sr_bytes;    // valid bytes in sr (0..6)
reg [7:0]  cnt;         // accepted coefficients (0..255)
reg [7:0]  coeff_idx_r; // registered index — captures cnt BEFORE increment

assign busy      = (state != S_IDLE);
assign coeff_idx = coeff_idx_r;

// 3-byte candidate: sr[23:0] little-endian, bit 23 cleared = sr[22:0]
wire [22:0] candidate = sr[22:0];
wire        accept    = (candidate < Q);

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
        coeff       <= 23'd0;
    end else begin
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;

        case (state)
        S_IDLE: begin
            if (start) begin
                state    <= S_RUN;
                sr       <= 64'd0;
                sr_bytes <= 4'd0;
                cnt      <= 8'd0;
            end
        end

        S_RUN: begin
            if (sr_bytes >= 4'd3) begin
                // Test one 3-byte candidate
                if (accept) begin
                    coeff       <= candidate;  // register before sr shifts
                    coeff_valid <= 1'b1;
                    coeff_idx_r <= cnt;        // capture index BEFORE increment
                    cnt <= cnt + 8'd1;
                    if (cnt == 8'd255)
                        state <= S_DONE;
                end
                // Always consume 3 bytes (accepted or rejected)
                sr       <= sr >> 24;
                sr_bytes <= sr_bytes - 4'd3;
            end else if (din_valid) begin
                // Need more bytes: absorb 4 bytes from SHAKE
                sr       <= sr | ({32'd0, din} << {sr_bytes, 3'b000});
                sr_bytes <= sr_bytes + 4'd4;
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
