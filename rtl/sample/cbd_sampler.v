`timescale 1ns / 1ps
// ===========================================================================
// cbd_sampler.v — Kyber CBD(eta) sampler
// FIPS 203 Algorithm 8: SamplePolyCBD_eta
//
// Consumes 32-bit SHAKE-256 squeeze words, produces 256 coefficients mod 3329.
//   CBD(2): 4 bits/coeff → 128 bytes = 32 words
//   CBD(3): 6 bits/coeff → 192 bytes = 48 words
//
// Architecture:
//   Bit shift-register accumulates SHAKE words, extracts 2*eta bits per
//   coefficient.  Popcount of each eta-bit half gives a, b; output = a - b
//   mapped to [0, q-1].  One coefficient per clock when bits are available;
//   one SHAKE word fetch when the register runs dry.
// ===========================================================================

module cbd_sampler (
    input  wire        clk,
    input  wire        rst_n,
    // Control
    input  wire        start,       // pulse: begin sampling
    input  wire        eta_sel,     // 0 → eta=2, 1 → eta=3
    output wire        busy,
    output reg         done,
    // SHAKE squeeze port (consumer side)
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
localparam S_IDLE = 2'd0,
           S_RUN  = 2'd1,
           S_DONE = 2'd2;

reg  [1:0]  state;
reg         eta;            // latched eta_sel
reg  [63:0] sr;             // bit shift-register (max occupancy ~36 bits)
reg  [6:0]  sr_len;         // valid bits in sr
reg  [7:0]  cnt;            // coefficients produced (0..255)
reg  [7:0]  coeff_idx_r;    // registered index — captures cnt BEFORE increment

assign busy      = (state != S_IDLE);
assign coeff_idx = coeff_idx_r;

// Bits consumed per coefficient: eta=2 → 4, eta=3 → 6
wire [2:0] bpc = eta ? 3'd6 : 3'd4;

// ---------------------------------------------------------------------------
// CBD computation on the bottom 'bpc' bits of sr
// ---------------------------------------------------------------------------
wire [2:0] a_sum = eta
    ? ({2'b0, sr[0]} + {2'b0, sr[1]} + {2'b0, sr[2]})
    : ({2'b0, sr[0]} + {2'b0, sr[1]});

wire [2:0] b_sum = eta
    ? ({2'b0, sr[3]} + {2'b0, sr[4]} + {2'b0, sr[5]})
    : ({2'b0, sr[2]} + {2'b0, sr[3]});

// Signed difference: range [-3, +3] for eta=3, [-2, +2] for eta=2
wire signed [3:0] cbd_val = $signed({1'b0, a_sum}) - $signed({1'b0, b_sum});

// Map to unsigned mod Q: if negative → Q - |val|, else → val
wire [11:0] abs_v = {8'd0, (~cbd_val[3:0]) + 4'd1};
wire [11:0] coeff_comb = cbd_val[3] ? (Q - abs_v) : {8'd0, cbd_val[3:0]};

// ---------------------------------------------------------------------------
// Main FSM
// ---------------------------------------------------------------------------
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        state       <= S_IDLE;
        eta         <= 1'b0;
        sr          <= 64'd0;
        sr_len      <= 7'd0;
        cnt         <= 8'd0;
        coeff_idx_r <= 8'd0;
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;
    end else begin
        // Defaults: single-cycle pulses
        done        <= 1'b0;
        din_next    <= 1'b0;
        coeff_valid <= 1'b0;

        case (state)
        S_IDLE: begin
            if (start) begin
                state  <= S_RUN;
                eta    <= eta_sel;
                sr     <= 64'd0;
                sr_len <= 7'd0;
                cnt    <= 8'd0;
            end
        end

        S_RUN: begin
            if (sr_len >= {4'd0, bpc}) begin
                // Enough bits: emit one coefficient
                coeff       <= coeff_comb;  // register before sr shifts
                coeff_valid <= 1'b1;
                coeff_idx_r <= cnt;        // capture index BEFORE increment
                sr          <= sr >> bpc;
                sr_len      <= sr_len - {4'd0, bpc};
                cnt         <= cnt + 8'd1;
                if (cnt == 8'd255)
                    state <= S_DONE;
            end else if (din_valid) begin
                // Need bits: absorb one 32-bit word from SHAKE
                sr       <= sr | ({32'd0, din} << sr_len);
                sr_len   <= sr_len + 7'd32;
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
