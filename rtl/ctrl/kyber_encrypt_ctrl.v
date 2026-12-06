// ============================================================================
// kyber_encrypt_ctrl.v — Kyber Encrypt Control FSM (FIPS 203 K-PKE.Encrypt)
// ============================================================================
// Orchestrates the full Kyber-768 encryption:
//   Input : ek = (t_hat[0..2], rho),  m (32 byte),  r_seed (32 byte)
//   Phase 1: A_hat[i][j]  = SampleNTT( SHAKE-128(rho || j || i) )       [same as KeyGen]
//   Phase 2: r[i], e1[i], e2 = SamplePolyCBD( SHAKE-256(r_seed || N) )  N=0..6
//   Phase 3: r_hat[i] = NTT(r[i])                                        for i=0..2
//   Phase 4: u[i] = INTT( poly_tomont( sum_j(A_hat[j][i]*r_hat[j]) ) ) + e1[i]
//   Phase 5: v    = INTT( poly_tomont( sum_j(t_hat[j]  *r_hat[j]) ) ) + e2 + msg_poly
//
// Poly RAM slot allocation (K=3, Kyber-768):
//   Slots  0..8  : A_hat[i][j]  (i*3+j)
//   Slots  9..11 : r_hat[0..2]  (nonce N=0..2)
//   Slots 12..14 : e1[0..2]     (nonce N=3..5)
//   Slot  15     : e2           (nonce N=6)
//   Slots 16..18 : t_hat[0..2]  (from public key, pre-loaded by TB/top)
//   Slot  19     : temp         (basemul accumulator scratch)
//   Slots 20..22 : u[0..2]      (output ciphertext part 1)
//   Slot  23     : v            (output ciphertext part 2)
//   Slot  24     : msg_poly     (message polynomial, pre-loaded by TB/top)
// ============================================================================

