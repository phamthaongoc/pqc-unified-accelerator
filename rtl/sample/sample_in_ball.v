`timescale 1ns / 1ps
// ===========================================================================
// sample_in_ball.v — Dilithium SampleInBall (challenge polynomial c)
// FIPS 204 Algorithm 32: SampleInBall
//
// Produces a polynomial c with exactly tau=49 nonzero coefficients,
// each +1 or -1 (stored as 1 or Q-1 in mod-q representation).
// All other coefficients are 0.
//
// Algorithm (Fisher-Yates-like):
//   1. Squeeze 8 bytes from SHAKE256 → 64 sign bits
//   2. For i from (256-tau)=207 to 255:
//      a. Sample byte j from SHAKE until j <= i (rejection)
//      b. c[i] = c[j]  (swap the target slot)
//      c. c[j] = (-1)^sign_bit  (place ±1 based on sign)
//      d. Shift sign register right by 1
//   3. Output all 256 coefficients sequentially
//
// Architecture:
//   Internal 256×23-bit register array for random read/write access.
//   Byte buffer extracts individual bytes from 32-bit SHAKE words.
//   After sampling, sequential readout produces the coefficient stream.
//
// din/din_valid/din_next handshake:
//   After din_next is asserted, the source (keccak_top) needs 1-2 cycles
//   to present the new word on din. The DUT uses `!din_next` as a guard:
//   since din_next is a register, its value at cycle N+1 reflects the
//   assertion at cycle N, blocking stale reads without extra delay.
//
// For Dilithium-3: tau=49, so 49 nonzero ±1 entries, 207 zeros.
// ===========================================================================

module sample_in_ball (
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
    // Coefficient output (sequential readout after sampling)
    output reg  [22:0] coeff,
    output reg         coeff_valid,
    output wire  [7:0] coeff_idx
);

localparam [22:0] Q       = 23'd8380417;
localparam [7:0]  TAU     = 8'd49;
localparam [7:0]  I_START = 8'd207;  // 256 - TAU

// FSM states
localparam S_IDLE       = 4'd0,
           S_CLEAR      = 4'd1,
           S_LOAD_SGN0  = 4'd2,     // load signs[31:0]
           S_LOAD_SGN1  = 4'd3,     // load signs[63:32]
           S_GET_BYTE   = 4'd4,     // extract byte, test j <= i
           S_WRITE_SWAP = 4'd5,     // write c[i] and c[j]
           S_OUTPUT     = 4'd6,     // sequential readout
           S_DONE       = 4'd7;

reg [3:0]  state;
reg [7:0]  i_reg;         // current iteration index (207..255)
reg [7:0]  j_reg;         // accepted random index
reg [63:0] signs;         // sign bits (LSB used first)
reg [22:0] cj_val;        // latched c[j] value

// Internal coefficient memory — register array for random access
reg [22:0] c_mem [0:255];
reg [7:0]  clear_cnt;

// Byte buffer: extract bytes from 32-bit SHAKE words
reg [31:0] byte_buf;
reg [2:0]  buf_bytes;     // valid bytes in buffer (0..4)

// Output readout
reg [7:0]  out_cnt;
reg [7:0]  coeff_idx_r;

assign busy      = (state != S_IDLE);
assign coeff_idx = coeff_idx_r;

// Current byte from buffer (lowest byte)
wire [7:0] cur_byte = byte_buf[7:0];
wire       byte_ok  = (cur_byte <= i_reg);

// Sign coefficient: signs[0]==1 → -1 (stored as Q-1), signs[0]==0 → +1
wire [22:0] sign_coeff = signs[0] ? (Q - 23'd1) : 23'd1;

// ---------------------------------------------------------------------------
// Main FSM
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state        <= S_IDLE;
        i_reg        <= 8'd0;
        j_reg        <= 8'd0;
        signs        <= 64'd0;
        cj_val       <= 23'd0;
        clear_cnt    <= 8'd0;
        byte_buf     <= 32'd0;
        buf_bytes    <= 3'd0;
        out_cnt      <= 8'd0;
        coeff_idx_r  <= 8'd0;
        done         <= 1'b0;
        din_next     <= 1'b0;
        coeff_valid  <= 1'b0;
        coeff        <= 23'd0;
    end else begin
        done         <= 1'b0;
        din_next     <= 1'b0;
        coeff_valid  <= 1'b0;

        case (state)
        // -----------------------------------------------------------------
        S_IDLE: begin
            if (start) begin
                state        <= S_CLEAR;
                clear_cnt    <= 8'd0;
            end
        end

        // -----------------------------------------------------------------
        // Clear internal memory (256 cycles)
        // -----------------------------------------------------------------
        S_CLEAR: begin
            c_mem[clear_cnt] <= 23'd0;
            if (clear_cnt == 8'd255) begin
                state     <= S_LOAD_SGN0;
                buf_bytes <= 3'd0;
            end else
                clear_cnt <= clear_cnt + 8'd1;
        end

        // -----------------------------------------------------------------
        // Load 64 sign bits from first 8 bytes of SHAKE256 squeeze
        // Guard: (din_valid && !din_next) — din_next register = 1 on the
        // cycle after consumption, blocking reads of stale data.
        // -----------------------------------------------------------------
        S_LOAD_SGN0: begin
            if (din_valid && !din_next) begin
                signs[31:0] <= din;
                din_next    <= 1'b1;
                state       <= S_LOAD_SGN1;
            end
        end

        S_LOAD_SGN1: begin
            if (din_valid && !din_next) begin
                signs[63:32] <= din;
                din_next     <= 1'b1;
                i_reg        <= I_START;
                state        <= S_GET_BYTE;
            end
        end

        // -----------------------------------------------------------------
        // Extract bytes from SHAKE, rejection-sample index j <= i
        // -----------------------------------------------------------------
        S_GET_BYTE: begin
            if (buf_bytes > 3'd0) begin
                if (byte_ok) begin
                    // Accept: j = cur_byte, latch c[j]
                    j_reg     <= cur_byte;
                    cj_val    <= c_mem[cur_byte];
                    byte_buf  <= byte_buf >> 8;
                    buf_bytes <= buf_bytes - 3'd1;
                    state     <= S_WRITE_SWAP;
                end else begin
                    // Reject: consume byte, try next
                    byte_buf  <= byte_buf >> 8;
                    buf_bytes <= buf_bytes - 3'd1;
                end
            end else if (din_valid && !din_next) begin
                // Need more bytes: absorb 32-bit word (4 bytes)
                byte_buf  <= din;
                buf_bytes <= 3'd4;
                din_next  <= 1'b1;
            end
            // else: wait for SHAKE data (source updating after din_next)
        end

        // -----------------------------------------------------------------
        // Fisher-Yates swap: c[i] ← old c[j], c[j] ← ±1
        // When j == i: both writes target same address, second (sign_coeff)
        // wins in Verilog non-blocking semantics → c[i] = ±1. Correct.
        // -----------------------------------------------------------------
        S_WRITE_SWAP: begin
            c_mem[i_reg] <= cj_val;       // c[i] = old c[j]
            c_mem[j_reg] <= sign_coeff;   // c[j] = ±1
            signs        <= {1'b0, signs[63:1]};  // shift right

            if (i_reg == 8'd255) begin
                state   <= S_OUTPUT;
                out_cnt <= 8'd0;
            end else begin
                i_reg <= i_reg + 8'd1;
                state <= S_GET_BYTE;
            end
        end

        // -----------------------------------------------------------------
        // Sequential readout of all 256 coefficients
        // -----------------------------------------------------------------
        S_OUTPUT: begin
            coeff       <= c_mem[out_cnt];
            coeff_valid <= 1'b1;
            coeff_idx_r <= out_cnt;

            if (out_cnt == 8'd255)
                state <= S_DONE;
            else
                out_cnt <= out_cnt + 8'd1;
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
