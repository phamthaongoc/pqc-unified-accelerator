// ============================================================================
// kyber_keygen_ctrl.v — Kyber KeyGen Control FSM (FIPS 203 ML-KEM.KeyGen)
// ============================================================================
// Orchestrates the full Kyber-768 key generation algorithm:
//   Phase 1: (rho, sigma) = SHA3-512(d)
//   Phase 2: A_hat[i][j]  = SampleNTT( SHAKE-128(rho || j || i) )
//   Phase 3: s[i], e[i]   = SamplePolyCBD( SHAKE-256(sigma || N) )
//   Phase 4: s_hat = NTT(s), e_hat = NTT(e)
//   Phase 5: t_hat[i] = sum_j( A_hat[i][j] * s_hat[j] ) + e_hat[i]
//
// Drives unified_top sub-modules: Keccak, samplers, NTT bridge, NTT core,
// poly ALU via their external port interfaces.
//
// Poly RAM slot allocation (K=3, Kyber-768):
//   Slots  0..8  : A_hat[i][j]  (i*3+j)
//   Slots  9..11 : s_hat[0..2]
//   Slots 12..14 : e_hat[0..2]
//   Slots 15..17 : t_hat[0..2]
//   Slot  18     : temp (accumulator scratch)
// ============================================================================

