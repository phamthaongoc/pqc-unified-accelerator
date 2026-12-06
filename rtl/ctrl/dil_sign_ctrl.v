// ============================================================================
// dil_sign_ctrl.v — Dilithium-3 (ML-DSA-65) Sign Control FSM  (corrected v2)
// ============================================================================
// FIPS 204 Algorithm 2 — ML-DSA.Sign (internal / deterministic)
//
//   Poly RAM slot allocation for Sign:
//     Slots  0..4  : s1_hat   (l=5, pre-NTT'd in Phase 0)
//     Slots  5..10 : s2_hat   (k=6, pre-NTT'd in Phase 0)
//     Slots 11..16 : t0_hat   (k=6, pre-NTT'd in Phase 0)
//     Slots 17..21 : y / z    (l=5, Phase 1 ExpandMask → Phase 5 z)
//     Slots 22..27 : w/(w-cs2)/hints  (k=6)
//     Slot  28     : c_hat    (NTT'd challenge)
//     Slot  29     : TMP_A    (scratch for GenA)
//     Slot  30     : TMP_MUL  (PMUL/INTT result)
//     Slot  31     : (unused)
//
//   Key corrections from v1:
//     - c_tilde: internal reg array + word-select read port (Verilog-2001 OK)
//     - HighBits: reference-C formula, combinational (no dil_round)
//     - LowBits norm: a1_full (no &15), 24-bit signed diff
//     - c_hat bank B loaded once at Phase 5 start
//     - Phase 7: combined ct0-norm + MakeHint in single dual-read loop
//     - MakeHint: borrow-based modular subtraction
// ============================================================================

