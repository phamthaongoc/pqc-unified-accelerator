`timescale 1ns / 1ps
// ============================================================================
// Bit-Packer — variable-width coefficients → 32-bit word stream
// ============================================================================
// Accumulates incoming coefficients of [bit_width] bits into a 64-bit
// shift register.  Whenever the accumulator holds >= 32 bits it emits
// one 32-bit word on `word_out`.
//
// Shared by both Kyber and Dilithium.
// Priority: EMIT over ABSORB — when acc >= 32 bits we emit first,
// avoiding a double-write collision on the accumulator.
//
// Usage:
//   1. Assert `start` for 1 cycle with `bit_width` and `num_coeffs`.
//   2. Feed coefficients via coeff_in / coeff_valid.
//   3. Collect 32-bit words via word_out / word_valid.
//   4. After all coefficients consumed, residual bits are flushed
//      as a zero-padded final word.
// ============================================================================

module bit_pack (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [4:0]  bit_width,     // 1..23
    input  wire [8:0]  num_coeffs,    // up to 256
    output wire        busy,
    output reg         done,
    // coefficient input
    input  wire [22:0] coeff_in,
    input  wire        coeff_valid,
    output reg         coeff_next,    // request next coefficient
    // word output
    output reg  [31:0] word_out,
    output reg         word_valid
);

    localparam S_IDLE  = 2'd0,
               S_RUN   = 2'd1,
               S_FLUSH = 2'd2,
               S_DONE  = 2'd3;
    reg [1:0] state;

    assign busy = (state != S_IDLE);

    /* ---------- accumulator ---------- */
    reg [63:0] acc;           // shift register
    reg [6:0]  acc_bits;      // valid bits in acc  (max ~54)
    reg [8:0]  coeff_cnt;     // coefficients consumed

    reg [4:0]  bw_reg;        // latched bit_width
    reg [8:0]  nc_reg;        // latched num_coeffs
    reg [22:0] mask;          // (1 << bit_width) - 1

    /* ---------- FSM ---------- */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            acc        <= 64'd0;
            acc_bits   <= 7'd0;
            coeff_cnt  <= 9'd0;
            done       <= 1'b0;
            coeff_next <= 1'b0;
            word_out   <= 32'd0;
            word_valid <= 1'b0;
            bw_reg     <= 5'd0;
            nc_reg     <= 9'd0;
            mask       <= 23'd0;
        end else begin
            done       <= 1'b0;
            word_valid <= 1'b0;
            coeff_next <= 1'b0;

            case (state)
            /* ---- idle ---- */
            S_IDLE: begin
                if (start) begin
                    state     <= S_RUN;
                    acc       <= 64'd0;
                    acc_bits  <= 7'd0;
                    coeff_cnt <= 9'd0;
                    bw_reg    <= bit_width;
                    nc_reg    <= num_coeffs;
                    mask      <= (23'd1 << bit_width) - 23'd1;
                end
            end

            /* ---- run: emit-first, then absorb ---- */
            S_RUN: begin
                if (acc_bits >= 7'd32) begin
                    // Priority 1: emit a 32-bit word
                    word_out   <= acc[31:0];
                    word_valid <= 1'b1;
                    acc        <= {32'd0, acc[63:32]};
                    acc_bits   <= acc_bits - 7'd32;
                end else if (coeff_valid && !coeff_next) begin
                    // Priority 2: absorb one coefficient
                    acc        <= acc | ({41'd0, coeff_in & mask} << acc_bits);
                    acc_bits   <= acc_bits + {2'd0, bw_reg};
                    coeff_cnt  <= coeff_cnt + 9'd1;
                    coeff_next <= 1'b1;

                    if (coeff_cnt + 9'd1 == nc_reg)
                        state <= S_FLUSH;
                end
            end

            /* ---- flush residual bits ---- */
            S_FLUSH: begin
                if (acc_bits >= 7'd32) begin
                    word_out   <= acc[31:0];
                    word_valid <= 1'b1;
                    acc        <= {32'd0, acc[63:32]};
                    acc_bits   <= acc_bits - 7'd32;
                end else if (acc_bits > 7'd0) begin
                    // Final partial word (zero-padded)
                    word_out   <= acc[31:0];
                    word_valid <= 1'b1;
                    acc_bits   <= 7'd0;
                    state      <= S_DONE;
                end else begin
                    state <= S_DONE;
                end
            end

            /* ---- done ---- */
            S_DONE: begin
                done  <= 1'b1;
                state <= S_IDLE;
            end
            endcase
        end
    end

endmodule