module kyber_keygen_ctrl (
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
    // Keccak absorb (active during absorb phases)
    output wire [31:0] kec_din,
    output wire        kec_din_valid,
    output wire        kec_din_last,
    output wire [1:0]  kec_din_num,    // 00=4B,01=1B,10=2B,11=3B
    // Keccak squeeze acknowledge
    output wire        kec_dout_next,
    // Sampling control
    output wire [1:0]  sample_mode,    // 00=CBD,01=RejU,10=RejB,11=KyberParse
    output reg         sample_start,
    output reg         sample_eta_sel, // 0=eta2, 1=eta3
    // Sampling data input (routed from Keccak during streaming)
    output wire [31:0] sample_din,
    output wire        sample_din_valid,
    // Poly RAM Port A — direct write for sampled coefficients
    output wire        ram_a_en,
    output wire        ram_a_we,
    output wire [12:0] ram_a_addr,     // {slot[4:0], idx[7:0]}
    output wire [22:0] ram_a_wdata,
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
    input  wire        alu_done
);

    // ================================================================
    // Constants
    // ================================================================
    localparam K = 3;    // Kyber-768

    // Poly RAM slot bases
    localparam [4:0] SL_A    = 5'd0;   // A_hat base (0..8)
    localparam [4:0] SL_S    = 5'd9;   // s_hat base (9..11)
    localparam [4:0] SL_E    = 5'd12;  // e_hat base (12..14)
    localparam [4:0] SL_T    = 5'd15;  // t_hat base (15..17)
    localparam [4:0] SL_TMP  = 5'd18;  // scratch

    // Keccak function selectors
    localparam [1:0] F_SHAKE128 = 2'b00;
    localparam [1:0] F_SHAKE256 = 2'b01;
    localparam [1:0] F_SHA3_512 = 2'b11;

    // NTT operations
    localparam [1:0] OP_NTT    = 2'b00;
    localparam [1:0] OP_INTT   = 2'b01;
    localparam [1:0] OP_PMUL   = 2'b10;
    localparam [1:0] OP_TOMONT = 2'b11;

    // ALU operations
    localparam [1:0] ALU_ADD  = 2'b00;
    localparam [1:0] ALU_COPY = 2'b10;

    // Bridge commands
    localparam [1:0] BRG_LOAD_A  = 2'b00;
    localparam [1:0] BRG_LOAD_B  = 2'b01;
    localparam [1:0] BRG_STORE_A = 2'b10;

    // ================================================================
    // FSM states (6-bit encoding, 35 states)
    // ================================================================
    localparam [5:0]
        S_IDLE           = 6'd0,
        // Phase 1: SHA3-512(d) -> (rho, sigma)
        S_HASH_START     = 6'd1,
        S_HASH_ABSORB    = 6'd2,
        S_HASH_WAIT      = 6'd3,
        S_HASH_SQUEEZE   = 6'd4,
        // Phase 2: Generate A matrix
        S_GENA_INIT      = 6'd5,
        S_GENA_XOF_START = 6'd6,
        S_GENA_ABSORB    = 6'd7,
        S_GENA_WAIT      = 6'd8,
        S_GENA_PARSE     = 6'd9,
        S_GENA_NEXT      = 6'd10,
        // Phase 3: Generate s and e
        S_GENSE_INIT     = 6'd11,
        S_GENSE_PRF_START= 6'd12,
        S_GENSE_ABSORB   = 6'd13,
        S_GENSE_WAIT     = 6'd14,
        S_GENSE_CBD      = 6'd15,
        S_GENSE_NEXT     = 6'd16,
        // Phase 4: NTT(s), NTT(e)
        S_NTT_INIT       = 6'd17,
        S_NTT_LOAD       = 6'd18,
        S_NTT_RUN        = 6'd19,
        S_NTT_STORE      = 6'd20,
        S_NTT_NEXT       = 6'd21,
        // Phase 5: t_hat = poly_tomont( A_hat . s_hat ) + e_hat
        S_COMP_INIT      = 6'd22,
        S_COMP_LOAD_A    = 6'd23,
        S_COMP_LOAD_B    = 6'd24,
        S_COMP_PMUL      = 6'd25,
        S_COMP_STORE     = 6'd26,
        S_COMP_ACCUM     = 6'd27,
        S_COMP_NEXT_J    = 6'd28,
        S_COMP_TOMONT_LOAD = 6'd29,  // load basemul result for tomont
        S_COMP_TOMONT      = 6'd30,  // poly_tomont (compensate R^-1)
        S_COMP_TOMONT_STORE= 6'd31,  // store tomont result
        S_COMP_ADD_E     = 6'd32,
        S_COMP_NEXT_I    = 6'd33,
        S_DONE           = 6'd34;

    // ================================================================
    // Internal registers
    // ================================================================
    reg [5:0]  state;

    // Seed storage: d (input), rho & sigma (derived)
    reg [31:0] seed_d [0:7];
    reg [31:0] rho    [0:7];
    reg [31:0] sigma  [0:7];

    // Iteration counters
    reg [1:0]  idx_i, idx_j;    // matrix indices (0..2)
    reg [2:0]  N;               // PRF counter (0..5)
    reg [2:0]  ntt_cnt;         // NTT phase counter (0..5)
    reg [3:0]  word_cnt;        // absorb/squeeze word counter

    // Sub-module start tracking
    reg        started;         // has start pulse been sent?
    reg        sq_wait;         // 1-cycle squeeze advance wait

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

    // Current poly_ram slot based on phase
    wire [4:0] a_slot   = idx_i * 2'd3 + {3'd0, idx_j};  // A[i][j]
    wire [4:0] se_slot  = SL_S + {2'd0, N};               // s[0..2], e[0..5]
    wire [4:0] ntt_slot = SL_S + {2'd0, ntt_cnt};         // s_hat/e_hat to NTT

    // COMPUTE_T helper slots
    wire [4:0] comp_a_slot = idx_i * 2'd3 + {3'd0, idx_j};  // A[i][j]
    wire [4:0] comp_s_slot = SL_S + {3'd0, idx_j};           // s_hat[j]
    wire [4:0] comp_t_slot = SL_T + {3'd0, idx_i};           // t_hat[i]
    wire [4:0] comp_e_slot = SL_E + {3'd0, idx_i};           // e_hat[i]

    // Phase flags
    wire phase_streaming = (state == S_GENA_PARSE || state == S_GENSE_CBD) && started;
    wire phase_absorb    = (state == S_HASH_ABSORB ||
                            state == S_GENA_ABSORB ||
                            state == S_GENSE_ABSORB);
    wire phase_squeeze   = (state == S_HASH_SQUEEZE);

    // Write slot for sampled coefficients
    wire [4:0] write_slot = (state == S_GENA_PARSE) ? a_slot : se_slot;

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
        S_HASH_ABSORB: begin
            abs_word  = seed_d[word_cnt[2:0]];
            abs_valid = 1'b1;
            abs_last  = (word_cnt == 4'd7);
        end
        S_GENA_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 4'd8) begin
                abs_word = rho[word_cnt[2:0]];
            end else begin
                // Domain separator: byte0=j, byte1=i (FIPS 203)
                abs_word = {16'd0, 6'd0, idx_i, 6'd0, idx_j};
                abs_num  = 2'b10;  // 2 valid bytes
                abs_last = 1'b1;
            end
        end
        S_GENSE_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 4'd8) begin
                abs_word = sigma[word_cnt[2:0]];
            end else begin
                // Domain separator: byte0=N
                abs_word = {24'd0, 5'd0, N};
                abs_num  = 2'b01;  // 1 valid byte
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
    assign sample_mode     = (state >= S_GENA_INIT && state <= S_GENA_NEXT) ? 2'b11 :  // KyberParse
                             2'b00;  // CBD (default for GEN_SE and others)
    assign sample_din      = phase_streaming ? kec_dout       : 32'd0;
    assign sample_din_valid= phase_streaming ? kec_dout_valid : 1'b0;

    // ================================================================
    // Combinational outputs: Poly RAM write (sampled coefficients)
    // ================================================================
    wire wr_active = phase_streaming && sample_coeff_valid_in;

    assign ram_a_en    = wr_active;
    assign ram_a_we    = wr_active;
    assign ram_a_addr  = {write_slot, sample_coeff_idx_in};
    assign ram_a_wdata = sample_coeff_in;

    // ================================================================
    // Main FSM (registered)
    // ================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_IDLE;
            busy        <= 1'b0;
            done        <= 1'b0;
            kec_func    <= 2'b00;
            kec_start   <= 1'b0;
            sample_start<= 1'b0;
            sample_eta_sel <= 1'b0;
            brg_start   <= 1'b0;
            brg_cmd     <= 2'b00;
            brg_algo_mode <= 1'b0;
            brg_poly_id <= 5'd0;
            ntt_mode    <= 1'b0;
            ntt_op      <= 2'b00;
            ntt_start   <= 1'b0;
            alu_start   <= 1'b0;
            alu_algo_mode <= 1'b0;
            alu_op      <= 2'b00;
            alu_poly_a_id  <= 5'd0;
            alu_poly_b_id  <= 5'd0;
            alu_poly_dst_id<= 5'd0;
            started     <= 1'b0;
            sq_wait     <= 1'b0;
            idx_i       <= 2'd0;
            idx_j       <= 2'd0;
            N           <= 3'd0;
            ntt_cnt     <= 3'd0;
            word_cnt    <= 4'd0;
        end else begin
            // ----- Default: clear one-shot pulses -----
            kec_start    <= 1'b0;
            sample_start <= 1'b0;
            brg_start    <= 1'b0;
            ntt_start    <= 1'b0;
            alu_start    <= 1'b0;
            done         <= 1'b0;

            case (state)

            // ============================================================
            // IDLE — wait for start
            // ============================================================
            S_IDLE: begin
                if (start) begin
                    busy     <= 1'b1;
                    word_cnt <= 4'd0;
                    state    <= S_HASH_START;
                end
            end

            // ============================================================
            // Phase 1: SHA3-512(d) -> (rho, sigma)
            // ============================================================
            S_HASH_START: begin
                kec_func  <= F_SHA3_512;
                kec_start <= 1'b1;
                word_cnt  <= 4'd0;
                state     <= S_HASH_ABSORB;
            end

            S_HASH_ABSORB: begin
                // Combinational path provides din/valid/last/num.
                // Advance word_cnt when handshake completes.
                if (kec_din_ready && abs_valid) begin
                    if (word_cnt == 4'd7) begin
                        word_cnt <= 4'd0;
                        state    <= S_HASH_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 4'd1;
                    end
                end
            end

            S_HASH_WAIT: begin
                // Wait for Keccak to finish permutation and enter squeeze
                sq_wait  <= 1'b0;
                word_cnt <= 4'd0;
                if (kec_dout_valid)
                    state <= S_HASH_SQUEEZE;
            end

            S_HASH_SQUEEZE: begin
                // Read 16 words: rho[0..7] then sigma[0..7]
                // kec_dout_next is combinational (pulses when !sq_wait & dout_valid)
                if (sq_wait) begin
                    sq_wait <= 1'b0;
                end else if (kec_dout_valid) begin
                    if (word_cnt < 4'd8)
                        rho[word_cnt[2:0]] <= kec_dout;
                    else
                        sigma[word_cnt[2:0]] <= kec_dout;

                    sq_wait  <= 1'b1;
                    word_cnt <= word_cnt + 4'd1;

                    if (word_cnt == 4'd15) begin
                        state <= S_GENA_INIT;
                    end
                end
            end

            // ============================================================
            // Phase 2: Generate A matrix — SHAKE-128(rho||j||i) + Parse
            // ============================================================
            S_GENA_INIT: begin
                idx_i    <= 2'd0;
                idx_j    <= 2'd0;
                state    <= S_GENA_XOF_START;
            end

            S_GENA_XOF_START: begin
                kec_func  <= F_SHAKE128;
                kec_start <= 1'b1;
                word_cnt  <= 4'd0;
                state     <= S_GENA_ABSORB;
            end

            S_GENA_ABSORB: begin
                if (kec_din_ready && abs_valid) begin
                    if (abs_last) begin
                        word_cnt <= 4'd0;
                        state    <= S_GENA_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 4'd1;
                    end
                end
            end

            S_GENA_WAIT: begin
                started <= 1'b0;
                if (kec_dout_valid) begin
                    // Keccak ready to squeeze; start kyber_parse
                    sample_start   <= 1'b1;
                    sample_eta_sel <= 1'b0;
                    started        <= 1'b1;
                    state          <= S_GENA_PARSE;
                end
            end

            S_GENA_PARSE: begin
                // Streaming: combinational paths route Keccak->parse->RAM
                // Wait for sampler to finish all 256 coefficients
                if (sample_done_in) begin
                    started <= 1'b0;
                    state   <= S_GENA_NEXT;
                end
            end

            S_GENA_NEXT: begin
                if (idx_j == 2'd2) begin
                    idx_j <= 2'd0;
                    if (idx_i == 2'd2) begin
                        // All 9 A polynomials done
                        state <= S_GENSE_INIT;
                    end else begin
                        idx_i <= idx_i + 2'd1;
                        state <= S_GENA_XOF_START;
                    end
                end else begin
                    idx_j <= idx_j + 2'd1;
                    state <= S_GENA_XOF_START;
                end
            end

            // ============================================================
            // Phase 3: Generate s and e — SHAKE-256(sigma||N) + CBD
            // ============================================================
            S_GENSE_INIT: begin
                N     <= 3'd0;
                state <= S_GENSE_PRF_START;
            end

            S_GENSE_PRF_START: begin
                kec_func  <= F_SHAKE256;
                kec_start <= 1'b1;
                word_cnt  <= 4'd0;
                state     <= S_GENSE_ABSORB;
            end

            S_GENSE_ABSORB: begin
                if (kec_din_ready && abs_valid) begin
                    if (abs_last) begin
                        word_cnt <= 4'd0;
                        state    <= S_GENSE_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 4'd1;
                    end
                end
            end

            S_GENSE_WAIT: begin
                started <= 1'b0;
                if (kec_dout_valid) begin
                    sample_start   <= 1'b1;
                    sample_eta_sel <= 1'b0;  // eta=2 for Kyber-768
                    started        <= 1'b1;
                    state          <= S_GENSE_CBD;
                end
            end

            S_GENSE_CBD: begin
                // Streaming: Keccak -> CBD -> poly_ram
                if (sample_done_in) begin
                    started <= 1'b0;
                    state   <= S_GENSE_NEXT;
                end
            end

            S_GENSE_NEXT: begin
                if (N == 3'd5) begin
                    // All 6 polynomials (s[0..2], e[0..2]) done
                    state <= S_NTT_INIT;
                end else begin
                    N     <= N + 3'd1;
                    state <= S_GENSE_PRF_START;
                end
            end

            // ============================================================
            // Phase 4: NTT(s[0..2]) and NTT(e[0..2])
            // ============================================================
            S_NTT_INIT: begin
                ntt_cnt <= 3'd0;
                started <= 1'b0;
                state   <= S_NTT_LOAD;
            end

            S_NTT_LOAD: begin
                // Bridge: LOAD_A from poly_ram[9+ntt_cnt] into ntt_core mem_a
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;  // Kyber
                    brg_poly_id   <= ntt_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_RUN;
                end
            end

            S_NTT_RUN: begin
                // NTT forward transform
                if (!started) begin
                    ntt_mode  <= 1'b0;  // Kyber
                    ntt_op    <= OP_NTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_STORE;
                end
            end

            S_NTT_STORE: begin
                // Bridge: STORE_A back to same poly_ram slot
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= ntt_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_NEXT;
                end
            end

            S_NTT_NEXT: begin
                if (ntt_cnt == 3'd5) begin
                    // All 6 NTTs done
                    state <= S_COMP_INIT;
                end else begin
                    ntt_cnt <= ntt_cnt + 3'd1;
                    state   <= S_NTT_LOAD;
                end
            end

            // ============================================================
            // Phase 5: t_hat[i] = sum_j( A_hat[i][j] * s_hat[j] ) + e_hat[i]
            // ============================================================
            S_COMP_INIT: begin
                idx_i   <= 2'd0;
                idx_j   <= 2'd0;
                started <= 1'b0;
                state   <= S_COMP_LOAD_A;
            end

            S_COMP_LOAD_A: begin
                // Bridge: LOAD_A <- A_hat[i][j]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_a_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_LOAD_B;
                end
            end

            S_COMP_LOAD_B: begin
                // Bridge: LOAD_B <- s_hat[j]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_B;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_s_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_PMUL;
                end
            end

            S_COMP_PMUL: begin
                // NTT pointwise multiply: mem_a = mem_a * mem_b
                if (!started) begin
                    ntt_mode  <= 1'b0;
                    ntt_op    <= OP_PMUL;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_STORE;
                end
            end

            S_COMP_STORE: begin
                // Bridge: STORE_A -> temp slot
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= SL_TMP;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_ACCUM;
                end
            end

            S_COMP_ACCUM: begin
                // j==0: COPY temp -> t_hat[i]
                // j>0 : ADD  t_hat[i] + temp -> t_hat[i]
                if (!started) begin
                    alu_algo_mode <= 1'b0;
                    if (idx_j == 2'd0) begin
                        alu_op         <= ALU_COPY;
                        alu_poly_a_id  <= SL_TMP;
                        alu_poly_b_id  <= 5'd0;
                        alu_poly_dst_id<= comp_t_slot;
                    end else begin
                        alu_op         <= ALU_ADD;
                        alu_poly_a_id  <= comp_t_slot;
                        alu_poly_b_id  <= SL_TMP;
                        alu_poly_dst_id<= comp_t_slot;
                    end
                    alu_start <= 1'b1;
                    started   <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_NEXT_J;
                end
            end

            S_COMP_NEXT_J: begin
                if (idx_j == 2'd2) begin
                    // Inner loop complete; apply poly_tomont then add e_hat[i]
                    state <= S_COMP_TOMONT_LOAD;
                end else begin
                    idx_j <= idx_j + 2'd1;
                    state <= S_COMP_LOAD_A;
                end
            end

            // --- poly_tomont: compensate R^-1 from basemul (no INTT to cancel) ---
            S_COMP_TOMONT_LOAD: begin
                // Bridge: LOAD_A <- accumulated basemul result t_hat[i]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_t_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_TOMONT;
                end
            end

            S_COMP_TOMONT: begin
                // NTT core: poly_tomont (multiply all coeffs by R^2 mod q)
                if (!started) begin
                    ntt_mode  <= 1'b0;  // Kyber
                    ntt_op    <= OP_TOMONT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_TOMONT_STORE;
                end
            end

            S_COMP_TOMONT_STORE: begin
                // Bridge: STORE_A -> t_hat[i] slot (Barrett reduce during store)
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_t_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_ADD_E;
                end
            end

            S_COMP_ADD_E: begin
                // ALU: t_hat[i] = t_hat[i] + e_hat[i]
                if (!started) begin
                    alu_algo_mode  <= 1'b0;
                    alu_op         <= ALU_ADD;
                    alu_poly_a_id  <= comp_t_slot;
                    alu_poly_b_id  <= comp_e_slot;
                    alu_poly_dst_id<= comp_t_slot;
                    alu_start      <= 1'b1;
                    started        <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_NEXT_I;
                end
            end

            S_COMP_NEXT_I: begin
                if (idx_i == 2'd2) begin
                    // All rows complete
                    state <= S_DONE;
                end else begin
                    idx_i <= idx_i + 2'd1;
                    idx_j <= 2'd0;
                    state <= S_COMP_LOAD_A;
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