module dil_sign_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    // --- Control interface ---
    input  wire        start,
    output reg         busy,
    output reg         done,
    output reg         rejected,       // pulse: rejection, loop restarts

    // --- Seed / input load interface ---
    // K(8w) rnd(8w) mu(16w) rho(8w), written before start via seed_wr
    input  wire        seed_wr,
    input  wire [5:0]  seed_addr,      // 0..7=rho, 8..15=K, 16..23=rnd, 24..39=mu
    input  wire [31:0] seed_data,

    // === Outputs driving unified_top ===
    // Keccak control
    output reg  [1:0]  kec_func,
    output reg         kec_start,
    output wire [31:0] kec_din,
    output wire        kec_din_valid,
    output wire        kec_din_last,
    output wire [1:0]  kec_din_num,
    output wire        kec_dout_next,
    // Sampling control — 3 bits for ExpandMask(4) and SampleInBall(5)
    output wire [2:0]  sample_mode,
    output reg         sample_start,
    output reg         sample_eta_sel,
    // Sampling data input
    output wire [31:0] sample_din,
    output wire        sample_din_valid,
    // Poly RAM Port A
    output wire        ram_a_en,
    output wire        ram_a_we,
    output wire [12:0] ram_a_addr,
    output wire [22:0] ram_a_wdata,
    // Poly RAM Port B
    output wire        ram_b_en,
    output wire        ram_b_we,
    output wire [12:0] ram_b_addr,
    output wire [22:0] ram_b_wdata,
    // NTT-RAM Bridge
    output reg         brg_start,
    output reg  [1:0]  brg_cmd,
    output reg         brg_algo_mode,
    output reg  [4:0]  brg_poly_id,
    // NTT core
    output reg         ntt_mode,
    output reg  [1:0]  ntt_op,
    output reg         ntt_start,
    // Poly ALU
    output reg         alu_start,
    output reg         alu_algo_mode,
    output reg  [1:0]  alu_op,
    output reg  [4:0]  alu_poly_a_id,
    output reg  [4:0]  alu_poly_b_id,
    output reg  [4:0]  alu_poly_dst_id,
    // Rounding control  (only used for Power2Round in Phase 0 if needed)
    output reg         round_start,
    output reg  [2:0]  round_mode,
    output wire [22:0] round_din,
    output wire        round_din_valid,
    output wire [22:0] round_din2,

    // === Inputs from unified_top ===
    input  wire        kec_din_ready,
    input  wire        kec_busy,
    input  wire [31:0] kec_dout,
    input  wire        kec_dout_valid,
    input  wire        sample_busy_in,
    input  wire        sample_done_in,
    input  wire        sample_din_next_in,
    input  wire [22:0] sample_coeff_in,
    input  wire        sample_coeff_valid_in,
    input  wire  [7:0] sample_coeff_idx_in,
    input  wire        brg_busy,
    input  wire        brg_done,
    input  wire        ntt_done,
    input  wire        alu_busy,
    input  wire        alu_done,
    // Rounding feedback
    input  wire        round_busy_in,
    input  wire        round_done_in,
    input  wire        round_din_next_in,
    input  wire [22:0] round_dout_in,
    input  wire        round_dout_valid_in,
    input  wire        round_r0_phase_in,
    input  wire  [7:0] round_coeff_idx_in,
    // Poly RAM read-back
    input  wire [22:0] ram_a_rdata,
    input  wire [22:0] ram_b_rdata,

    // === Sign output interface ===
    // c_tilde read port (word-select, Verilog-2001 compatible)
    input  wire [3:0]  ctilde_raddr,
    output wire [31:0] ctilde_rdata,
    // z polynomials are in slots 17..21 (read externally)
    // hint data
    output reg  [7:0]  hint_total,      // total hints across all k=6 polys
    output reg         sign_valid       // signature is ready in poly_ram
);

    // ================================================================
    // Constants — Dilithium-3 (ML-DSA-65)
    // ================================================================
    localparam DIL_K    = 6;
    localparam DIL_L    = 5;
    localparam Q        = 23'd8380417;
    localparam ETA      = 4;
    localparam TAU      = 49;
    localparam BETA     = 196;       // tau * eta
    localparam GAMMA1   = 524288;    // 2^19
    localparam GAMMA2   = 261888;    // (q-1)/32
    localparam OMEGA    = 8'd55;

    // Norm check bounds
    localparam GAMMA1_BETA = GAMMA1 - BETA;   // 524092
    localparam GAMMA2_BETA = GAMMA2 - BETA;   // 261692

    // Poly RAM slot bases
    localparam [4:0] SL_S1    = 5'd0;    // 0..4
    localparam [4:0] SL_S2    = 5'd5;    // 5..10
    localparam [4:0] SL_T0    = 5'd11;   // 11..16
    localparam [4:0] SL_Y     = 5'd17;   // 17..21
    localparam [4:0] SL_W     = 5'd22;   // 22..27
    localparam [4:0] SL_CHAT  = 5'd28;
    localparam [4:0] SL_TMP_A = 5'd29;
    localparam [4:0] SL_TMP_MUL = 5'd30;

    // Bridge commands
    localparam BRG_LOAD_A  = 2'b00;
    localparam BRG_LOAD_B  = 2'b01;
    localparam BRG_STORE_A = 2'b10;

    // NTT operations
    localparam NTT_FWD  = 2'b00;
    localparam NTT_INV  = 2'b01;
    localparam NTT_PMUL = 2'b10;

    // ALU operations
    localparam ALU_ADD  = 2'b00;
    localparam ALU_SUB  = 2'b01;
    localparam ALU_COPY = 2'b10;

    // Keccak functions
    localparam KEC_SHAKE128 = 2'b00;
    localparam KEC_SHAKE256 = 2'b01;
    localparam KEC_SHA3_256 = 2'b10;
    localparam KEC_SHA3_512 = 2'b11;

    // ================================================================
    // Seed storage
    // ================================================================
    reg [31:0] rho_reg [0:7];     // 32 bytes = 8 words
    reg [31:0] K_reg   [0:7];     // 32 bytes = 8 words
    reg [31:0] rnd_reg [0:7];     // 32 bytes = 8 words
    reg [31:0] mu_reg  [0:15];    // 64 bytes = 16 words
    reg [31:0] rhoprime [0:15];   // 64 bytes = 16 words (output of SHAKE256)

    // c_tilde storage (internal, word-select read port)
    reg [31:0] ctilde_mem [0:11]; // 48 bytes = 12 words
    assign ctilde_rdata = ctilde_mem[ctilde_raddr];

    // Seed write
    always @(posedge clk) begin
        if (seed_wr) begin
            if      (seed_addr[5:3] == 3'd0) rho_reg[seed_addr[2:0]] <= seed_data;
            else if (seed_addr[5:3] == 3'd1) K_reg[seed_addr[2:0]]   <= seed_data;
            else if (seed_addr[5:3] == 3'd2) rnd_reg[seed_addr[2:0]] <= seed_data;
            else if (seed_addr[5:4] == 2'b01 || seed_addr[5:4] == 2'b10)
                mu_reg[seed_addr - 6'd24] <= seed_data;  // FIX: mu base=24 (not 16-aligned); was scrambling mu halves
        end
    end

    // ================================================================
    // FSM encoding
    // ================================================================
    localparam [7:0]
        S_IDLE           = 8'd0,
        // Phase 0: Pre-compute NTTs + rhoprime
        S_P0_NTT_S1_START = 8'd1,
        S_P0_NTT_S1_LOAD  = 8'd2,
        S_P0_NTT_S1_WAIT  = 8'd3,
        S_P0_NTT_S1_STORE = 8'd4,
        S_P0_NTT_S1_SWAIT = 8'd5,
        S_P0_NTT_S2_START = 8'd6,
        S_P0_NTT_S2_LOAD  = 8'd7,
        S_P0_NTT_S2_WAIT  = 8'd8,
        S_P0_NTT_S2_STORE = 8'd9,
        S_P0_NTT_S2_SWAIT = 8'd10,
        S_P0_NTT_T0_START = 8'd11,
        S_P0_NTT_T0_LOAD  = 8'd12,
        S_P0_NTT_T0_WAIT  = 8'd13,
        S_P0_NTT_T0_STORE = 8'd14,
        S_P0_NTT_T0_SWAIT = 8'd15,
        S_P0_RHOP_INIT    = 8'd16,
        S_P0_RHOP_ABS     = 8'd17,
        S_P0_RHOP_WAIT    = 8'd18,
        S_P0_RHOP_SQ      = 8'd19,
        // Phase 1: ExpandMask
        S_P1_INIT          = 8'd20,
        S_P1_KEC_INIT      = 8'd21,
        S_P1_KEC_ABS       = 8'd22,
        S_P1_KEC_WAIT      = 8'd23,
        S_P1_SAMPLE_START  = 8'd24,
        S_P1_SAMPLE_STREAM = 8'd25,
        S_P1_SAMPLE_DONE   = 8'd26,
        // Phase 2: w = A·y (column-major)
        S_P2_INIT          = 8'd27,
        S_P2_NTT_Y_LOAD   = 8'd28,
        S_P2_NTT_Y_LWAIT  = 8'd29,
        S_P2_NTT_Y_GO     = 8'd30,
        S_P2_NTT_Y_WAIT   = 8'd31,
        S_P2_NTT_Y_STORE  = 8'd32,
        S_P2_NTT_Y_SWAIT  = 8'd33,
        S_P2_LOADB_NTT_Y  = 8'd34,
        S_P2_LOADB_WAIT    = 8'd35,
        S_P2_GEN_A_INIT    = 8'd36,
        S_P2_GEN_A_ABS     = 8'd37,
        S_P2_GEN_A_KWAIT   = 8'd38,
        S_P2_GEN_A_SAMPLE  = 8'd39,
        S_P2_GEN_A_STREAM  = 8'd40,
        S_P2_GEN_A_DONE    = 8'd41,
        S_P2_LOAD_A_TMP    = 8'd42,
        S_P2_LOAD_A_TWAIT  = 8'd43,
        S_P2_PMUL_GO       = 8'd44,
        S_P2_PMUL_WAIT     = 8'd45,
        S_P2_STORE_TMP     = 8'd46,
        S_P2_STORE_TWAIT   = 8'd47,
        S_P2_ACCUM         = 8'd48,
        S_P2_ACCUM_WAIT    = 8'd49,
        S_P2_NEXT_ROW      = 8'd50,
        S_P2_NEXT_COL      = 8'd51,
        S_P2_INTT_W_INIT   = 8'd52,
        S_P2_INTT_W_LOAD   = 8'd53,
        S_P2_INTT_W_LWAIT  = 8'd54,
        S_P2_INTT_W_GO     = 8'd55,
        S_P2_INTT_W_WAIT   = 8'd56,
        S_P2_INTT_W_STORE  = 8'd57,
        S_P2_INTT_W_SWAIT  = 8'd58,
        // Phase 3: c_tilde = H(mu || w1Encode(HighBits(w)))
        S_P3_INIT          = 8'd59,
        S_P3_ABS_MU        = 8'd60,
        S_P3_HB_INIT       = 8'd61,
        S_P3_HB_READ       = 8'd62,
        S_P3_HB_LATCH      = 8'd63,
        S_P3_HB_PACK       = 8'd64,
        S_P3_HB_ABSORB     = 8'd65,
        S_P3_HB_NEXT_POLY  = 8'd66,
        S_P3_KEC_FINISH     = 8'd67,
        S_P3_SQ_CTILDE     = 8'd68,
        // Phase 4: SampleInBall → NTT(c) → c_hat
        S_P4_KEC_INIT      = 8'd69,
        S_P4_KEC_ABS       = 8'd70,
        S_P4_KEC_WAIT      = 8'd71,
        S_P4_SIB_START     = 8'd72,
        S_P4_SIB_STREAM    = 8'd73,
        S_P4_SIB_DONE      = 8'd74,
        S_P4_NTT_C_LOAD    = 8'd75,
        S_P4_NTT_C_LWAIT   = 8'd76,
        S_P4_NTT_C_GO      = 8'd77,
        S_P4_NTT_C_WAIT    = 8'd78,
        S_P4_NTT_C_STORE   = 8'd79,
        S_P4_NTT_C_SWAIT   = 8'd80,
        // Phase 5: z = y + cs1, norm check
        S_P5_INIT          = 8'd81,
        S_P5_LOAD_CHAT_B   = 8'd82,
        S_P5_LOAD_CHAT_BW  = 8'd83,
        S_P5_LOAD_S1       = 8'd84,
        S_P5_LOAD_S1_W     = 8'd85,
        S_P5_PMUL5         = 8'd86,
        S_P5_PMUL5_W       = 8'd87,
        S_P5_STORE5        = 8'd88,
        S_P5_STORE5_W      = 8'd89,
        S_P5_INTT5_LOAD    = 8'd90,
        S_P5_INTT5_LWAIT   = 8'd91,
        S_P5_INTT5_GO      = 8'd92,
        S_P5_INTT5_WAIT    = 8'd93,
        S_P5_INTT5_STORE   = 8'd94,
        S_P5_INTT5_SWAIT   = 8'd95,
        S_P5_ALU_ADD       = 8'd96,
        S_P5_ALU_ADD_W     = 8'd97,
        S_P5_NORM_Z_INIT   = 8'd98,
        S_P5_NORM_Z_READ   = 8'd99,
        S_P5_NORM_Z_CHECK  = 8'd100,
        S_P5_NEXT_J5       = 8'd101,
        // Phase 6: r0 norm check
        S_P6_INIT          = 8'd102,
        S_P6_LOAD_S2       = 8'd103,
        S_P6_LOAD_S2_W     = 8'd104,
        S_P6_PMUL6         = 8'd105,
        S_P6_PMUL6_W       = 8'd106,
        S_P6_STORE6        = 8'd107,
        S_P6_STORE6_W      = 8'd108,
        S_P6_INTT6_LOAD    = 8'd109,
        S_P6_INTT6_LWAIT   = 8'd110,
        S_P6_INTT6_GO      = 8'd111,
        S_P6_INTT6_WAIT    = 8'd112,
        S_P6_INTT6_STORE   = 8'd113,
        S_P6_INTT6_SWAIT   = 8'd114,
        S_P6_ALU_SUB       = 8'd115,
        S_P6_ALU_SUB_W     = 8'd116,
        S_P6_LB_INIT       = 8'd117,
        S_P6_LB_READ       = 8'd118,
        S_P6_LB_CHECK      = 8'd119,
        S_P6_NEXT_I6       = 8'd120,
        // Phase 7: ct0 norm + MakeHint
        S_P7_INIT          = 8'd121,
        S_P7_LOAD_T0       = 8'd122,
        S_P7_LOAD_T0_W     = 8'd123,
        S_P7_PMUL7         = 8'd124,
        S_P7_PMUL7_W       = 8'd125,
        S_P7_STORE7        = 8'd126,
        S_P7_STORE7_W      = 8'd127,
        S_P7_INTT7_LOAD    = 8'd128,
        S_P7_INTT7_LWAIT   = 8'd129,
        S_P7_INTT7_GO      = 8'd130,
        S_P7_INTT7_WAIT    = 8'd131,
        S_P7_INTT7_STORE   = 8'd132,
        S_P7_INTT7_SWAIT   = 8'd133,
        S_P7_HINT_INIT     = 8'd134,
        S_P7_HINT_READ     = 8'd135,
        S_P7_HINT_LATCH    = 8'd136,
        S_P7_HINT_EVAL     = 8'd137,
        S_P7_HINT_WRITE    = 8'd138,
        S_P7_NEXT_I7       = 8'd139,
        // Done
        S_DONE             = 8'd140,
        S_REJECT           = 8'd141,
        S_P3_HB_RWAIT      = 8'd142,
        S_P7_HINT_RWAIT    = 8'd143;

    reg [7:0] state, state_next;

    // ================================================================
    // Working registers
    // ================================================================
    reg [4:0]  cnt_j;          // column / polynomial index (0..5)
    reg [4:0]  cnt_i;          // row index (0..5)
    reg [15:0] kappa;          // rejection loop counter, increments by l=5
    reg [5:0]  abs_cnt;        // absorb word counter (up to 32+)
    reg        sq_wait;        // squeeze toggle
    reg [4:0]  sq_cnt;         // squeeze word counter (up to 16)
    reg        started;        // one-shot pulse guard
    reg [7:0]  coeff_cnt;      // coefficient scan counter (0..255)
    reg        norm_fail;      // set on norm check failure

    // Phase 3 packing registers
    reg [31:0] hb_pack;        // 8 × 4-bit HighBits packed word
    reg [2:0]  hb_nibble_cnt;  // 0..7 nibble counter within word
    reg [4:0]  p3_poly_cnt;    // current poly in Phase 3 (0..5)
    reg [7:0]  p3_coeff_cnt;   // coefficient index for Phase 3 reads

    // Phase 7 MakeHint registers
    reg [22:0] hint_val_a;     // latched Port A read (w-cs2)
    reg [22:0] hint_val_b;     // latched Port B read (ct0)
    reg [7:0]  hint_cnt_poly;  // hint count for current poly
    reg [7:0]  hint_cnt_total; // total hint count across all polys

    // Phase streaming flag
    reg phase_streaming;

    // ================================================================
    // Combinational HighBits / LowBits (reference-C formula)
    // ================================================================
    // HighBits (4-bit, used in Phase 3 and Phase 7):
    //   a1 = ((r + 127) >> 7) * 1025 + 2^21) >> 22  &  0xF
    // LowBits norm check (Phase 6):
    //   a1_full = ((r + 127) >> 7) * 1025 + 2^21) >> 22  (5 bits, 0..16)
    //   a0 = r - a1_full * alpha   where alpha = 523776 = 2^19 - 2^9
    //   |a0| >= gamma2 - beta → fail
    //
    // Both use a common pipeline. We provide two input registrations:
    //   hb_r  — the coefficient being processed
    //   The output is available combinationally from hb_r.

    reg  [22:0] hb_r;          // registered input for HighBits/LowBits

    wire [23:0] hb_t0 = {1'b0, hb_r} + 24'd127;
    wire [16:0] hb_t1 = hb_t0[23:7];                      // >> 7
    wire [26:0] hb_t2 = {10'd0, hb_t1} + {hb_t1, 10'd0}; // * 1025
    wire [26:0] hb_t3 = hb_t2 + 27'd2097152;              // + 2^21
    wire [3:0]  hb_a1 = hb_t3[25:22];                     // >> 22, &15
    wire [4:0]  hb_a1_full = hb_t3[26:22];                // >> 22, 5 bits

    // LowBits magnitude (using a1_full for correctness at r near Q-1):
    //   a1f_alpha = a1_full * 523776 = (a1_full << 19) - (a1_full << 9)
    wire [23:0] a1f_shift19 = {hb_a1_full, 19'd0};
    wire [23:0] a1f_shift9  = {15'd0, hb_a1_full, 4'd0};
    // Actually need proper bit widths. a1_full max = 16.
    // 16 * 523776 = 8380416 = Q-1, fits in 23 bits. But we need 24-bit for subtraction.
    // a1_full * alpha = a1_full * (2^19 - 2^9)
    wire [23:0] a1f_alpha;
    wire [23:0] a1f_x19 = {hb_a1_full, 19'b0};   // 5+19=24 bits
    wire [14:0] a1f_x9  = {hb_a1_full, 9'b0};     // 5+9=14 bits
    assign a1f_alpha = a1f_x19 - {9'd0, a1f_x9};

    wire [23:0] lb_diff = {1'b0, hb_r} - a1f_alpha;
    wire [22:0] lb_abs  = lb_diff[23] ? (~lb_diff[22:0] + 23'd1) : lb_diff[22:0];
    wire        lb_norm_fail = (lb_abs >= GAMMA2_BETA);

    // ct0 norm check (Phase 7): coeff ∈ [gamma2, Q-gamma2] → fail
    // In unsigned representation: fail if val >= gamma2 AND val <= Q - gamma2
    // Equivalently: val ∈ [261888, 8118529]
    wire        ct0_norm_fail_comb;
    assign ct0_norm_fail_comb = (hint_val_b >= GAMMA2) && (hint_val_b <= Q - GAMMA2);

    // z norm check (Phase 5): coeff ∈ [gamma1-beta, Q-(gamma1-beta)] → fail
    wire        z_norm_fail_comb;
    wire [22:0] z_coeff_check;
    assign z_norm_fail_comb = (z_coeff_check >= GAMMA1_BETA) &&
                              (z_coeff_check <= Q - GAMMA1_BETA);

    // MakeHint (Phase 7):
    // hint = (HighBits(adjusted) != HighBits(wcs2))
    // where adjusted = (wcs2 - ct0) mod q
    // We compute HighBits for both using the combinational formula
    reg [22:0] mh_adjusted;
    reg [22:0] mh_wcs2;

    // HighBits of adjusted
    wire [23:0] mh_adj_t0 = {1'b0, mh_adjusted} + 24'd127;
    wire [16:0] mh_adj_t1 = mh_adj_t0[23:7];
    wire [26:0] mh_adj_t2 = {10'd0, mh_adj_t1} + {mh_adj_t1, 10'd0};
    wire [26:0] mh_adj_t3 = mh_adj_t2 + 27'd2097152;
    wire [3:0]  mh_adj_a1 = mh_adj_t3[25:22];

    // HighBits of wcs2
    wire [23:0] mh_wcs2_t0 = {1'b0, mh_wcs2} + 24'd127;
    wire [16:0] mh_wcs2_t1 = mh_wcs2_t0[23:7];
    wire [26:0] mh_wcs2_t2 = {10'd0, mh_wcs2_t1} + {mh_wcs2_t1, 10'd0};
    wire [26:0] mh_wcs2_t3 = mh_wcs2_t2 + 27'd2097152;
    wire [3:0]  mh_wcs2_a1 = mh_wcs2_t3[25:22];

    wire        mh_hint = (mh_adj_a1 != mh_wcs2_a1);

    // FIX: MakeHint adjusted = (wcs2 + ct0) mod q  (spec uses +ct0, was -ct0)
    wire [23:0] mh_sum     = {1'b0, hint_val_a} + {1'b0, hint_val_b};
    wire [23:0] mh_sum_red = (mh_sum >= 24'd8380417) ? (mh_sum - 24'd8380417) : mh_sum;
    wire [22:0] mh_sub_result = mh_sum_red[22:0];

    // ================================================================
    // Keccak absorb mux — combinational
    // ================================================================
    reg [31:0] abs_word;
    reg [1:0]  abs_num;
    reg        abs_last;
    reg        abs_valid;

    assign kec_din       = abs_word;
    assign kec_din_valid = abs_valid;
    assign kec_din_last  = abs_last;
    assign kec_din_num   = abs_num;

    // Squeeze next
    reg sq_next;
    assign kec_dout_next = sq_next;

    // ================================================================
    // Sample data mux — connect Keccak squeeze to sampler
    // ================================================================
    assign sample_din       = kec_dout;
    assign sample_din_valid = kec_dout_valid & phase_streaming & ~sq_wait;  // FIX: block stale re-absorb while keccak advances

    // sample_mode: 3 bits
    reg [2:0] sample_mode_r;
    assign sample_mode = sample_mode_r;

    // ================================================================
    // RAM port mux — direct drive from FSM for Phase 3/5/6/7 reads
    // ================================================================
    reg        ram_a_en_r, ram_a_we_r;
    reg [12:0] ram_a_addr_r;
    reg [22:0] ram_a_wdata_r;
    reg        ram_b_en_r, ram_b_we_r;
    reg [12:0] ram_b_addr_r;
    reg [22:0] ram_b_wdata_r;

    assign ram_a_en    = ram_a_en_r;
    assign ram_a_we    = ram_a_we_r;
    assign ram_a_addr  = ram_a_addr_r;
    assign ram_a_wdata = ram_a_wdata_r;
    assign ram_b_en    = ram_b_en_r;
    assign ram_b_we    = ram_b_we_r;
    assign ram_b_addr  = ram_b_addr_r;
    assign ram_b_wdata = ram_b_wdata_r;

    // z norm read value
    assign z_coeff_check = ram_a_rdata;

    // Round module connections (unused for Sign — HighBits/LowBits done combinationally)
    assign round_din       = 23'd0;
    assign round_din_valid = 1'b0;
    assign round_din2      = 23'd0;


    // ================================================================
    // State register
    // ================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            state <= S_IDLE;
        else
            state <= state_next;
    end

    // ================================================================
    // Main FSM — sequential outputs
    // ================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy            <= 1'b0;
            done            <= 1'b0;
            rejected        <= 1'b0;
            sign_valid      <= 1'b0;
            kec_func        <= 2'b00;
            kec_start       <= 1'b0;
            sample_start    <= 1'b0;
            sample_eta_sel  <= 1'b0;
            sample_mode_r   <= 3'd0;
            brg_start       <= 1'b0;
            brg_cmd         <= 2'b00;
            brg_algo_mode   <= 1'b0;
            brg_poly_id     <= 5'd0;
            ntt_mode        <= 1'b0;
            ntt_op          <= 2'b00;
            ntt_start       <= 1'b0;
            alu_start       <= 1'b0;
            alu_algo_mode   <= 1'b0;
            alu_op          <= 2'b00;
            alu_poly_a_id   <= 5'd0;
            alu_poly_b_id   <= 5'd0;
            alu_poly_dst_id <= 5'd0;
            round_start     <= 1'b0;
            round_mode      <= 3'd0;
            cnt_j           <= 5'd0;
            cnt_i           <= 5'd0;
            kappa           <= 16'd0;
            abs_cnt         <= 6'd0;
            sq_wait         <= 1'b0;
            sq_cnt          <= 5'd0;
            sq_next         <= 1'b0;
            started         <= 1'b0;
            coeff_cnt       <= 8'd0;
            norm_fail       <= 1'b0;
            phase_streaming <= 1'b0;
            hb_pack         <= 32'd0;
            hb_nibble_cnt   <= 3'd0;
            p3_poly_cnt     <= 5'd0;
            p3_coeff_cnt    <= 8'd0;
            hb_r            <= 23'd0;
            hint_val_a      <= 23'd0;
            hint_val_b      <= 23'd0;
            hint_cnt_poly   <= 8'd0;
            hint_cnt_total  <= 8'd0;
            hint_total      <= 8'd0;
            mh_adjusted     <= 23'd0;
            mh_wcs2         <= 23'd0;
            ram_a_en_r      <= 1'b0;
            ram_a_we_r      <= 1'b0;
            ram_a_addr_r    <= 13'd0;
            ram_a_wdata_r   <= 23'd0;
            ram_b_en_r      <= 1'b0;
            ram_b_we_r      <= 1'b0;
            ram_b_addr_r    <= 13'd0;
            ram_b_wdata_r   <= 23'd0;
            abs_word        <= 32'd0;
            abs_num         <= 2'd0;
            abs_last        <= 1'b0;
            abs_valid       <= 1'b0;
        end else begin
            // One-shot pulse clearing
            kec_start    <= 1'b0;
            sample_start <= 1'b0;
            brg_start    <= 1'b0;
            ntt_start    <= 1'b0;
            alu_start    <= 1'b0;
            round_start  <= 1'b0;
            done         <= 1'b0;
            rejected     <= 1'b0;
            abs_valid    <= 1'b0;
            sq_next      <= 1'b0;
            ram_a_en_r   <= 1'b0;
            ram_a_we_r   <= 1'b0;
            ram_b_en_r   <= 1'b0;
            ram_b_we_r   <= 1'b0;

            case (state)

            // ============================================================
            // IDLE
            // ============================================================
            S_IDLE: begin
                if (start && !busy) begin
                    busy       <= 1'b1;
                    sign_valid <= 1'b0;
                    kappa      <= 16'd0;
                    norm_fail  <= 1'b0;
                    cnt_j      <= 5'd0;
                    started    <= 1'b0;
                    hint_cnt_total <= 8'd0;
                end
            end

            // ============================================================
            // Phase 0: Pre-compute NTTs for s1, s2, t0 + generate rhoprime
            // ============================================================

            // --- NTT(s1[j]) for j=0..4 ---
            S_P0_NTT_S1_START: begin
                started <= 1'b0;
            end

            S_P0_NTT_S1_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;  // Dilithium
                    brg_poly_id   <= SL_S1 + cnt_j[4:0];
                    started       <= 1'b1;
                end
            end

            S_P0_NTT_S1_WAIT: begin
                started <= 1'b0;
                // wait for bridge done
            end

            S_P0_NTT_S1_STORE: begin
                if (!started) begin
                    // NTT forward
                    ntt_mode  <= 1'b1;  // Dilithium
                    ntt_op    <= NTT_FWD;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P0_NTT_S1_SWAIT: begin
                if (ntt_done) begin  // FIX: started stays 1 after NTT launch; gate store issue on ntt_done only
                    // Store result back
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_S1 + cnt_j[4:0];
                    started       <= 1'b1;
                end else if (brg_done && started) begin
                    if (cnt_j < DIL_L - 1) begin
                        cnt_j   <= cnt_j + 1;
                        started <= 1'b0;
                    end else begin
                        cnt_j   <= 5'd0;
                        started <= 1'b0;
                    end
                end
            end

            // --- NTT(s2[i]) for i=0..5 ---
            S_P0_NTT_S2_START: begin
                started <= 1'b0;
            end

            S_P0_NTT_S2_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_S2 + cnt_i[4:0];
                    started       <= 1'b1;
                end
            end

            S_P0_NTT_S2_WAIT: begin
                started <= 1'b0;
            end

            S_P0_NTT_S2_STORE: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_FWD;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P0_NTT_S2_SWAIT: begin
                if (ntt_done) begin  // FIX: started stays 1 after NTT launch; gate store issue on ntt_done only
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_S2 + cnt_i[4:0];
                    started       <= 1'b1;
                end else if (brg_done && started) begin
                    if (cnt_i < DIL_K - 1) begin
                        cnt_i   <= cnt_i + 1;
                        started <= 1'b0;
                    end else begin
                        cnt_i   <= 5'd0;
                        started <= 1'b0;
                    end
                end
            end

            // --- NTT(t0[i]) for i=0..5 ---
            S_P0_NTT_T0_START: begin
                started <= 1'b0;
            end

            S_P0_NTT_T0_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_T0 + cnt_i[4:0];
                    started       <= 1'b1;
                end
            end

            S_P0_NTT_T0_WAIT: begin
                started <= 1'b0;
            end

            S_P0_NTT_T0_STORE: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_FWD;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P0_NTT_T0_SWAIT: begin
                if (ntt_done) begin  // FIX: started stays 1 after NTT launch; gate store issue on ntt_done only
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_T0 + cnt_i[4:0];
                    started       <= 1'b1;
                end else if (brg_done && started) begin
                    if (cnt_i < DIL_K - 1) begin
                        cnt_i   <= cnt_i + 1;
                        started <= 1'b0;
                    end else begin
                        cnt_i   <= 5'd0;
                        started <= 1'b0;
                    end
                end
            end


            // --- rhoprime = SHAKE256(K || rnd || mu) → 64 bytes ---
            S_P0_RHOP_INIT: begin
                kec_func  <= KEC_SHAKE256;
                kec_start <= 1'b1;
                abs_cnt   <= 6'd0;
                sq_cnt    <= 5'd0;   // FIX: init squeeze counters
                sq_wait   <= 1'b0;
                started   <= 1'b0;
            end

            S_P0_RHOP_ABS: begin
                // Absorb K(8w) || rnd(8w) = 16 words, then transition
                if (kec_din_ready && abs_cnt < 6'd8) begin
                    abs_word  <= K_reg[abs_cnt[2:0]];
                    abs_num   <= 2'd0;
                    abs_last  <= 1'b0;
                    abs_valid <= 1'b1;
                    abs_cnt   <= abs_cnt + 1;
                end else if (kec_din_ready && abs_cnt < 6'd16) begin
                    abs_word  <= rnd_reg[abs_cnt[2:0]];
                    abs_num   <= 2'd0;
                    abs_last  <= 1'b0;
                    abs_valid <= 1'b1;
                    abs_cnt   <= abs_cnt + 1;
                end
                // When abs_cnt reaches 16 → state transition to RHOP_WAIT for mu
            end

            S_P0_RHOP_WAIT: begin
                // Absorb mu[0..15] using coeff_cnt as secondary counter
                if (!started) begin
                    coeff_cnt <= 8'd0;
                    started   <= 1'b1;
                end else if (kec_din_ready && coeff_cnt < 8'd16) begin
                    abs_word  <= mu_reg[coeff_cnt[3:0]];
                    abs_num   <= 2'd0;
                    abs_last  <= (coeff_cnt == 8'd15) ? 1'b1 : 1'b0;
                    abs_valid <= 1'b1;
                    coeff_cnt <= coeff_cnt + 1;
                end else if (coeff_cnt >= 8'd16) begin
                    // All absorbed, wait for Keccak to finish
                    if (!kec_busy) begin
                        sq_cnt  <= 5'd0;
                        sq_wait <= 1'b0;
                        started <= 1'b0;
                    end
                end
            end

            S_P0_RHOP_SQ: begin
                // Squeeze 64 bytes = 16 words from SHAKE256
                if (sq_cnt < 5'd16) begin
                    if (!sq_wait) begin
                        sq_next <= 1'b1;
                        sq_wait <= 1'b1;
                    end else begin
                        sq_wait <= 1'b0;
                        if (kec_dout_valid) begin
                            rhoprime[sq_cnt[3:0]] <= kec_dout;
                            sq_cnt <= sq_cnt + 1;
                        end
                    end
                end else begin
                    // rhoprime ready
                    started <= 1'b0;
                end
            end

            // ============================================================
            // Phase 1: ExpandMask — y[j] = ExpandMask(rhoprime, kappa+j)
            // ============================================================
            S_P1_INIT: begin
                cnt_j         <= 5'd0;
                started       <= 1'b0;
                norm_fail     <= 1'b0;
                hint_cnt_total <= 8'd0;
            end

            S_P1_KEC_INIT: begin
                // Start SHAKE256 for ExpandMask: absorb rhoprime(64B) || LE16(kappa+j)
                kec_func  <= KEC_SHAKE256;
                kec_start <= 1'b1;
                abs_cnt   <= 6'd0;
                started   <= 1'b0;
            end

            S_P1_KEC_ABS: begin
                // Absorb rhoprime[0..15] then 2-byte LE nonce
                if (kec_din_ready) begin
                    if (abs_cnt < 6'd16) begin
                        abs_word  <= rhoprime[abs_cnt[3:0]];
                        abs_num   <= 2'd0;
                        abs_last  <= 1'b0;
                        abs_valid <= 1'b1;
                        abs_cnt   <= abs_cnt + 1;
                    end else if (!started) begin
                        // FIPS 204 ExpandMask nonce = LE16(kappa+j)
                        abs_word  <= {16'd0, kappa + {11'd0, cnt_j}};
                        abs_num   <= 2'b10;  // 2 bytes
                        abs_last  <= 1'b1;
                        abs_valid <= 1'b1;
                        started   <= 1'b1;
                    end
                end
            end

            S_P1_KEC_WAIT: begin
                started <= 1'b0;
                // Wait for Keccak absorb to complete
            end

            S_P1_SAMPLE_START: begin
                if (!started) begin
                    sample_mode_r   <= 3'd4;  // ExpandMask
                    sample_start    <= 1'b1;
                    phase_streaming <= 1'b1;
                    started         <= 1'b1;
                end
            end

            S_P1_SAMPLE_STREAM: begin
                // Stream squeeze data to ExpandMask sampler
                // Sampler drives din_next, we provide squeeze words
                if (sample_din_next_in && !sq_wait) begin
                    sq_next <= 1'b1;
                    sq_wait <= 1'b1;
                end else if (sq_wait) begin
                    sq_wait <= 1'b0;
                end

                // Write sampler output coefficients to poly_ram
                if (sample_coeff_valid_in) begin
                    ram_a_en_r    <= 1'b1;
                    ram_a_we_r    <= 1'b1;
                    ram_a_addr_r  <= {SL_Y + cnt_j[4:0], sample_coeff_idx_in};
                    ram_a_wdata_r <= sample_coeff_in;
                end
            end

            S_P1_SAMPLE_DONE: begin
                phase_streaming <= 1'b0;
                sq_wait         <= 1'b0;
                if (cnt_j < DIL_L - 1) begin
                    cnt_j   <= cnt_j + 1;
                    started <= 1'b0;
                end else begin
                    cnt_j   <= 5'd0;
                    started <= 1'b0;
                end
            end


            // ============================================================
            // Phase 2: w = A·y (column-major optimization)
            // ============================================================
            // For col j=0..4:
            //   NTT(y[j]) → store to TMP_A, then LOAD_B(TMP_A) → bank B
            //   For row i=0..5:
            //     GenA(rho, j, i) via SHAKE128+RejUniform → TMP_A
            //     LOAD_A(TMP_A) → bank A
            //     PMUL → STORE(TMP_MUL)
            //     j==0 ? COPY → w[i] : ADD(w[i], TMP_MUL) → w[i]
            // Then INTT(w[i]) for i=0..5
            S_P2_INIT: begin
                cnt_j   <= 5'd0;
                cnt_i   <= 5'd0;
                started <= 1'b0;
            end

            // NTT(y[j]): load from poly_ram → bank A → NTT → store to TMP_A
            S_P2_NTT_Y_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_Y + cnt_j[4:0];
                    started       <= 1'b1;
                end
            end

            S_P2_NTT_Y_LWAIT: begin
                started <= 1'b0;
            end

            S_P2_NTT_Y_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_FWD;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P2_NTT_Y_WAIT: begin
                started <= 1'b0;
            end

            S_P2_NTT_Y_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_A;
                    started       <= 1'b1;
                end
            end

            S_P2_NTT_Y_SWAIT: begin
                started <= 1'b0;
            end

            // Load NTT(y[j]) to bank B for the entire column
            S_P2_LOADB_NTT_Y: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_B;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_A;
                    started       <= 1'b1;
                end
            end

            S_P2_LOADB_WAIT: begin
                started <= 1'b0;
                cnt_i   <= 5'd0;
            end

            // Generate A[i][j] = ExpandA(rho, j, i) via SHAKE128 + RejUniform
            S_P2_GEN_A_INIT: begin
                kec_func  <= KEC_SHAKE128;
                kec_start <= 1'b1;
                abs_cnt   <= 6'd0;
                started   <= 1'b0;
            end

            S_P2_GEN_A_ABS: begin
                // Absorb rho(8 words) + byte(j) + byte(i)
                if (kec_din_ready) begin
                    if (abs_cnt < 6'd8) begin
                        abs_word  <= rho_reg[abs_cnt];
                        abs_num   <= 2'd0;
                        abs_last  <= 1'b0;
                        abs_valid <= 1'b1;
                        abs_cnt   <= abs_cnt + 1;
                    end else if (!started) begin
                        // 2 bytes: byte(j) || byte(i) — SHAKE128(rho || j || i)
                        abs_word  <= {16'd0, 3'd0, cnt_i, 3'd0, cnt_j};
                        abs_num   <= 2'b10;  // 2 bytes
                        abs_last  <= 1'b1;
                        abs_valid <= 1'b1;
                        started   <= 1'b1;
                    end
                end
            end

            S_P2_GEN_A_KWAIT: begin
                started <= 1'b0;
            end

            S_P2_GEN_A_SAMPLE: begin
                if (!started) begin
                    sample_mode_r   <= 3'd1;  // RejUniform
                    sample_start    <= 1'b1;
                    phase_streaming <= 1'b1;
                    started         <= 1'b1;
                end
            end

            S_P2_GEN_A_STREAM: begin
                // Stream squeeze → RejUniform → coefficients → TMP_A
                if (sample_din_next_in && !sq_wait) begin
                    sq_next <= 1'b1;
                    sq_wait <= 1'b1;
                end else if (sq_wait) begin
                    sq_wait <= 1'b0;
                end

                if (sample_coeff_valid_in) begin
                    ram_a_en_r    <= 1'b1;
                    ram_a_we_r    <= 1'b1;
                    ram_a_addr_r  <= {SL_TMP_A, sample_coeff_idx_in};
                    ram_a_wdata_r <= sample_coeff_in;
                end
            end

            S_P2_GEN_A_DONE: begin
                phase_streaming <= 1'b0;
                sq_wait         <= 1'b0;
                started         <= 1'b0;
            end

            // Load A from TMP_A to bank A
            S_P2_LOAD_A_TMP: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_A;
                    started       <= 1'b1;
                end
            end

            S_P2_LOAD_A_TWAIT: begin
                started <= 1'b0;
            end

            // Pointwise multiply: bank_A * bank_B → bank_A
            S_P2_PMUL_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_PMUL;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P2_PMUL_WAIT: begin
                started <= 1'b0;
            end

            // Store PMUL result to TMP_MUL
            S_P2_STORE_TMP: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P2_STORE_TWAIT: begin
                started <= 1'b0;
            end

            // Accumulate: j==0 ? COPY(TMP_MUL→w[i]) : ADD(w[i]+TMP_MUL→w[i])
            S_P2_ACCUM: begin
                if (!started) begin
                    alu_start       <= 1'b1;
                    alu_algo_mode   <= 1'b1;  // Dilithium
                    if (cnt_j == 5'd0) begin
                        alu_op      <= ALU_COPY;
                        alu_poly_a_id <= SL_TMP_MUL;
                    end else begin
                        alu_op      <= ALU_ADD;
                        alu_poly_a_id <= SL_W + cnt_i[4:0];
                        alu_poly_b_id <= SL_TMP_MUL;
                    end
                    alu_poly_dst_id <= SL_W + cnt_i[4:0];
                    started         <= 1'b1;
                end
            end

            S_P2_ACCUM_WAIT: begin
                started <= 1'b0;
            end

            S_P2_NEXT_ROW: begin
                if (cnt_i < DIL_K - 1) begin
                    cnt_i   <= cnt_i + 1;
                    started <= 1'b0;
                end
                // else → next_col
            end

            S_P2_NEXT_COL: begin
                cnt_i <= 5'd0;
                if (cnt_j < DIL_L - 1) begin
                    cnt_j   <= cnt_j + 1;
                    started <= 1'b0;
                end else begin
                    cnt_j   <= 5'd0;
                    cnt_i   <= 5'd0;
                    started <= 1'b0;
                end
            end

            // INTT(w[i]) for i=0..5
            S_P2_INTT_W_INIT: begin
                cnt_i   <= 5'd0;
                started <= 1'b0;
            end

            S_P2_INTT_W_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_W + cnt_i[4:0];
                    started       <= 1'b1;
                end
            end

            S_P2_INTT_W_LWAIT: begin
                started <= 1'b0;
            end

            S_P2_INTT_W_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_INV;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P2_INTT_W_WAIT: begin
                started <= 1'b0;
            end

            S_P2_INTT_W_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_W + cnt_i[4:0];
                    started       <= 1'b1;
                end
            end

            S_P2_INTT_W_SWAIT: begin
                if (brg_done) begin
                    if (cnt_i < DIL_K - 1) begin
                        cnt_i   <= cnt_i + 1;
                        started <= 1'b0;
                    end else begin
                        started <= 1'b0;
                    end
                end
            end


            // ============================================================
            // Phase 3: c_tilde = SHAKE256(mu || w1Encode(HighBits(w)))
            // ============================================================
            // Absorb mu (16 words), then for each w[i], read coefficients,
            // compute HighBits combinationally, pack 8 × 4-bit nibbles per
            // 32-bit word, absorb each packed word.
            // Then squeeze 48 bytes = 12 words → c_tilde.

            S_P3_INIT: begin
                kec_func  <= KEC_SHAKE256;
                kec_start <= 1'b1;
                abs_cnt   <= 6'd0;
                started   <= 1'b0;
            end

            S_P3_ABS_MU: begin
                // Absorb mu[0..15] — 16 words, not last (w1Encode follows)
                if (kec_din_ready) begin
                    if (abs_cnt < 6'd15) begin
                        abs_word  <= mu_reg[abs_cnt[3:0]];
                        abs_num   <= 2'd0;
                        abs_last  <= 1'b0;
                        abs_valid <= 1'b1;
                        abs_cnt   <= abs_cnt + 1;
                    end else if (abs_cnt == 6'd15 && !started) begin
                        abs_word  <= mu_reg[15];
                        abs_num   <= 2'd0;
                        abs_last  <= 1'b0;  // Not last — w1Encode follows
                        abs_valid <= 1'b1;
                        started   <= 1'b1;
                    end
                end
            end

            S_P3_HB_INIT: begin
                p3_poly_cnt  <= 5'd0;
                p3_coeff_cnt <= 8'd0;
                hb_pack      <= 32'd0;
                hb_nibble_cnt <= 3'd0;
                started      <= 1'b0;
            end

            S_P3_HB_READ: begin
                // Read w[p3_poly_cnt][p3_coeff_cnt] from poly_ram Port A
                ram_a_en_r   <= 1'b1;
                ram_a_we_r   <= 1'b0;
                ram_a_addr_r <= {SL_W + p3_poly_cnt[4:0], p3_coeff_cnt};
            end

            S_P3_HB_LATCH: begin
                // Latch read data into hb_r (1 cycle read latency)
                hb_r <= ram_a_rdata;
            end

            S_P3_HB_PACK: begin
                // hb_a1 is now valid (combinational from hb_r)
                // Pack into 32-bit word: nibble 0 at bits [3:0], nibble 7 at [31:28]
                hb_pack <= hb_pack | ({28'd0, hb_a1} << (hb_nibble_cnt * 4));
                hb_nibble_cnt <= hb_nibble_cnt + 1;
                p3_coeff_cnt  <= p3_coeff_cnt + 1;
            end

            S_P3_HB_ABSORB: begin
                // When 8 nibbles packed (nibble_cnt wrapped to 0) or at end of poly
                if (kec_din_ready) begin
                    // Check if this is the very last word of the last poly
                    abs_last <= (p3_poly_cnt == DIL_K - 1) && (p3_coeff_cnt == 8'd0);
                    abs_word  <= hb_pack;
                    abs_num   <= 2'd0;
                    abs_valid <= 1'b1;
                    hb_pack   <= 32'd0;
                    hb_nibble_cnt <= 3'd0;
                end
            end

            S_P3_HB_NEXT_POLY: begin
                if (p3_poly_cnt < DIL_K - 1) begin
                    p3_poly_cnt  <= p3_poly_cnt + 1;
                    p3_coeff_cnt <= 8'd0;
                    started      <= 1'b0;
                end else begin
                    started <= 1'b0;
                end
            end

            S_P3_KEC_FINISH: begin
                // Wait for Keccak to finish absorb
                started <= 1'b0;
                sq_cnt  <= 5'd0;
                sq_wait <= 1'b0;
            end

            S_P3_SQ_CTILDE: begin
                // Squeeze 48 bytes = 12 words → c_tilde
                if (sq_cnt < 5'd12) begin
                    if (!sq_wait) begin
                        sq_next <= 1'b1;
                        sq_wait <= 1'b1;
                    end else begin
                        sq_wait <= 1'b0;
                        if (kec_dout_valid) begin
                            ctilde_mem[sq_cnt[3:0]] <= kec_dout;
                            sq_cnt <= sq_cnt + 1;
                        end
                    end
                end else begin
                    started <= 1'b0;
                end
            end

            // ============================================================
            // Phase 4: SampleInBall(c_tilde) → c → NTT(c) → c_hat
            // ============================================================
            S_P4_KEC_INIT: begin
                // SHAKE256(c_tilde)
                kec_func  <= KEC_SHAKE256;
                kec_start <= 1'b1;
                abs_cnt   <= 6'd0;
                started   <= 1'b0;
            end

            S_P4_KEC_ABS: begin
                // Absorb c_tilde[0..11]  (12 words = 48 bytes)
                if (kec_din_ready) begin
                    if (abs_cnt < 6'd11) begin
                        abs_word  <= ctilde_mem[abs_cnt];
                        abs_num   <= 2'd0;
                        abs_last  <= 1'b0;
                        abs_valid <= 1'b1;
                        abs_cnt   <= abs_cnt + 1;
                    end else if (abs_cnt == 6'd11 && !started) begin
                        abs_word  <= ctilde_mem[11];
                        abs_num   <= 2'd0;
                        abs_last  <= 1'b1;
                        abs_valid <= 1'b1;
                        started   <= 1'b1;
                    end
                end
            end

            S_P4_KEC_WAIT: begin
                started <= 1'b0;
            end

            S_P4_SIB_START: begin
                if (!started) begin
                    sample_mode_r   <= 3'd5;  // SampleInBall
                    sample_start    <= 1'b1;
                    phase_streaming <= 1'b1;
                    started         <= 1'b1;
                end
            end

            S_P4_SIB_STREAM: begin
                // Stream squeeze → SampleInBall → coefficients → SL_CHAT
                if (sample_din_next_in && !sq_wait) begin
                    sq_next <= 1'b1;
                    sq_wait <= 1'b1;
                end else if (sq_wait) begin
                    sq_wait <= 1'b0;
                end

                if (sample_coeff_valid_in) begin
                    ram_a_en_r    <= 1'b1;
                    ram_a_we_r    <= 1'b1;
                    ram_a_addr_r  <= {SL_CHAT, sample_coeff_idx_in};
                    ram_a_wdata_r <= sample_coeff_in;
                end
            end

            S_P4_SIB_DONE: begin
                phase_streaming <= 1'b0;
                sq_wait         <= 1'b0;
                started         <= 1'b0;
            end

            // NTT(c) → c_hat
            S_P4_NTT_C_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_CHAT;
                    started       <= 1'b1;
                end
            end

            S_P4_NTT_C_LWAIT: begin
                started <= 1'b0;
            end

            S_P4_NTT_C_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_FWD;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P4_NTT_C_WAIT: begin
                started <= 1'b0;
            end

            S_P4_NTT_C_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_CHAT;
                    started       <= 1'b1;
                end
            end

            S_P4_NTT_C_SWAIT: begin
                started <= 1'b0;
            end


            // ============================================================
            // Phase 5: z = y + INTT(c_hat · s1_hat), norm check
            // ============================================================
            // Load c_hat to bank B ONCE, then for each j=0..4:
            //   LOAD_A(s1_hat[j]) → PMUL → STORE_A(TMP_MUL)
            //   LOAD_A(TMP_MUL) → INTT → STORE_A(TMP_MUL)
            //   ALU: ADD(y[j] + TMP_MUL → z=y_slot[j])
            //   Scan z[j] for norm check: |z| >= gamma1 - beta

            S_P5_INIT: begin
                cnt_j   <= 5'd0;
                started <= 1'b0;
            end

            // Load c_hat to bank B — stays there for all of Phases 5, 6, 7
            S_P5_LOAD_CHAT_B: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_B;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_CHAT;
                    started       <= 1'b1;
                end
            end

            S_P5_LOAD_CHAT_BW: begin
                started <= 1'b0;
            end

            // Load s1_hat[j] to bank A
            S_P5_LOAD_S1: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_S1 + cnt_j[4:0];
                    started       <= 1'b1;
                end
            end

            S_P5_LOAD_S1_W: begin
                started <= 1'b0;
            end

            // PMUL: bank_A(s1_hat) * bank_B(c_hat) → bank_A
            S_P5_PMUL5: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_PMUL;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P5_PMUL5_W: begin
                started <= 1'b0;
            end

            // Store PMUL result to TMP_MUL
            S_P5_STORE5: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P5_STORE5_W: begin
                started <= 1'b0;
            end

            // INTT: load TMP_MUL → bank A → INTT → store back
            S_P5_INTT5_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P5_INTT5_LWAIT: begin
                started <= 1'b0;
            end

            S_P5_INTT5_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_INV;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P5_INTT5_WAIT: begin
                started <= 1'b0;
            end

            S_P5_INTT5_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P5_INTT5_SWAIT: begin
                started <= 1'b0;
            end

            // ALU: ADD(y[j] + TMP_MUL → y_slot[j])  — z overwrites y
            S_P5_ALU_ADD: begin
                if (!started) begin
                    alu_start       <= 1'b1;
                    alu_algo_mode   <= 1'b1;
                    alu_op          <= ALU_ADD;
                    alu_poly_a_id   <= SL_Y + cnt_j[4:0];
                    alu_poly_b_id   <= SL_TMP_MUL;
                    alu_poly_dst_id <= SL_Y + cnt_j[4:0];
                    started         <= 1'b1;
                end
            end

            S_P5_ALU_ADD_W: begin
                started <= 1'b0;
            end

            // Norm check z[j]: scan 256 coefficients
            S_P5_NORM_Z_INIT: begin
                coeff_cnt <= 8'd0;
                started   <= 1'b0;
            end

            S_P5_NORM_Z_READ: begin
                // Read z[j][coeff_cnt] from poly_ram Port A
                ram_a_en_r   <= 1'b1;
                ram_a_we_r   <= 1'b0;
                ram_a_addr_r <= {SL_Y + cnt_j[4:0], coeff_cnt};
            end

            S_P5_NORM_Z_CHECK: begin
                // z_coeff_check = ram_a_rdata (assigned combinationally)
                // z_norm_fail_comb checks if val ∈ [gamma1-beta, Q-(gamma1-beta)]
                if (z_norm_fail_comb)
                    norm_fail <= 1'b1;

                if (coeff_cnt < 8'd255) begin
                    coeff_cnt <= coeff_cnt + 1;
                end
                // else done with this poly
            end

            S_P5_NEXT_J5: begin
                if (norm_fail) begin
                    // Will reject
                end else if (cnt_j < DIL_L - 1) begin
                    cnt_j   <= cnt_j + 1;
                    started <= 1'b0;
                end else begin
                    started <= 1'b0;
                end
            end


            // ============================================================
            // Phase 6: r0 = LowBits(w - cs2), norm check
            // ============================================================
            // Bank B still holds c_hat from Phase 5.
            // For each i=0..5:
            //   LOAD_A(s2_hat[i]) → PMUL → STORE(TMP_MUL)
            //   INTT(TMP_MUL) → STORE(TMP_MUL)
            //   ALU: SUB(w[i] - TMP_MUL → w[i])   — w becomes (w - cs2)
            //   Read (w-cs2)[i] coeff-by-coeff, compute LowBits norm combinationally

            S_P6_INIT: begin
                cnt_i   <= 5'd0;
                started <= 1'b0;
            end

            // Load s2_hat[i] to bank A
            S_P6_LOAD_S2: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_S2 + cnt_i[4:0];
                    started       <= 1'b1;
                end
            end

            S_P6_LOAD_S2_W: begin
                started <= 1'b0;
            end

            S_P6_PMUL6: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_PMUL;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P6_PMUL6_W: begin
                started <= 1'b0;
            end

            S_P6_STORE6: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P6_STORE6_W: begin
                started <= 1'b0;
            end

            S_P6_INTT6_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P6_INTT6_LWAIT: begin
                started <= 1'b0;
            end

            S_P6_INTT6_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_INV;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P6_INTT6_WAIT: begin
                started <= 1'b0;
            end

            S_P6_INTT6_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P6_INTT6_SWAIT: begin
                started <= 1'b0;
            end

            // ALU: SUB(w[i] - TMP_MUL → w[i])
            S_P6_ALU_SUB: begin
                if (!started) begin
                    alu_start       <= 1'b1;
                    alu_algo_mode   <= 1'b1;
                    alu_op          <= ALU_SUB;
                    alu_poly_a_id   <= SL_W + cnt_i[4:0];
                    alu_poly_b_id   <= SL_TMP_MUL;
                    alu_poly_dst_id <= SL_W + cnt_i[4:0];
                    started         <= 1'b1;
                end
            end

            S_P6_ALU_SUB_W: begin
                started <= 1'b0;
            end

            // LowBits norm check: read (w-cs2)[i], compute combinationally
            S_P6_LB_INIT: begin
                coeff_cnt <= 8'd0;
                started   <= 1'b0;
            end

            S_P6_LB_READ: begin
                // Read (w-cs2)[i][coeff_cnt] from poly_ram Port A
                ram_a_en_r   <= 1'b1;
                ram_a_we_r   <= 1'b0;
                ram_a_addr_r <= {SL_W + cnt_i[4:0], coeff_cnt};
                // Also latch previous read result into hb_r for LowBits calc
                // (pipeline: read cycle N, latch cycle N+1)
            end

            S_P6_LB_CHECK: begin
                // Latch read data for LowBits computation
                hb_r <= ram_a_rdata;
                // lb_norm_fail is combinational from hb_r — but hb_r just changed
                // So we check the PREVIOUS coefficient's result.
                // We need to pipeline this. Let's use a delayed check approach:
                // On first iteration (coeff_cnt==0), skip check.
                // On subsequent iterations, check the combinational result
                // which uses the hb_r we set LAST cycle.
                if (coeff_cnt > 8'd0 && lb_norm_fail)
                    norm_fail <= 1'b1;

                if (coeff_cnt < 8'd255) begin
                    coeff_cnt <= coeff_cnt + 1;
                end else begin
                    // Last coefficient: need one more cycle to check it
                    // Will be checked in NEXT_I6
                end
            end

            S_P6_NEXT_I6: begin
                // Check the last coefficient's LowBits norm
                if (lb_norm_fail)
                    norm_fail <= 1'b1;

                if (norm_fail) begin
                    // Will reject
                end else if (cnt_i < DIL_K - 1) begin
                    cnt_i   <= cnt_i + 1;
                    started <= 1'b0;
                end else begin
                    started <= 1'b0;
                end
            end


            // ============================================================
            // Phase 7: ct0 = INTT(c_hat · t0_hat), norm + MakeHint
            // ============================================================
            // Bank B still holds c_hat.
            // For each i=0..5:
            //   LOAD_A(t0_hat[i]) → PMUL → STORE(TMP_MUL)
            //   INTT(TMP_MUL) → STORE(TMP_MUL)   ← ct0[i] now in poly_ram
            //   Combined: dual-port read loop over 256 coefficients:
            //     Port A reads (w-cs2)[i] = w_slot[i]
            //     Port B reads ct0 = TMP_MUL[k]
            //     Check ct0 norm: |ct0| >= gamma2 → reject
            //     Compute adjusted = (wcs2 - ct0) mod q
            //     hint = HighBits(adjusted) != HighBits(wcs2)
            //     Write hint (0 or 1) to w_slot[i][k] (overwriting w-cs2)
            //     Accumulate hint count

            S_P7_INIT: begin
                cnt_i          <= 5'd0;
                hint_cnt_total <= 8'd0;
                started        <= 1'b0;
            end

            // Load t0_hat[i] to bank A
            S_P7_LOAD_T0: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_T0 + cnt_i[4:0];
                    started       <= 1'b1;
                end
            end

            S_P7_LOAD_T0_W: begin
                started <= 1'b0;
            end

            S_P7_PMUL7: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_PMUL;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P7_PMUL7_W: begin
                started <= 1'b0;
            end

            S_P7_STORE7: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P7_STORE7_W: begin
                started <= 1'b0;
            end

            S_P7_INTT7_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P7_INTT7_LWAIT: begin
                started <= 1'b0;
            end

            S_P7_INTT7_GO: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;
                    ntt_op    <= NTT_INV;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end
            end

            S_P7_INTT7_WAIT: begin
                started <= 1'b0;
            end

            S_P7_INTT7_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP_MUL;
                    started       <= 1'b1;
                end
            end

            S_P7_INTT7_SWAIT: begin
                started <= 1'b0;
            end

            // Combined ct0 norm check + MakeHint
            S_P7_HINT_INIT: begin
                coeff_cnt     <= 8'd0;
                hint_cnt_poly <= 8'd0;
                started       <= 1'b0;
            end

            S_P7_HINT_READ: begin
                // Dual-port read:
                // Port A: (w-cs2)[i][coeff_cnt]
                ram_a_en_r   <= 1'b1;
                ram_a_we_r   <= 1'b0;
                ram_a_addr_r <= {SL_W + cnt_i[4:0], coeff_cnt};
                // Port B: ct0 = TMP_MUL[coeff_cnt]
                ram_b_en_r   <= 1'b1;
                ram_b_we_r   <= 1'b0;
                ram_b_addr_r <= {SL_TMP_MUL, coeff_cnt};
            end

            S_P7_HINT_LATCH: begin
                // Latch dual-port read results (1-cycle latency)
                hint_val_a <= ram_a_rdata;  // wcs2
                hint_val_b <= ram_b_rdata;  // ct0
            end

            S_P7_HINT_EVAL: begin
                // ct0 norm check: fail if ct0 ∈ [gamma2, Q-gamma2]
                if (ct0_norm_fail_comb)
                    norm_fail <= 1'b1;

                // Compute MakeHint:
                // adjusted = (wcs2 - ct0) mod q
                mh_adjusted <= mh_sub_result;
                mh_wcs2     <= hint_val_a;
                // mh_hint will be valid next cycle (combinational from mh_adjusted, mh_wcs2)
                // But we can compute it now since mh_sub_result is combinational from hint_val_a/b
                // Let's register and use in HINT_WRITE
            end

            S_P7_HINT_WRITE: begin
                // mh_hint is now valid (from registered mh_adjusted, mh_wcs2)
                // Write hint bit to w_slot[i][coeff_cnt] (reusing w slot for hints)
                ram_a_en_r    <= 1'b1;
                ram_a_we_r    <= 1'b1;
                ram_a_addr_r  <= {SL_W + cnt_i[4:0], coeff_cnt};
                ram_a_wdata_r <= {22'd0, mh_hint};

                // Update hint count
                if (mh_hint) begin
                    hint_cnt_poly  <= hint_cnt_poly + 1;
                    hint_cnt_total <= hint_cnt_total + 1;
                end

                // Check omega limit
                if (hint_cnt_total + (mh_hint ? 8'd1 : 8'd0) > OMEGA)
                    norm_fail <= 1'b1;

                if (coeff_cnt < 8'd255) begin
                    coeff_cnt <= coeff_cnt + 1;
                end
            end

            S_P7_NEXT_I7: begin
                if (norm_fail) begin
                    // Will reject
                end else if (cnt_i < DIL_K - 1) begin
                    cnt_i   <= cnt_i + 1;
                    started <= 1'b0;
                end else begin
                    // All polynomials done, signature complete!
                    hint_total <= hint_cnt_total;
                    started    <= 1'b0;
                end
            end

            // ============================================================
            // DONE / REJECT
            // ============================================================
            S_DONE: begin
                sign_valid <= 1'b1;
                done       <= 1'b1;
                busy       <= 1'b0;
            end

            S_REJECT: begin
                rejected  <= 1'b1;
                norm_fail <= 1'b0;
                kappa     <= kappa + DIL_L;
                // Loop back to Phase 1
            end

            default: ;

            endcase
        end
    end


    // ================================================================
    // Next-state combinational logic
    // ================================================================
    always @(*) begin
        state_next = state;  // default: hold

        case (state)

        S_IDLE:
            if (start) state_next = S_P0_NTT_S1_START;

        // --- Phase 0: NTT(s1) ---
        S_P0_NTT_S1_START: state_next = S_P0_NTT_S1_LOAD;

        S_P0_NTT_S1_LOAD:
            if (started) state_next = S_P0_NTT_S1_WAIT;

        S_P0_NTT_S1_WAIT:
            if (brg_done) state_next = S_P0_NTT_S1_STORE;

        S_P0_NTT_S1_STORE:
            if (started) state_next = S_P0_NTT_S1_SWAIT;

        S_P0_NTT_S1_SWAIT:
            if (brg_done && started) begin
                if (cnt_j < DIL_L - 1)
                    state_next = S_P0_NTT_S1_LOAD;
                else
                    state_next = S_P0_NTT_S2_START;
            end

        // --- Phase 0: NTT(s2) ---
        S_P0_NTT_S2_START: state_next = S_P0_NTT_S2_LOAD;

        S_P0_NTT_S2_LOAD:
            if (started) state_next = S_P0_NTT_S2_WAIT;

        S_P0_NTT_S2_WAIT:
            if (brg_done) state_next = S_P0_NTT_S2_STORE;

        S_P0_NTT_S2_STORE:
            if (started) state_next = S_P0_NTT_S2_SWAIT;

        S_P0_NTT_S2_SWAIT:
            if (brg_done && started) begin
                if (cnt_i < DIL_K - 1)
                    state_next = S_P0_NTT_S2_LOAD;
                else
                    state_next = S_P0_NTT_T0_START;
            end

        // --- Phase 0: NTT(t0) ---
        S_P0_NTT_T0_START: state_next = S_P0_NTT_T0_LOAD;

        S_P0_NTT_T0_LOAD:
            if (started) state_next = S_P0_NTT_T0_WAIT;

        S_P0_NTT_T0_WAIT:
            if (brg_done) state_next = S_P0_NTT_T0_STORE;

        S_P0_NTT_T0_STORE:
            if (started) state_next = S_P0_NTT_T0_SWAIT;

        S_P0_NTT_T0_SWAIT:
            if (brg_done && started) begin
                if (cnt_i < DIL_K - 1)
                    state_next = S_P0_NTT_T0_LOAD;
                else
                    state_next = S_P0_RHOP_INIT;
            end

        // --- Phase 0: rhoprime ---
        S_P0_RHOP_INIT: state_next = S_P0_RHOP_ABS;

        S_P0_RHOP_ABS:
            if (abs_cnt >= 6'd16) state_next = S_P0_RHOP_WAIT;

        S_P0_RHOP_WAIT:
            if (started && coeff_cnt >= 8'd16)  // FIX: keccak stays busy until squeeze done
                state_next = S_P0_RHOP_SQ;

        S_P0_RHOP_SQ:
            if (sq_cnt >= 5'd16) state_next = S_P1_INIT;

        // --- Phase 1: ExpandMask ---
        S_P1_INIT:     state_next = S_P1_KEC_INIT;
        S_P1_KEC_INIT: state_next = S_P1_KEC_ABS;

        S_P1_KEC_ABS:
            if (started) state_next = S_P1_KEC_WAIT;

        S_P1_KEC_WAIT:
            if (kec_dout_valid) state_next = S_P1_SAMPLE_START;

        S_P1_SAMPLE_START:
            if (started) state_next = S_P1_SAMPLE_STREAM;

        S_P1_SAMPLE_STREAM:
            if (sample_done_in) state_next = S_P1_SAMPLE_DONE;

        S_P1_SAMPLE_DONE: begin
            if (cnt_j < DIL_L - 1)
                state_next = S_P1_KEC_INIT;
            else
                state_next = S_P2_INIT;
        end

        // --- Phase 2: w = A·y ---
        S_P2_INIT:         state_next = S_P2_NTT_Y_LOAD;
        S_P2_NTT_Y_LOAD:   if (started) state_next = S_P2_NTT_Y_LWAIT;
        S_P2_NTT_Y_LWAIT:  if (brg_done) state_next = S_P2_NTT_Y_GO;
        S_P2_NTT_Y_GO:     if (started) state_next = S_P2_NTT_Y_WAIT;
        S_P2_NTT_Y_WAIT:   if (ntt_done) state_next = S_P2_NTT_Y_STORE;
        S_P2_NTT_Y_STORE:  if (started) state_next = S_P2_NTT_Y_SWAIT;
        S_P2_NTT_Y_SWAIT:  if (brg_done) state_next = S_P2_LOADB_NTT_Y;

        S_P2_LOADB_NTT_Y:  if (started) state_next = S_P2_LOADB_WAIT;
        S_P2_LOADB_WAIT:    if (brg_done) state_next = S_P2_GEN_A_INIT;

        S_P2_GEN_A_INIT:   state_next = S_P2_GEN_A_ABS;

        S_P2_GEN_A_ABS:
            if (started) state_next = S_P2_GEN_A_KWAIT;

        S_P2_GEN_A_KWAIT:
            if (kec_dout_valid) state_next = S_P2_GEN_A_SAMPLE;

        S_P2_GEN_A_SAMPLE:
            if (started) state_next = S_P2_GEN_A_STREAM;

        S_P2_GEN_A_STREAM:
            if (sample_done_in) state_next = S_P2_GEN_A_DONE;

        S_P2_GEN_A_DONE:   state_next = S_P2_LOAD_A_TMP;

        S_P2_LOAD_A_TMP:   if (started) state_next = S_P2_LOAD_A_TWAIT;
        S_P2_LOAD_A_TWAIT: if (brg_done) state_next = S_P2_PMUL_GO;
        S_P2_PMUL_GO:      if (started) state_next = S_P2_PMUL_WAIT;
        S_P2_PMUL_WAIT:    if (ntt_done) state_next = S_P2_STORE_TMP;
        S_P2_STORE_TMP:    if (started) state_next = S_P2_STORE_TWAIT;
        S_P2_STORE_TWAIT:  if (brg_done) state_next = S_P2_ACCUM;
        S_P2_ACCUM:        if (started) state_next = S_P2_ACCUM_WAIT;
        S_P2_ACCUM_WAIT:   if (alu_done) state_next = S_P2_NEXT_ROW;

        S_P2_NEXT_ROW: begin
            if (cnt_i < DIL_K - 1)
                state_next = S_P2_GEN_A_INIT;
            else
                state_next = S_P2_NEXT_COL;
        end

        S_P2_NEXT_COL: begin
            if (cnt_j < DIL_L - 1)
                state_next = S_P2_NTT_Y_LOAD;
            else
                state_next = S_P2_INTT_W_INIT;
        end

        S_P2_INTT_W_INIT:  state_next = S_P2_INTT_W_LOAD;
        S_P2_INTT_W_LOAD:  if (started) state_next = S_P2_INTT_W_LWAIT;
        S_P2_INTT_W_LWAIT: if (brg_done) state_next = S_P2_INTT_W_GO;
        S_P2_INTT_W_GO:    if (started) state_next = S_P2_INTT_W_WAIT;
        S_P2_INTT_W_WAIT:  if (ntt_done) state_next = S_P2_INTT_W_STORE;
        S_P2_INTT_W_STORE: if (started) state_next = S_P2_INTT_W_SWAIT;

        S_P2_INTT_W_SWAIT:
            if (brg_done) begin
                if (cnt_i < DIL_K - 1)
                    state_next = S_P2_INTT_W_LOAD;
                else
                    state_next = S_P3_INIT;
            end

        // --- Phase 3: Challenge hash ---
        S_P3_INIT:     state_next = S_P3_ABS_MU;

        S_P3_ABS_MU:
            if (started) state_next = S_P3_HB_INIT;

        S_P3_HB_INIT:  state_next = S_P3_HB_READ;

        S_P3_HB_READ:  state_next = S_P3_HB_RWAIT;  // FIX: BRAM 1-cyc read latency
        S_P3_HB_RWAIT: state_next = S_P3_HB_LATCH;
        S_P3_HB_LATCH: state_next = S_P3_HB_PACK;

        S_P3_HB_PACK: begin
            if (hb_nibble_cnt == 3'd7) begin
                // 8 nibbles packed → absorb
                state_next = S_P3_HB_ABSORB;
            end else begin
                // More nibbles to pack
                state_next = S_P3_HB_READ;
            end
        end

        S_P3_HB_ABSORB: begin
            if (kec_din_ready) begin
                if (p3_coeff_cnt == 8'd0 && p3_poly_cnt == DIL_K - 1) begin
                    // Just absorbed the last word of the last poly
                    // (coeff_cnt wrapped to 0 after reaching 255)
                    // Wait: p3_coeff_cnt incremented in PACK. After 256 coefficients
                    // (packed as 32 words of 8 nibbles each), coeff_cnt wraps to 0.
                    state_next = S_P3_KEC_FINISH;
                end else if (p3_coeff_cnt == 8'd0 && p3_poly_cnt < DIL_K - 1) begin
                    state_next = S_P3_HB_NEXT_POLY;
                end else begin
                    state_next = S_P3_HB_READ;
                end
            end
        end

        S_P3_HB_NEXT_POLY: state_next = S_P3_HB_READ;

        S_P3_KEC_FINISH:
            if (kec_dout_valid) state_next = S_P3_SQ_CTILDE;

        S_P3_SQ_CTILDE:
            if (sq_cnt >= 5'd12) state_next = S_P4_KEC_INIT;

        // --- Phase 4: SampleInBall → NTT(c) ---
        S_P4_KEC_INIT:    state_next = S_P4_KEC_ABS;

        S_P4_KEC_ABS:
            if (started) state_next = S_P4_KEC_WAIT;

        S_P4_KEC_WAIT:
            if (kec_dout_valid) state_next = S_P4_SIB_START;

        S_P4_SIB_START:
            if (started) state_next = S_P4_SIB_STREAM;

        S_P4_SIB_STREAM:
            if (sample_done_in) state_next = S_P4_SIB_DONE;

        S_P4_SIB_DONE:     state_next = S_P4_NTT_C_LOAD;

        S_P4_NTT_C_LOAD:   if (started) state_next = S_P4_NTT_C_LWAIT;
        S_P4_NTT_C_LWAIT:  if (brg_done) state_next = S_P4_NTT_C_GO;
        S_P4_NTT_C_GO:     if (started) state_next = S_P4_NTT_C_WAIT;
        S_P4_NTT_C_WAIT:   if (ntt_done) state_next = S_P4_NTT_C_STORE;
        S_P4_NTT_C_STORE:  if (started) state_next = S_P4_NTT_C_SWAIT;
        S_P4_NTT_C_SWAIT:  if (brg_done) state_next = S_P5_INIT;

        // --- Phase 5: z = y + cs1 ---
        S_P5_INIT:          state_next = S_P5_LOAD_CHAT_B;
        S_P5_LOAD_CHAT_B:   if (started) state_next = S_P5_LOAD_CHAT_BW;
        S_P5_LOAD_CHAT_BW:  if (brg_done) state_next = S_P5_LOAD_S1;
        S_P5_LOAD_S1:       if (started) state_next = S_P5_LOAD_S1_W;
        S_P5_LOAD_S1_W:     if (brg_done) state_next = S_P5_PMUL5;
        S_P5_PMUL5:         if (started) state_next = S_P5_PMUL5_W;
        S_P5_PMUL5_W:       if (ntt_done) state_next = S_P5_STORE5;
        S_P5_STORE5:        if (started) state_next = S_P5_STORE5_W;
        S_P5_STORE5_W:      if (brg_done) state_next = S_P5_INTT5_LOAD;
        S_P5_INTT5_LOAD:    if (started) state_next = S_P5_INTT5_LWAIT;
        S_P5_INTT5_LWAIT:   if (brg_done) state_next = S_P5_INTT5_GO;
        S_P5_INTT5_GO:      if (started) state_next = S_P5_INTT5_WAIT;
        S_P5_INTT5_WAIT:    if (ntt_done) state_next = S_P5_INTT5_STORE;
        S_P5_INTT5_STORE:   if (started) state_next = S_P5_INTT5_SWAIT;
        S_P5_INTT5_SWAIT:   if (brg_done) state_next = S_P5_ALU_ADD;
        S_P5_ALU_ADD:        if (started) state_next = S_P5_ALU_ADD_W;
        S_P5_ALU_ADD_W:      if (alu_done) state_next = S_P5_NORM_Z_INIT;
        S_P5_NORM_Z_INIT:    state_next = S_P5_NORM_Z_READ;
        S_P5_NORM_Z_READ:    state_next = S_P5_NORM_Z_CHECK;

        S_P5_NORM_Z_CHECK: begin
            if (norm_fail || z_norm_fail_comb)
                state_next = S_REJECT;
            else if (coeff_cnt < 8'd255)
                state_next = S_P5_NORM_Z_READ;
            else
                state_next = S_P5_NEXT_J5;
        end

        S_P5_NEXT_J5: begin
            if (norm_fail)
                state_next = S_REJECT;
            else if (cnt_j < DIL_L - 1)
                state_next = S_P5_LOAD_S1;
            else
                state_next = S_P6_INIT;
        end

        // --- Phase 6: LowBits norm ---
        S_P6_INIT:          state_next = S_P6_LOAD_S2;
        S_P6_LOAD_S2:       if (started) state_next = S_P6_LOAD_S2_W;
        S_P6_LOAD_S2_W:     if (brg_done) state_next = S_P6_PMUL6;
        S_P6_PMUL6:         if (started) state_next = S_P6_PMUL6_W;
        S_P6_PMUL6_W:       if (ntt_done) state_next = S_P6_STORE6;
        S_P6_STORE6:        if (started) state_next = S_P6_STORE6_W;
        S_P6_STORE6_W:      if (brg_done) state_next = S_P6_INTT6_LOAD;
        S_P6_INTT6_LOAD:    if (started) state_next = S_P6_INTT6_LWAIT;
        S_P6_INTT6_LWAIT:   if (brg_done) state_next = S_P6_INTT6_GO;
        S_P6_INTT6_GO:      if (started) state_next = S_P6_INTT6_WAIT;
        S_P6_INTT6_WAIT:    if (ntt_done) state_next = S_P6_INTT6_STORE;
        S_P6_INTT6_STORE:   if (started) state_next = S_P6_INTT6_SWAIT;
        S_P6_INTT6_SWAIT:   if (brg_done) state_next = S_P6_ALU_SUB;
        S_P6_ALU_SUB:        if (started) state_next = S_P6_ALU_SUB_W;
        S_P6_ALU_SUB_W:      if (alu_done) state_next = S_P6_LB_INIT;
        S_P6_LB_INIT:        state_next = S_P6_LB_READ;
        S_P6_LB_READ:        state_next = S_P6_LB_CHECK;

        S_P6_LB_CHECK: begin
            if (norm_fail)
                state_next = S_REJECT;
            else if (coeff_cnt < 8'd255)
                state_next = S_P6_LB_READ;
            else
                state_next = S_P6_NEXT_I6;
        end

        S_P6_NEXT_I6: begin
            // Check last coefficient's LowBits norm too
            if (norm_fail || lb_norm_fail)
                state_next = S_REJECT;
            else if (cnt_i < DIL_K - 1)
                state_next = S_P6_LOAD_S2;
            else
                state_next = S_P7_INIT;
        end

        // --- Phase 7: ct0 + MakeHint ---
        S_P7_INIT:          state_next = S_P7_LOAD_T0;
        S_P7_LOAD_T0:       if (started) state_next = S_P7_LOAD_T0_W;
        S_P7_LOAD_T0_W:     if (brg_done) state_next = S_P7_PMUL7;
        S_P7_PMUL7:         if (started) state_next = S_P7_PMUL7_W;
        S_P7_PMUL7_W:       if (ntt_done) state_next = S_P7_STORE7;
        S_P7_STORE7:        if (started) state_next = S_P7_STORE7_W;
        S_P7_STORE7_W:      if (brg_done) state_next = S_P7_INTT7_LOAD;
        S_P7_INTT7_LOAD:    if (started) state_next = S_P7_INTT7_LWAIT;
        S_P7_INTT7_LWAIT:   if (brg_done) state_next = S_P7_INTT7_GO;
        S_P7_INTT7_GO:      if (started) state_next = S_P7_INTT7_WAIT;
        S_P7_INTT7_WAIT:    if (ntt_done) state_next = S_P7_INTT7_STORE;
        S_P7_INTT7_STORE:   if (started) state_next = S_P7_INTT7_SWAIT;
        S_P7_INTT7_SWAIT:   if (brg_done) state_next = S_P7_HINT_INIT;
        S_P7_HINT_INIT:     state_next = S_P7_HINT_READ;
        S_P7_HINT_READ:     state_next = S_P7_HINT_RWAIT;  // FIX: BRAM 1-cyc read latency
        S_P7_HINT_RWAIT:    state_next = S_P7_HINT_LATCH;
        S_P7_HINT_LATCH:    state_next = S_P7_HINT_EVAL;
        S_P7_HINT_EVAL:     state_next = S_P7_HINT_WRITE;

        S_P7_HINT_WRITE: begin
            if (norm_fail)
                state_next = S_REJECT;
            else if (coeff_cnt < 8'd255)
                state_next = S_P7_HINT_READ;
            else
                state_next = S_P7_NEXT_I7;
        end

        S_P7_NEXT_I7: begin
            if (norm_fail)
                state_next = S_REJECT;
            else if (cnt_i < DIL_K - 1)
                state_next = S_P7_LOAD_T0;
            else
                state_next = S_DONE;
        end

        // --- Terminal ---
        S_DONE:   state_next = S_IDLE;
        S_REJECT: state_next = S_P1_INIT;

        default:  state_next = S_IDLE;

        endcase
    end

endmodule