module kyber_encrypt_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    // --- Control interface ---
    input  wire        start,          // pulse to begin Encrypt
    output reg         busy,
    output reg         done,           // pulse when complete

    // --- rho load interface (write 8 words before start) ---
    input  wire        rho_wr,
    input  wire [2:0]  rho_addr,       // 0..7
    input  wire [31:0] rho_data,

    // --- r_seed load interface (write 8 words before start) ---
    input  wire        rseed_wr,
    input  wire [2:0]  rseed_addr,     // 0..7
    input  wire [31:0] rseed_data,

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
    output reg         sample_eta_sel, // 0=eta2, 1=eta3
    // Sampling data input (from Keccak during streaming)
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
    output reg  [1:0]  ntt_op,         // 00=NTT,01=INTT,10=PMUL,11=TOMONT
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
    localparam [4:0] SL_R    = 5'd9;   // r_hat base (9..11)
    localparam [4:0] SL_E1   = 5'd12;  // e1 base (12..14)
    localparam [4:0] SL_E2   = 5'd15;  // e2 (15)
    localparam [4:0] SL_T    = 5'd16;  // t_hat base (16..18)
    localparam [4:0] SL_TMP  = 5'd19;  // scratch
    localparam [4:0] SL_U    = 5'd20;  // u base (20..22)
    localparam [4:0] SL_V    = 5'd23;  // v (23)
    localparam [4:0] SL_MSG  = 5'd24;  // msg_poly (24)

    // Keccak function selectors
    localparam [1:0] F_SHAKE128 = 2'b00;
    localparam [1:0] F_SHAKE256 = 2'b01;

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
    // FSM states (6-bit encoding, up to 64 states)
    // ================================================================
    localparam [5:0]
        S_IDLE              = 6'd0,
        // Phase 1: Gen A — SHAKE-128(rho||j||i) + Parse
        S_GENA_INIT         = 6'd1,
        S_GENA_XOF_START    = 6'd2,
        S_GENA_ABSORB       = 6'd3,
        S_GENA_WAIT         = 6'd4,
        S_GENA_PARSE        = 6'd5,
        S_GENA_NEXT         = 6'd6,
        // Phase 2: Gen r, e1, e2 — SHAKE-256(r_seed||N) + CBD (N=0..6)
        S_GENRVE_INIT       = 6'd7,
        S_GENRVE_PRF_START  = 6'd8,
        S_GENRVE_ABSORB     = 6'd9,
        S_GENRVE_WAIT       = 6'd10,
        S_GENRVE_CBD        = 6'd11,
        S_GENRVE_NEXT       = 6'd12,
        // Phase 3: NTT(r[0..2])
        S_NTTR_INIT         = 6'd13,
        S_NTTR_LOAD         = 6'd14,
        S_NTTR_RUN          = 6'd15,
        S_NTTR_STORE        = 6'd16,
        S_NTTR_NEXT         = 6'd17,
        // Phase 4+5: Compute u and v (shared loop)
        S_COMP_INIT         = 6'd18,
        S_COMP_LOAD_A       = 6'd19,
        S_COMP_LOAD_B       = 6'd20,
        S_COMP_PMUL         = 6'd21,
        S_COMP_STORE        = 6'd22,
        S_COMP_ACCUM        = 6'd23,
        S_COMP_NEXT_J       = 6'd24,
        // INTT + noise/msg addition (no poly_tomont — R factors cancel)
        S_COMP_INTT_LOAD    = 6'd25,
        S_COMP_INTT         = 6'd26,
        S_COMP_INTT_STORE   = 6'd27,
        S_COMP_ADD_NOISE    = 6'd28,
        S_COMP_ADD_MSG      = 6'd29,
        S_COMP_NEXT_I       = 6'd30,
        S_DONE              = 6'd31;

    // ================================================================
    // Internal registers
    // ================================================================
    reg [5:0]  state;

    // Input storage: rho (8 words) and r_seed (8 words)
    reg [31:0] rho_reg    [0:7];
    reg [31:0] rseed_reg  [0:7];

    // Iteration counters
    reg [1:0]  idx_i, idx_j;    // matrix indices (0..2)
    reg [2:0]  N;               // PRF counter (0..6 for encrypt)
    reg [1:0]  ntt_cnt;         // NTT phase counter (0..2 for r only)
    reg [3:0]  word_cnt;        // absorb word counter

    // comp_phase: 0 = compute u (Phase 4), 1 = compute v (Phase 5)
    reg        comp_phase;

    // Sub-module start tracking
    reg        started;         // has start pulse been sent?

    // ================================================================
    // Input register writes
    // ================================================================
    always @(posedge clk) begin
        if (rho_wr)
            rho_reg[rho_addr] <= rho_data;
        if (rseed_wr)
            rseed_reg[rseed_addr] <= rseed_data;
    end

    // ================================================================
    // Combinational helper wires
    // ================================================================

    // GenA slot: A_hat[i][j] = slot(i*3+j)
    wire [4:0] a_slot = idx_i * 2'd3 + {3'd0, idx_j};

    // GenRVE slot: N=0..2 -> r(9+N), N=3..5 -> e1(12+N-3), N=6 -> e2(15)
    wire [4:0] rve_slot = (N < 3'd3) ? (SL_R  + {2'd0, N})       :
                           (N < 3'd6) ? (SL_E1 + {2'd0, N} - 5'd3) :
                           SL_E2;

    // NTT phase 3 slot: r[0..2] = slot(9+ntt_cnt)
    wire [4:0] ntt_r_slot = SL_R + {3'd0, ntt_cnt};

    // COMPUTE phase slot selection:
    // comp_phase=0 (U): A^T access = A_hat[j][i] = slot(j*3+i), B = r_hat[j], dst = u[i]
    // comp_phase=1 (V): A = t_hat[j] = slot(16+j),              B = r_hat[j], dst = v
    wire [4:0] comp_a_slot = comp_phase ? (SL_T + {3'd0, idx_j})
                                        : (idx_j * 2'd3 + {3'd0, idx_i});
    wire [4:0] comp_b_slot = SL_R + {3'd0, idx_j};
    wire [4:0] comp_dst_slot = comp_phase ? SL_V
                                          : (SL_U + {3'd0, idx_i});
    // Noise for ADD after INTT:
    // comp_phase=0: e1[i] = slot(12+i)
    // comp_phase=1: e2    = slot(15)
    wire [4:0] noise_slot = comp_phase ? SL_E2
                                       : (SL_E1 + {3'd0, idx_i});

    // Phase flags
    wire phase_streaming = (state == S_GENA_PARSE || state == S_GENRVE_CBD) && started;
    wire phase_absorb    = (state == S_GENA_ABSORB || state == S_GENRVE_ABSORB);

    // Write slot for sampled coefficients
    wire [4:0] write_slot = (state == S_GENA_PARSE) ? a_slot : rve_slot;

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
        S_GENA_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 4'd8) begin
                abs_word = rho_reg[word_cnt[2:0]];
            end else begin
                // Domain separator: byte0=j, byte1=i (FIPS 203)
                abs_word = {16'd0, 6'd0, idx_i, 6'd0, idx_j};
                abs_num  = 2'b10;  // 2 valid bytes
                abs_last = 1'b1;
            end
        end
        S_GENRVE_ABSORB: begin
            abs_valid = 1'b1;
            if (word_cnt < 4'd8) begin
                abs_word = rseed_reg[word_cnt[2:0]];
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
    assign kec_dout_next = phase_streaming ? sample_din_next_in : 1'b0;

    // ================================================================
    // Combinational outputs: Sampling data path (Keccak -> sampler)
    // ================================================================
    assign sample_mode      = (state >= S_GENA_INIT && state <= S_GENA_NEXT) ? 2'b11 :  // KyberParse
                              2'b00;  // CBD (default for GenRVE)
    assign sample_din       = phase_streaming ? kec_dout       : 32'd0;
    assign sample_din_valid = phase_streaming ? kec_dout_valid : 1'b0;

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
            idx_i       <= 2'd0;
            idx_j       <= 2'd0;
            N           <= 3'd0;
            ntt_cnt     <= 2'd0;
            word_cnt    <= 4'd0;
            comp_phase  <= 1'b0;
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
                    busy  <= 1'b1;
                    state <= S_GENA_INIT;
                end
            end

            // ============================================================
            // Phase 1: Generate A matrix — SHAKE-128(rho||j||i) + Parse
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
                    sample_start   <= 1'b1;
                    sample_eta_sel <= 1'b0;
                    started        <= 1'b1;
                    state          <= S_GENA_PARSE;
                end
            end

            S_GENA_PARSE: begin
                if (sample_done_in) begin
                    started <= 1'b0;
                    state   <= S_GENA_NEXT;
                end
            end

            S_GENA_NEXT: begin
                if (idx_j == 2'd2) begin
                    idx_j <= 2'd0;
                    if (idx_i == 2'd2) begin
                        state <= S_GENRVE_INIT;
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
            // Phase 2: Gen r, e1, e2 — SHAKE-256(r_seed||N) + CBD
            // ============================================================
            S_GENRVE_INIT: begin
                N     <= 3'd0;
                state <= S_GENRVE_PRF_START;
            end

            S_GENRVE_PRF_START: begin
                kec_func  <= F_SHAKE256;
                kec_start <= 1'b1;
                word_cnt  <= 4'd0;
                state     <= S_GENRVE_ABSORB;
            end

            S_GENRVE_ABSORB: begin
                if (kec_din_ready && abs_valid) begin
                    if (abs_last) begin
                        word_cnt <= 4'd0;
                        state    <= S_GENRVE_WAIT;
                    end else begin
                        word_cnt <= word_cnt + 4'd1;
                    end
                end
            end

            S_GENRVE_WAIT: begin
                started <= 1'b0;
                if (kec_dout_valid) begin
                    sample_start   <= 1'b1;
                    sample_eta_sel <= 1'b0;  // eta=2 for Kyber-768
                    started        <= 1'b1;
                    state          <= S_GENRVE_CBD;
                end
            end

            S_GENRVE_CBD: begin
                if (sample_done_in) begin
                    started <= 1'b0;
                    state   <= S_GENRVE_NEXT;
                end
            end

            S_GENRVE_NEXT: begin
                if (N == 3'd6) begin
                    // 7 polynomials: r[0..2], e1[0..2], e2
                    state <= S_NTTR_INIT;
                end else begin
                    N     <= N + 3'd1;
                    state <= S_GENRVE_PRF_START;
                end
            end

            // ============================================================
            // Phase 3: NTT(r[0..2])
            // ============================================================
            S_NTTR_INIT: begin
                ntt_cnt <= 2'd0;
                started <= 1'b0;
                state   <= S_NTTR_LOAD;
            end

            S_NTTR_LOAD: begin
                // Bridge: LOAD_A from poly_ram[9+ntt_cnt] into ntt_core mem_a
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;  // Kyber
                    brg_poly_id   <= ntt_r_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTTR_RUN;
                end
            end

            S_NTTR_RUN: begin
                if (!started) begin
                    ntt_mode  <= 1'b0;  // Kyber
                    ntt_op    <= OP_NTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_NTTR_STORE;
                end
            end

            S_NTTR_STORE: begin
                // Bridge: STORE_A back to same poly_ram slot
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= ntt_r_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTTR_NEXT;
                end
            end

            S_NTTR_NEXT: begin
                if (ntt_cnt == 2'd2) begin
                    state <= S_COMP_INIT;
                end else begin
                    ntt_cnt <= ntt_cnt + 2'd1;
                    state   <= S_NTTR_LOAD;
                end
            end

            // ============================================================
            // Phase 4+5: Compute u[i] and v (shared loop)
            // ============================================================
            // comp_phase=0: u[i] = INTT(tomont(sum_j(A^T[j][i]*r_hat[j]))) + e1[i]
            // comp_phase=1: v    = INTT(tomont(sum_j(t_hat[j]*r_hat[j])))   + e2 + msg
            // ============================================================
            S_COMP_INIT: begin
                idx_i      <= 2'd0;
                idx_j      <= 2'd0;
                comp_phase <= 1'b0;  // start with U computation
                started    <= 1'b0;
                state      <= S_COMP_LOAD_A;
            end

            S_COMP_LOAD_A: begin
                // Bridge: LOAD_A <- A^T[j][i] or t_hat[j]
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
                // Bridge: LOAD_B <- r_hat[j]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_B;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_b_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_PMUL;
                end
            end

            S_COMP_PMUL: begin
                // NTT basemul: mem_a = basemul(mem_a, mem_b)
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
                // Bridge: STORE_A -> temp slot (Barrett reduce)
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
                // j==0: COPY temp -> dst
                // j>0:  ADD dst + temp -> dst
                if (!started) begin
                    alu_algo_mode <= 1'b0;
                    if (idx_j == 2'd0) begin
                        alu_op         <= ALU_COPY;
                        alu_poly_a_id  <= SL_TMP;
                        alu_poly_b_id  <= 5'd0;
                        alu_poly_dst_id<= comp_dst_slot;
                    end else begin
                        alu_op         <= ALU_ADD;
                        alu_poly_a_id  <= comp_dst_slot;
                        alu_poly_b_id  <= SL_TMP;
                        alu_poly_dst_id<= comp_dst_slot;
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
                    // Inner loop complete; proceed to INTT
                    // NO poly_tomont — R^-1 from basemul cancels with R from INTT f=1441
                    state <= S_COMP_INTT_LOAD;
                end else begin
                    idx_j <= idx_j + 2'd1;
                    state <= S_COMP_LOAD_A;
                end
            end

            // --- INTT pipeline (no poly_tomont needed) ---
            S_COMP_INTT_LOAD: begin
                // Bridge: LOAD_A <- accumulated NTT-domain sum (u_hat or v_hat)
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_dst_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_INTT;
                end
            end

            S_COMP_INTT: begin
                // NTT core: INTT — R^-1 from basemul is compensated by f=1441 in INTT
                if (!started) begin
                    ntt_mode  <= 1'b0;
                    ntt_op    <= OP_INTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_INTT_STORE;
                end
            end

            S_COMP_INTT_STORE: begin
                // Bridge: STORE_A -> dst slot (Barrett reduce during store)
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= comp_dst_slot;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_ADD_NOISE;
                end
            end

            S_COMP_ADD_NOISE: begin
                // ALU: dst = dst + noise (e1[i] or e2)
                if (!started) begin
                    alu_algo_mode  <= 1'b0;
                    alu_op         <= ALU_ADD;
                    alu_poly_a_id  <= comp_dst_slot;
                    alu_poly_b_id  <= noise_slot;
                    alu_poly_dst_id<= comp_dst_slot;
                    alu_start      <= 1'b1;
                    started        <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    if (comp_phase) begin
                        // Phase V: also add msg_poly
                        state <= S_COMP_ADD_MSG;
                    end else begin
                        // Phase U: done with this u[i]
                        state <= S_COMP_NEXT_I;
                    end
                end
            end

            S_COMP_ADD_MSG: begin
                // ALU: v = v + msg_poly (only during comp_phase=1)
                if (!started) begin
                    alu_algo_mode  <= 1'b0;
                    alu_op         <= ALU_ADD;
                    alu_poly_a_id  <= SL_V;
                    alu_poly_b_id  <= SL_MSG;
                    alu_poly_dst_id<= SL_V;
                    alu_start      <= 1'b1;
                    started        <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    // V computation complete, move to DONE
                    state <= S_DONE;
                end
            end

            S_COMP_NEXT_I: begin
                if (comp_phase == 1'b0 && idx_i == 2'd2) begin
                    // All 3 u[i] done; switch to V computation
                    comp_phase <= 1'b1;
                    idx_i      <= 2'd0;  // not used for V but clear it
                    idx_j      <= 2'd0;
                    state      <= S_COMP_LOAD_A;
                end else if (comp_phase == 1'b0) begin
                    // Next u[i]
                    idx_i <= idx_i + 2'd1;
                    idx_j <= 2'd0;
                    state <= S_COMP_LOAD_A;
                end else begin
                    // comp_phase=1 never reaches here (goes via ADD_MSG -> DONE)
                    state <= S_DONE;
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
