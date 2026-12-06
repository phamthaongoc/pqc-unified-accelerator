// ============================================================================
// dil_keygen_ctrl.v — Dilithium-3 (ML-DSA-65) KeyGen Control FSM
// ============================================================================
// FIPS 204 Algorithm 1 — ML-DSA.KeyGen:
//   Phase 1: (rho, rho', K) = SHAKE256(xi || k || l)
//            k=6, l=5, 128-byte output = rho(32) + rho'(64) + K(32)
//   Phase 2: s1[j] = RejBoundedPoly(SHAKE256(rho'||N_LE16), eta=4)   j=0..4
//            s2[i] = RejBoundedPoly(SHAKE256(rho'||N_LE16), eta=4)   i=0..5
//   Phase 3: s1_hat[j] = NTT(s1[j])                                   j=0..4
//   Phase 4+5: For each row i = 0..5:
//     (a) A_hat[i][j] = RejNTTPoly(SHAKE128(rho||j||i))               j=0..4
//     (b) acc = sum_j( A_hat[i][j] * s1_hat[j] )   (pointwise + accum)
//     (c) t[i] = INTT(acc) + s2[i]
//     (d) (t1[i], t0[i]) = Power2Round(t[i], d=13)
//
// Drives unified_top sub-modules: Keccak, samplers, NTT bridge, NTT core,
// poly ALU, dil_round via their external port interfaces.
//
// Poly RAM slot allocation (Dilithium-3):
//   Slots  0..4  : s1 / s1_hat (l=5 polys)
//   Slots  5..10 : s2 (k=6 polys)
//   Slots 11..15 : A_hat row (l=5 polys, reused per row)
//   Slot  16     : temp (pointwise scratch)
//   Slots 17..22 : t1 (k=6 polys, also accumulator before P2R)
//   Slots 23..28 : t0 (k=6 polys)
// ============================================================================

