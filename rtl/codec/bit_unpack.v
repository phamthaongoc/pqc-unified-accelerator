`timescale 1ns / 1ps
// ============================================================================
// Bit-Unpacker — 32-bit word stream → variable-width coefficients
// ============================================================================
// Inverse of bit_pack.  Consumes 32-bit words, extracts coefficients
// of [bit_width] bits each.
//
// Priority: EXTRACT over FILL — when the sbuffer has enough bits for
// one coefficient we extract first, avoiding double-write on the sbuffer.
//
// Usage:
//   1. Assert `start` for 1 cycle with `bit_width` and `num_coeffs`.
//   2. Feed 32-bit words via word_in / word_valid.
//   3. Collect coefficients via coeff_out / coeff_valid.
//   4. Module asserts `done` after all num_coeffs coefficients have
//      been extracted.
// ============================================================================

module bit_unpack (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [4:0]  bit_width,     // 1..23
    input  wire [8:0]  num_coeffs,    // up to 256
    output wire        busy,
    output reg         done,
    // word input
    input  wire [31:0] word_in,
    input  wire        word_valid,
    output reg         word_next,     // request next word
    // coefficient output
    output reg  [22:0] coeff_out,
    output reg         coeff_valid,
    output wire [7:0]  coeff_idx
);

    localparam S_IDLE = 2'd0,
               S_RUN  = 2'd1,
               S_DONE = 2'd2;
    reg [1:0] state;

    assign busy = (state != S_IDLE);

    /* ---------- sbuffer ---------- */
    reg [63:0] sbuf;           // shift register
    reg [6:0]  sbuf_bits;      // valid bits in sbuf (max ~63)
    reg [8:0]  coeff_cnt;     // coefficients extracted so far

    reg [4:0]  bw_reg;        // latched bit_width
    reg [8:0]  nc_reg;        // latched num_coeffs
    reg [22:0] mask;          // (1 << bit_width) - 1

    assign coeff_idx = coeff_cnt[7:0];

    /* ---------- FSM ---------- */
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_IDLE;
            sbuf         <= 64'd0;
            sbuf_bits    <= 7'd0;
            coeff_cnt   <= 9'd0;
            done        <= 1'b0;
            word_next   <= 1'b0;
            coeff_out   <= 23'd0;
            coeff_valid <= 1'b0;
            bw_reg      <= 5'd0;
            nc_reg      <= 9'd0;
            mask        <= 23'd0;
        end else begin
            done        <= 1'b0;
            coeff_valid <= 1'b0;
            word_next   <= 1'b0;

            case (state)
            /* ---- idle ---- */
            S_IDLE: begin
                if (start) begin
                    state     <= S_RUN;
                    sbuf       <= 64'd0;
                    sbuf_bits  <= 7'd0;
                    coeff_cnt <= 9'd0;
                    bw_reg    <= bit_width;
                    nc_reg    <= num_coeffs;
                    mask      <= (23'd1 << bit_width) - 23'd1;
                end
            end

            /* ---- run: extract-first, then fill ---- */
            S_RUN: begin
                if (sbuf_bits >= {2'd0, bw_reg}) begin
                    // Priority 1: extract one coefficient
                    coeff_out   <= sbuf[22:0] & mask;
                    coeff_valid <= 1'b1;
                    sbuf         <= sbuf >> bw_reg;
                    sbuf_bits    <= sbuf_bits - {2'd0, bw_reg};
                    coeff_cnt   <= coeff_cnt + 9'd1;

                    if (coeff_cnt + 9'd1 == nc_reg)
                        state <= S_DONE;
                end else if (word_valid && !word_next) begin
                    // Priority 2: absorb a 32-bit word
                    sbuf       <= sbuf | ({32'd0, word_in} << sbuf_bits);
                    sbuf_bits  <= sbuf_bits + 7'd32;
                    word_next <= 1'b1;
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
