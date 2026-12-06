`timescale 1ns / 1ps
// ===========================================================================
// rej_bounded.v — Dilithium rejection-bounded sampler (secret vectors s1, s2)
// FIPS 204 Algorithm 31: CoeffFromHalfByte + RejBoundedPoly loop
//
// Consumes 32-bit SHAKE-256 squeeze words, produces 256 coefficients in
// [0, q-1] where q = 8380417, with small magnitude (bounded by eta).
//
// Algorithm:
//   Extract one nibble (4 bits) at a time.
//   eta=2: reject nibble >= 5,  coeff = 2 - nibble  → range [-2, 2]
//   eta=4: reject nibble >= 9,  coeff = 4 - nibble  → range [-4, 4]
//   Map negative values: if val < 0 then Q + val (== Q - |val|).
//
// Architecture:
//   32-bit shift register, nibble extraction.  One nibble tested per cycle.
//   When shift register exhausted (8 nibbles consumed), fetch next 32-bit
//   word from SHAKE.
// ===========================================================================

module rej_bounded (
    input  wire        clk,
    input  wire        rst_n,
    // Control
    input  wire        start,
    input  wire        eta_sel,     // 0 → eta=2, 1 → eta=4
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

localparam [22:0] Q = 23'd8380417;

// FSM states
localparam S_IDLE = 2'd0,
           S_RUN  = 2'd1,
           S_DONE = 2'd2;

reg [1:0]  state;
reg [31:0] sr;           // nibble shift register
reg [3:0]  sr_nibs;      // valid nibbles remaining (0..8)
reg [7:0]  cnt;          // accepted coefficients (0..255)
reg        eta_reg;      // latched eta_sel
reg [7:0]  coeff_idx_r;  // registered index — captures cnt BEFORE increment

assign busy      = (state != S_IDLE);
assign coeff_idx = coeff_idx_r;

// Current nibble (lowest 4 bits)
wire [3:0] nibble = sr[3:0];

// Rejection threshold: eta=2 → 5, eta=4 → 9
wire [3:0] threshold = eta_reg ? 4'd9 : 4'd5;
wire       accept    = (nibble < threshold);

// Signed coefficient: eta - nibble
// eta=2: 2 - nibble, range [2, -2] when nibble in [0,4]
// eta=4: 4 - nibble, range [4, -4] when nibble in [0,8]
wire [3:0] eta_val    = eta_reg ? 4'd4 : 4'd2;
wire signed [4:0] diff = $signed({1'b0, eta_val}) - $signed({1'b0, nibble});

// Map to [0, q-1]: negative → Q - |val|
wire [22:0] mapped = diff[4] ? (Q - {18'd0, ~diff[4:0] + 5'd1})
                              : {18'd0, diff[4:0]};

// ---------------------------------------------------------------------------
// Main FSM
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state       <= S_IDLE;
        sr          <= 32'd0;
        sr_nibs     <= 4'd0;
        cnt         <= 8'd0;
        coeff_idx_r <= 8'd0;
        eta_reg     <= 1'b0;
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
                sr       <= 32'd0;
                sr_nibs  <= 4'd0;
                cnt      <= 8'd0;
                eta_reg  <= eta_sel;
            end
        end

        S_RUN: begin
            if (sr_nibs > 4'd0) begin
                // Test one nibble
                if (accept) begin
                    coeff       <= mapped;
                    coeff_valid <= 1'b1;
                    coeff_idx_r <= cnt;        // capture index BEFORE increment
                    cnt         <= cnt + 8'd1;
                    if (cnt == 8'd255)
                        state <= S_DONE;
                end
                // Consume nibble regardless
                sr       <= sr >> 4;
                sr_nibs  <= sr_nibs - 4'd1;
            end else if (din_valid) begin
                // Need more nibbles: absorb 32-bit word (8 nibbles)
                sr       <= din;
                sr_nibs  <= 4'd8;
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