module dil_keygen_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    // --- Control interface ---
    input  wire        start,          // pulse to begin KeyGen
    output reg         busy,
    output reg         done,           // pulse when complete

    // --- Seed load interface (write 8 words before start) ---
    input  wire        seed_wr,
    input  wire [2:0]  seed_addr,      // 0..7
    input  wire [31:0] seed_data,

    // === Outputs driving unified_top ===
    // Keccak control
    output reg  [1:0]  kec_func,       // 00=SHAKE128,01=SHAKE256,10=SHA3-256,11=SHA3-512
    output reg         kec_start,
    // Keccak absorb
    output wire [31:0] kec_din,
    output wire        kec_din_valid,
    output wire        kec_din_last,
    output wire [1:0]  kec_din_num,    // 00=4B,01=1B,10=2B,11=3B
    // Keccak squeeze acknowledge
    output wire        kec_dout_next,
    // Sampling control
    output wire [1:0]  sample_mode,    // 00=CBD,01=RejU,10=RejB,11=KyberParse
    output reg         sample_start,
    output reg         sample_eta_sel, // 0=eta2, 1=eta4
    // Sampling data input (routed from Keccak during streaming)
    output wire [31:0] sample_din,
    output wire        sample_din_valid,
    // Poly RAM Port A — write for sampled coefficients & P2R outputs
    output wire        ram_a_en,
    output wire        ram_a_we,
    output wire [12:0] ram_a_addr,     // {slot[4:0], idx[7:0]}
    output wire [22:0] ram_a_wdata,
    // Poly RAM Port B — read for Power2Round input
    output wire        ram_b_en,
    output wire        ram_b_we,
    output wire [12:0] ram_b_addr,
    output wire [22:0] ram_b_wdata,
    // NTT-RAM Bridge
    output reg         brg_start,
    output reg  [1:0]  brg_cmd,        // 00=LOAD_A,01=LOAD_B,10=STORE_A,11=STORE_B
    output reg         brg_algo_mode,  // 0=Kyber, 1=Dilithium
    output reg  [4:0]  brg_poly_id,
    // NTT core
    output reg         ntt_mode,       // 0=Kyber, 1=Dilithium
    output reg  [1:0]  ntt_op,         // 00=NTT,01=INTT,10=PMUL
    output reg         ntt_start,
    // Poly ALU
    output reg         alu_start,
    output reg         alu_algo_mode,  // 0=Kyber, 1=Dilithium
    output reg  [1:0]  alu_op,         // 00=ADD,01=SUB,10=COPY,11=NEG
    output reg  [4:0]  alu_poly_a_id,
    output reg  [4:0]  alu_poly_b_id,
    output reg  [4:0]  alu_poly_dst_id,
    // Rounding control
    output reg         round_start,
    output reg  [2:0]  round_mode,
    output wire [22:0] round_din,
    output wire        round_din_valid,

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
    // Poly RAM Port B read-back
    input  wire [22:0] ram_b_rdata
);

    // ================================================================
    // Constants — Dilithium-3 (ML-DSA-65)
    // ================================================================
    localparam DIL_K = 6;    // rows of A, dimension of t/s2
    localparam DIL_L = 5;    // cols of A, dimension of s1
    // DIL_ETA = 4 (used by sampler, not controller logic)

    // Poly RAM slot bases
    localparam [4:0] SL_S1   = 5'd0;   // s1 / s1_hat (0..4)
    localparam [4:0] SL_S2   = 5'd5;   // s2 (5..10)
    localparam [4:0] SL_A    = 5'd11;  // A_hat row (11..15)
    localparam [4:0] SL_TMP  = 5'd16;  // scratch
    localparam [4:0] SL_T1   = 5'd17;  // t1 (17..22) — also accumulator
    localparam [4:0] SL_T0   = 5'd23;  // t0 (23..28)

    // Keccak function selectors
    localparam [1:0] F_SHAKE128 = 2'b00;
    localparam [1:0] F_SHAKE256 = 2'b01;

    // NTT operations
    localparam [1:0] OP_NTT  = 2'b00;
    localparam [1:0] OP_INTT = 2'b01;
    localparam [1:0] OP_PMUL = 2'b10;

    // ALU operations
    localparam [1:0] ALU_ADD  = 2'b00;
    localparam [1:0] ALU_COPY = 2'b10;

    // Bridge commands
    localparam [1:0] BRG_LOAD_A  = 2'b00;
    localparam [1:0] BRG_LOAD_B  = 2'b01;
    localparam [1:0] BRG_STORE_A = 2'b10;

    // ================================================================
    // FSM states (6-bit encoding, 41 states)
    // ================================================================
    localparam [5:0]
        S_IDLE           = 6'd0,
        // Phase 1: SHAKE256(xi||k||l) -> (rho, rho', K)
        S_HASH_START     = 6'd1,
        S_HASH_ABSORB    = 6'd2,
        S_HASH_WAIT      = 6'd3,
        S_HASH_SQUEEZE   = 6'd4,
        // Phase 2: Generate s1 and s2
        S_GENS_INIT      = 6'd5,
        S_GENS_PRF_START = 6'd6,
        S_GENS_ABSORB    = 6'd7,
        S_GENS_WAIT      = 6'd8,
        S_GENS_SAMPLE    = 6'd9,
        S_GENS_NEXT      = 6'd10,
        // Phase 3: NTT(s1[0..4])
        S_NTT_INIT       = 6'd11,
        S_NTT_LOAD       = 6'd12,
        S_NTT_RUN        = 6'd13,
        S_NTT_STORE      = 6'd14,
        S_NTT_NEXT       = 6'd15,
        // Phase 4+5: Interleaved row processing
        S_ROW_INIT       = 6'd16,
        // 4a: GenA for one row (l=5 columns)
        S_GENA_COL_INIT  = 6'd17,
        S_GENA_XOF_START = 6'd18,
        S_GENA_ABSORB    = 6'd19,
        S_GENA_WAIT      = 6'd20,
        S_GENA_SAMPLE    = 6'd21,
        S_GENA_NEXT_COL  = 6'd22,
        // 5a: Pointwise accumulate (l=5 inner products)
        S_COMP_J_INIT    = 6'd23,
        S_COMP_LOAD_A    = 6'd24,
        S_COMP_LOAD_B    = 6'd25,
        S_COMP_PMUL      = 6'd26,
        S_COMP_STORE     = 6'd27,
        S_COMP_ACCUM     = 6'd28,
        S_COMP_NEXT_J    = 6'd29,
        // 5b: INTT + add s2
        S_COMP_INTT_LOAD = 6'd30,
        S_COMP_INTT_RUN  = 6'd31,
        S_COMP_INTT_STORE= 6'd32,
        S_COMP_ADD_S2    = 6'd33,
        // 5c: Power2Round
        S_P2R_START      = 6'd34,
        S_P2R_READ       = 6'd35,
        S_P2R_FEED       = 6'd36,
        S_P2R_WR_R1      = 6'd37,
        S_P2R_WR_R0      = 6'd38,
        // Row advancement
        S_ROW_NEXT       = 6'd39,
        S_DONE           = 6'd40;

    // ================================================================
    // Internal registers
    // ================================================================
    reg [5:0]  state;

    // Seed storage: xi (input), rho, rho_prime, K (derived)
    reg [31:0] seed_d    [0:7];     // xi: 32 bytes = 8 words
    reg [31:0] rho       [0:7];     // 32 bytes
    reg [31:0] rho_prime [0:15];    // 64 bytes = 16 words
    reg [31:0] K_reg     [0:7];     // 32 bytes

    // Iteration counters
    reg [2:0]  idx_i;               // row index (0..5)
    reg [2:0]  idx_j;               // column index (0..4)
    reg [3:0]  N;                   // PRF counter (0..10)
    reg [2:0]  ntt_cnt;             // NTT phase counter (0..4)
    reg [4:0]  word_cnt;            // absorb/squeeze word counter (0..31)

    // Sub-module start tracking
    reg        started;             // has start pulse been sent?
    reg        sq_wait;             // 1-cycle squeeze advance wait

    // Power2Round state
    reg [7:0]  p2r_rd_idx;         // coefficient read/write index (0..255)

    // ================================================================
    // Seed write interface
    // ================================================================
    always @(posedge clk) begin
        if (seed_wr)
            seed_d[seed_addr] <= seed_data;
    end

    // ================================================================
    // Combinational helper wires
    // ================================================================

    // Poly RAM slots for current iteration
    wire [4:0] gena_a_slot = SL_A  + {2'd0, idx_j};         // A[i][j]
    wire [4:0] gens_slot   = {1'b0, N};                      // s1/s2 (N direct)
    wire [4:0] ntt_s_slot  = SL_S1 + {2'd0, ntt_cnt};       // s1_hat[ntt_cnt]
    wire [4:0] comp_a_slot = SL_A  + {2'd0, idx_j};         // A[i][j]
    wire [4:0] comp_s_slot = SL_S1 + {2'd0, idx_j};         // s1_hat[j]
    wire [4:0] comp_t1_slot= SL_T1 + {2'd0, idx_i};         // t1[i] / accumulator
    wire [4:0] comp_s2_slot= SL_S2 + {2'd0, idx_i};         // s2[i]
    wire [4:0] comp_t0_slot= SL_T0 + {2'd0, idx_i};         // t0[i]

    // Phase flags
    wire in_gena = (state >= S_GENA_COL_INIT && state <= S_GENA_NEXT_COL);
    wire in_gens = (state >= S_GENS_INIT     && state <= S_GENS_NEXT);

    wire phase_streaming = ((state == S_GENA_SAMPLE) || (state == S_GENS_SAMPLE)) && started;
    wire phase_absorb    = (state == S_HASH_ABSORB  ||
                            state == S_GENA_ABSORB  ||
                            state == S_GENS_ABSORB);
    wire phase_squeeze   = (state == S_HASH_SQUEEZE);

    // Write slot for sampled coefficients
    wire [4:0] write_slot = in_gena ? gena_a_slot : gens_slot;

    // Power2Round read/write helpers
    wire p2r_active_rd = (state == S_P2R_READ) ||
                         (state == S_P2R_WR_R0 && p2r_rd_idx != 8'd255);
    wire p2r_wr_active = ((state == S_P2R_WR_R1) || (state == S_P2R_WR_R0))
                          && round_dout_valid_in;
    wire [4:0] p2r_wr_slot = (state == S_P2R_WR_R1) ? comp_t1_slot : comp_t0_slot;

    // P2R read address: in S_P2R_READ use current idx, in S_P2R_WR_R0 use next
    wire [7:0] p2r_rd_addr_w = (state == S_P2R_READ) ? p2r_rd_idx :
                                (p2r_rd_idx + 8'd1);

    // ================================================================
    // Combinational outputs: Keccak absorb data path
    // ================================================================
    reg [31:0] abs_word;
    reg [1:0]  abs_num;
    reg        abs_last;
    reg        abs_valid;

    always @(*) begin
        abs_word  = 32'd0;
        abs_num   = 2'b00;  // 4 bytes
        abs_last  = 1'b0;
        abs_valid = 1'b0;

        case (state)
        // Phase 1: xi || k=6 || l=5
        S_HASH_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 5'd8) begin
                abs_word = seed_d[word_cnt[2:0]];
            end else begin
                // {pad, pad, l=5, k=6}
                abs_word = {16'd0, 8'd5, 8'd6};
                abs_num  = 2'b10;  // 2 valid bytes
                abs_last = 1'b1;
            end
        end
        // Phase 4a: rho || j || i
        S_GENA_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 5'd8) begin
                abs_word = rho[word_cnt[2:0]];
            end else begin
                // FIPS 204: byte0=j (column), byte1=i (row)
                abs_word = {16'd0, 5'd0, idx_i, 5'd0, idx_j};
                abs_num  = 2'b10;  // 2 valid bytes
                abs_last = 1'b1;
            end
        end
        // Phase 2: rho' || N_LE16
        S_GENS_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 5'd16) begin
                abs_word = rho_prime[word_cnt[3:0]];
            end else begin
                // N as 2-byte LE: byte0=N[7:0], byte1=N[15:8]=0
                abs_word = {24'd0, N};
                abs_num  = 2'b10;  // 2 valid bytes
                abs_last = 1'b1;
            end
        end
        default: ;
        endcase
    end

    assign kec_din       = abs_word;
    assign kec_din_valid = abs_valid;
    assign kec_din_last  = abs_last;
    assign kec_din_num   = abs_num;

    // ================================================================
    // Combinational outputs: Keccak squeeze acknowledge
    // ================================================================
    // During hash squeeze: pulse every other cycle (sq_wait pattern)
    // During streaming: forward sampler's din_next
    assign kec_dout_next = phase_streaming  ? sample_din_next_in :
                           (phase_squeeze && !sq_wait && kec_dout_valid) ? 1'b1 :
                           1'b0;

    // ================================================================
    // Combinational outputs: Sampling data path (Keccak -> sampler)
    // ================================================================
    assign sample_mode      = in_gena ? 2'b01 :   // RejUniform for A matrix
                              2'b10;               // RejBounded for s1/s2
    assign sample_din       = phase_streaming ? kec_dout       : 32'd0;
    assign sample_din_valid = phase_streaming ? kec_dout_valid : 1'b0;

    // ================================================================
    // Combinational outputs: Poly RAM Port A (write)
    // ================================================================
    // Two sources: sampled coefficients during streaming, P2R outputs
    wire wr_sampling = phase_streaming && sample_coeff_valid_in;

    assign ram_a_en    = wr_sampling || p2r_wr_active;
    assign ram_a_we    = wr_sampling || p2r_wr_active;
    assign ram_a_addr  = p2r_wr_active ? {p2r_wr_slot, p2r_rd_idx} :
                                         {write_slot, sample_coeff_idx_in};
    assign ram_a_wdata = p2r_wr_active ? round_dout_in :
                                         sample_coeff_in;

    // ================================================================
    // Combinational outputs: Poly RAM Port B (read-only, for P2R)
    // ================================================================
    assign ram_b_en    = p2r_active_rd;
    assign ram_b_we    = 1'b0;
    assign ram_b_addr  = p2r_active_rd ? {comp_t1_slot, p2r_rd_addr_w} : 13'd0;
    assign ram_b_wdata = 23'd0;

    // ================================================================
    // Combinational outputs: Rounding interface
    // ================================================================
    assign round_din       = ram_b_rdata;    // BRAM data 1 cycle after read
    assign round_din_valid = (state == S_P2R_FEED);

    // ================================================================
    // Main FSM (registered)
    // ================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            busy         <= 1'b0;
            done         <= 1'b0;
            kec_func     <= 2'b00;
            kec_start    <= 1'b0;
            sample_start <= 1'b0;
            sample_eta_sel <= 1'b0;
            brg_start    <= 1'b0;
            brg_cmd      <= 2'b00;
            brg_algo_mode<= 1'b0;
            brg_poly_id  <= 5'd0;
            ntt_mode     <= 1'b0;
            ntt_op       <= 2'b00;
            ntt_start    <= 1'b0;
            alu_start    <= 1'b0;
            alu_algo_mode<= 1'b0;
            alu_op       <= 2'b00;
            alu_poly_a_id  <= 5'd0;
            alu_poly_b_id  <= 5'd0;
            alu_poly_dst_id<= 5'd0;
            round_start  <= 1'b0;
            round_mode   <= 3'd0;
            started      <= 1'b0;
            sq_wait      <= 1'b0;
            idx_i        <= 3'd0;
            idx_j        <= 3'd0;
            N            <= 4'd0;
            ntt_cnt      <= 3'd0;
            word_cnt     <= 5'd0;
            p2r_rd_idx   <= 8'd0;
        end else begin
            // ----- Default: clear one-shot pulses -----
            kec_start    <= 1'b0;
            sample_start <= 1'b0;
            brg_start    <= 1'b0;
            ntt_start    <= 1'b0;
            alu_start    <= 1'b0;
            round_start  <= 1'b0;
            done         <= 1'b0;

            case (state)

            // ============================================================
            // IDLE — wait for start
            // ============================================================
            S_IDLE: begin
                if (start) begin
                    busy     <= 1'b1;
                    word_cnt <= 5'd0;
                    state    <= S_HASH_START;
                end
            end

            // ============================================================
            // Phase 1: SHAKE256(xi || k=6 || l=5) -> (rho, rho', K)
            // ============================================================
            S_HASH_START: begin
                kec_func  <= F_SHAKE256;
                kec_start <= 1'b1;
                word_cnt  <= 5'd0;
                state     <= S_HASH_ABSORB;
            end

            S_HASH_ABSORB: begin
                if (kec_din_ready && abs_valid) begin
                    if (abs_last) begin
                        word_cnt <= 5'd0;
                        state    <= S_HASH_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 5'd1;
                    end
                end
            end

            S_HASH_WAIT: begin
                sq_wait  <= 1'b0;
                word_cnt <= 5'd0;
                if (kec_dout_valid)
                    state <= S_HASH_SQUEEZE;
            end

            S_HASH_SQUEEZE: begin
                // Read 32 words: rho[0..7], rho'[0..15], K[0..7]
                if (sq_wait) begin
                    sq_wait <= 1'b0;
                end else if (kec_dout_valid) begin
                    if (word_cnt < 5'd8)
                        rho[word_cnt[2:0]] <= kec_dout;
                    else if (word_cnt < 5'd24)
                        rho_prime[word_cnt - 5'd8] <= kec_dout;
                    else
                        K_reg[word_cnt[2:0]] <= kec_dout;

                    sq_wait  <= 1'b1;
                    word_cnt <= word_cnt + 5'd1;

                    if (word_cnt == 5'd31) begin
                        state <= S_GENS_INIT;
                    end
                end
            end

            // ============================================================
            // Phase 2: Generate s1 and s2
            //   SHAKE256(rho' || N_LE16) + RejBounded(eta=4)
            //   N=0..4 -> s1[N], N=5..10 -> s2[N-5]
            // ============================================================
            S_GENS_INIT: begin
                N     <= 4'd0;
                state <= S_GENS_PRF_START;
            end

            S_GENS_PRF_START: begin
                kec_func  <= F_SHAKE256;
                kec_start <= 1'b1;
                word_cnt  <= 5'd0;
                state     <= S_GENS_ABSORB;
            end

            S_GENS_ABSORB: begin
                if (kec_din_ready && abs_valid) begin
                    if (abs_last) begin
                        word_cnt <= 5'd0;
                        state    <= S_GENS_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 5'd1;
                    end
                end
            end

            S_GENS_WAIT: begin
                started <= 1'b0;
                if (kec_dout_valid) begin
                    sample_start   <= 1'b1;
                    sample_eta_sel <= 1'b1;  // eta=4 for Dilithium-3
                    started        <= 1'b1;
                    state          <= S_GENS_SAMPLE;
                end
            end

            S_GENS_SAMPLE: begin
                // Streaming: Keccak -> RejBounded -> poly_ram
                if (sample_done_in) begin
                    started <= 1'b0;
                    state   <= S_GENS_NEXT;
                end
            end

            S_GENS_NEXT: begin
                if (N == 4'd10) begin
                    // All 11 polynomials (s1[0..4], s2[0..5]) done
                    state <= S_NTT_INIT;
                end else begin
                    N     <= N + 4'd1;
                    state <= S_GENS_PRF_START;
                end
            end

            // ============================================================
            // Phase 3: NTT(s1[0..4])
            // ============================================================
            S_NTT_INIT: begin
                ntt_cnt <= 3'd0;
                started <= 1'b0;
                state   <= S_NTT_LOAD;
            end

            S_NTT_LOAD: begin
                // Bridge: LOAD_A from poly_ram[SL_S1 + ntt_cnt]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;  // Dilithium
                    brg_poly_id   <= ntt_s_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_RUN;
                end
            end

            S_NTT_RUN: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;  // Dilithium
                    ntt_op    <= OP_NTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_STORE;
                end
            end

            S_NTT_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= ntt_s_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_NEXT;
                end
            end

            S_NTT_NEXT: begin
                if (ntt_cnt == 3'd4) begin
                    // All 5 NTTs done
                    state <= S_ROW_INIT;
                end else begin
                    ntt_cnt <= ntt_cnt + 3'd1;
                    state   <= S_NTT_LOAD;
                end
            end

            // ============================================================
            // Phase 4+5: Row-by-row A generation + compute
            // ============================================================
            S_ROW_INIT: begin
                idx_i <= 3'd0;
                state <= S_GENA_COL_INIT;
            end

            // ============================================================
            // 4a: GenA for row i — SHAKE128(rho||j||i) + RejUniform
            // ============================================================
            S_GENA_COL_INIT: begin
                idx_j <= 3'd0;
                state <= S_GENA_XOF_START;
            end

            S_GENA_XOF_START: begin
                kec_func  <= F_SHAKE128;
                kec_start <= 1'b1;
                word_cnt  <= 5'd0;
                state     <= S_GENA_ABSORB;
            end

            S_GENA_ABSORB: begin
                if (kec_din_ready && abs_valid) begin
                    if (abs_last) begin
                        word_cnt <= 5'd0;
                        state    <= S_GENA_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 5'd1;
                    end
                end
            end

            S_GENA_WAIT: begin
                started <= 1'b0;
                if (kec_dout_valid) begin
                    sample_start   <= 1'b1;
                    sample_eta_sel <= 1'b0;  // irrelevant for RejUniform
                    started        <= 1'b1;
                    state          <= S_GENA_SAMPLE;
                end
            end

            S_GENA_SAMPLE: begin
                // Streaming: Keccak -> RejUniform -> poly_ram[SL_A+j]
                if (sample_done_in) begin
                    started <= 1'b0;
                    state   <= S_GENA_NEXT_COL;
                end
            end

            S_GENA_NEXT_COL: begin
                if (idx_j == 3'd4) begin
                    // All 5 A polynomials for row i done
                    state <= S_COMP_J_INIT;
                end else begin
                    idx_j <= idx_j + 3'd1;
                    state <= S_GENA_XOF_START;
                end
            end

            // ============================================================
            // 5a: Pointwise accumulate
            //   For j=0..4:
            //     LOAD_A(A[i][j]), LOAD_B(s1_hat[j]) -> PMUL -> STORE(TMP)
            //     j==0 ? COPY(TMP->T1[i]) : ADD(T1[i]+TMP->T1[i])
            // ============================================================
            S_COMP_J_INIT: begin
                idx_j   <= 3'd0;
                started <= 1'b0;
                state   <= S_COMP_LOAD_A;
            end

            S_COMP_LOAD_A: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= comp_a_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_LOAD_B;
                end
            end

            S_COMP_LOAD_B: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_B;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= comp_s_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_PMUL;
                end
            end

            S_COMP_PMUL: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;  // Dilithium (simple element-wise)
                    ntt_op    <= OP_PMUL;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_STORE;
                end
            end

            S_COMP_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= SL_TMP;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_ACCUM;
                end
            end

            S_COMP_ACCUM: begin
                if (!started) begin
                    alu_algo_mode <= 1'b1;  // Dilithium
                    if (idx_j == 3'd0) begin
                        alu_op         <= ALU_COPY;
                        alu_poly_a_id  <= SL_TMP;
                        alu_poly_b_id  <= 5'd0;
                        alu_poly_dst_id<= comp_t1_slot;
                    end else begin
                        alu_op         <= ALU_ADD;
                        alu_poly_a_id  <= comp_t1_slot;
                        alu_poly_b_id  <= SL_TMP;
                        alu_poly_dst_id<= comp_t1_slot;
                    end
                    alu_start <= 1'b1;
                    started   <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_NEXT_J;
                end
            end

            S_COMP_NEXT_J: begin
                if (idx_j == 3'd4) begin
                    // Inner loop complete; apply INTT then add s2
                    state <= S_COMP_INTT_LOAD;
                end else begin
                    idx_j <= idx_j + 3'd1;
                    state <= S_COMP_LOAD_A;
                end
            end

            // ============================================================
            // 5b: INTT + add s2
            //   LOAD acc -> INTT -> STORE -> ALU ADD(acc + s2[i] -> t1_slot)
            //   INTT f-multiply compensates R^-1 from pointwise,
            //   so no separate poly_tomont needed.
            // ============================================================
            S_COMP_INTT_LOAD: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= comp_t1_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_INTT_RUN;
                end
            end

            S_COMP_INTT_RUN: begin
                if (!started) begin
                    ntt_mode  <= 1'b1;  // Dilithium
                    ntt_op    <= OP_INTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_INTT_STORE;
                end
            end

            S_COMP_INTT_STORE: begin
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b1;
                    brg_poly_id   <= comp_t1_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_ADD_S2;
                end
            end

            S_COMP_ADD_S2: begin
                if (!started) begin
                    alu_algo_mode  <= 1'b1;
                    alu_op         <= ALU_ADD;
                    alu_poly_a_id  <= comp_t1_slot;
                    alu_poly_b_id  <= comp_s2_slot;
                    alu_poly_dst_id<= comp_t1_slot;
                    alu_start      <= 1'b1;
                    started        <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    state   <= S_P2R_START;
                end
            end

            // ============================================================
            // 5c: Power2Round(t[i]) -> t1[i], t0[i]
            //   t[i] is in SL_T1+i.
            //   Read via Port B -> dil_round -> write r1 to SL_T1+i,
            //   r0 to SL_T0+i via Port A.
            // ============================================================
            S_P2R_START: begin
                round_start <= 1'b1;
                round_mode  <= 3'd0;   // Power2Round
                p2r_rd_idx  <= 8'd0;
                state       <= S_P2R_READ;
            end

            S_P2R_READ: begin
                // Port B read issued combinationally (p2r_active_rd=1)
                // Wait 1 cycle for BRAM latency
                state <= S_P2R_FEED;
            end

            S_P2R_FEED: begin
                // round_din = ram_b_rdata (combinational)
                // round_din_valid = 1 (combinational)
                // Round module processes in this cycle (registered outputs
                // appear next cycle)
                state <= S_P2R_WR_R1;
            end

            S_P2R_WR_R1: begin
                // round_dout = r1, dout_valid = 1, r0_phase = 0
                // Write r1 to Port A: {SL_T1+i, p2r_rd_idx}
                // (write happens combinationally via ram_a_* when dout_valid)
                if (round_dout_valid_in) begin
                    state <= S_P2R_WR_R0;
                end
                // else wait (should not happen with correct timing)
            end

            S_P2R_WR_R0: begin
                // round_dout = r0, dout_valid = 1, r0_phase = 1
                // Write r0 to Port A: {SL_T0+i, p2r_rd_idx}
                if (round_dout_valid_in) begin
                    if (p2r_rd_idx == 8'd255) begin
                        // Last coefficient done
                        state <= S_ROW_NEXT;
                    end else begin
                        // Pipeline: Port B read issued combinationally
                        // (p2r_active_rd=1 when p2r_rd_idx != 255)
                        p2r_rd_idx <= p2r_rd_idx + 8'd1;
                        state      <= S_P2R_FEED;
                    end
                end
            end

            // ============================================================
            // Row advancement
            // ============================================================
            S_ROW_NEXT: begin
                if (idx_i == 3'd5) begin
                    // All 6 rows complete
                    state <= S_DONE;
                end else begin
                    idx_i <= idx_i + 3'd1;
                    state <= S_GENA_COL_INIT;
                end
            end

            // ============================================================
            // DONE — signal completion
            // ============================================================
            S_DONE: begin
                done  <= 1'b1;
                busy  <= 1'b0;
                state <= S_IDLE;
            end

            default: state <= S_IDLE;

            endcase
        end
    end

endmodule
