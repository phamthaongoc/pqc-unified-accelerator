// ============================================================================
// kyber_decrypt_ctrl.v — Kyber Decrypt Control FSM (FIPS 203 K-PKE.Decrypt)
// ============================================================================
// Orchestrates the full Kyber-768 decryption:
//   Input : dk = s_hat[0..2],  ciphertext = (u[0..2], v)
//   Phase 1: u_hat[i] = NTT(u[i])                              for i=0..2
//   Phase 2: w = INTT( sum_j( s_hat[j] * u_hat[j] ) )
//   Phase 3: m_poly = v - w                                     (mod q)
//
//   Montgomery factor: basemul's R^-1 cancels with invntt's R — no tomont needed
//
// Poly RAM slot allocation (K=3, Kyber-768):
//   Slots  0..2  : s_hat[0..2]  (from dk, pre-loaded by TB/top)
//   Slots  3..5  : u[0..2]      (from ciphertext, pre-loaded; NTT'd in place)
//   Slot   6     : v            (from ciphertext, pre-loaded)
//   Slot   7     : w            (basemul accumulation, then INTT'd)
//   Slot   8     : temp         (basemul scratch)
//   Slot   9     : m_poly       (output: v - w)
// ============================================================================

module kyber_decrypt_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    // --- Control interface ---
    input  wire        start,          // pulse to begin Decrypt
    output reg         busy,
    output reg         done,           // pulse when complete

    // === Outputs driving unified_top ===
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
    localparam [4:0] SL_S    = 5'd0;   // s_hat base (0..2)
    localparam [4:0] SL_U    = 5'd3;   // u base (3..5), NTT'd in place
    localparam [4:0] SL_V    = 5'd6;   // v (6)
    localparam [4:0] SL_W    = 5'd7;   // w accumulation / INTT result (7)
    localparam [4:0] SL_TMP  = 5'd8;   // basemul scratch (8)
    localparam [4:0] SL_M    = 5'd9;   // m_poly = v - w (9)

    // NTT operations
    localparam [1:0] OP_NTT  = 2'b00;
    localparam [1:0] OP_INTT = 2'b01;
    localparam [1:0] OP_PMUL = 2'b10;

    // ALU operations
    localparam [1:0] ALU_ADD  = 2'b00;
    localparam [1:0] ALU_SUB  = 2'b01;
    localparam [1:0] ALU_COPY = 2'b10;

    // Bridge commands
    localparam [1:0] BRG_LOAD_A  = 2'b00;
    localparam [1:0] BRG_LOAD_B  = 2'b01;
    localparam [1:0] BRG_STORE_A = 2'b10;

    // ================================================================
    // FSM states
    // ================================================================
    localparam [4:0]
        S_IDLE          = 5'd0,
        // Phase 1: NTT(u[i]) for i=0..2
        S_NTT_INIT      = 5'd1,
        S_NTT_LOAD      = 5'd2,   // bridge LOAD_A from u[i]
        S_NTT_RUN       = 5'd3,   // NTT forward
        S_NTT_STORE     = 5'd4,   // bridge STORE_A to u[i] (Barrett)
        S_NTT_NEXT      = 5'd5,   // i++ or Phase 2
        // Phase 2: basemul accumulation + INTT
        S_COMP_INIT     = 5'd6,
        S_COMP_LOAD_A   = 5'd7,   // bridge LOAD_A from s_hat[j]
        S_COMP_LOAD_B   = 5'd8,   // bridge LOAD_B from u_hat[j]
        S_COMP_PMUL     = 5'd9,   // NTT basemul
        S_COMP_STORE    = 5'd10,  // bridge STORE_A to temp
        S_COMP_ACCUM    = 5'd11,  // ALU: j==0? COPY->w : ADD w+temp->w
        S_COMP_NEXT_J   = 5'd12,  // j++ or INTT
        S_INTT_LOAD     = 5'd13,  // bridge LOAD_A from w
        S_INTT_RUN      = 5'd14,  // INTT
        S_INTT_STORE    = 5'd15,  // bridge STORE_A to w (Barrett)
        // Phase 3: m_poly = v - w
        S_ALU_SUB       = 5'd16,
        S_DONE          = 5'd17;

    reg [4:0] state;

    // Loop counters
    reg [1:0] idx_i;   // Phase 1: u index (0..2)
    reg [1:0] idx_j;   // Phase 2: inner product index (0..2)

    // Shared "operation started" latch (same pattern as keygen/encrypt)
    reg started;

    // ================================================================
    // One-pulse control outputs
    // ================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            brg_start <= 1'b0;
            ntt_start <= 1'b0;
            alu_start <= 1'b0;
        end else begin
            if (brg_start) brg_start <= 1'b0;
            if (ntt_start) ntt_start <= 1'b0;
            if (alu_start) alu_start <= 1'b0;
        end
    end

    // ================================================================
    // Main FSM
    // ================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= S_IDLE;
            busy    <= 1'b0;
            done    <= 1'b0;
            started <= 1'b0;
            idx_i   <= 2'd0;
            idx_j   <= 2'd0;
        end else begin
            // Clear single-cycle pulses
            if (done) done <= 1'b0;

            case (state)

            S_IDLE: begin
                if (start) begin
                    busy    <= 1'b1;
                    done    <= 1'b0;
                    started <= 1'b0;
                    state   <= S_NTT_INIT;
                end
            end

            // ============================================================
            // Phase 1: NTT(u[i]) for i = 0..2
            // ============================================================
            S_NTT_INIT: begin
                idx_i   <= 2'd0;
                started <= 1'b0;
                state   <= S_NTT_LOAD;
            end

            S_NTT_LOAD: begin
                // Bridge: LOAD_A <- u[idx_i]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;       // Kyber
                    brg_poly_id   <= SL_U + {3'd0, idx_i};
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_RUN;
                end
            end

            S_NTT_RUN: begin
                // NTT core: forward NTT
                if (!started) begin
                    ntt_mode  <= 1'b0;           // Kyber
                    ntt_op    <= OP_NTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_STORE;
                end
            end

            S_NTT_STORE: begin
                // Bridge: STORE_A -> u[idx_i] (Barrett reduce during store)
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= SL_U + {3'd0, idx_i};
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_NTT_NEXT;
                end
            end

            S_NTT_NEXT: begin
                if (idx_i == 2'd2) begin
                    // All 3 u_hat computed; move to Phase 2
                    state <= S_COMP_INIT;
                end else begin
                    idx_i   <= idx_i + 2'd1;
                    started <= 1'b0;
                    state   <= S_NTT_LOAD;
                end
            end

            // ============================================================
            // Phase 2: w = INTT( sum_j( s_hat[j] * u_hat[j] ) )
            // ============================================================
            S_COMP_INIT: begin
                idx_j   <= 2'd0;
                started <= 1'b0;
                state   <= S_COMP_LOAD_A;
            end

            S_COMP_LOAD_A: begin
                // Bridge: LOAD_A <- s_hat[j]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= SL_S + {3'd0, idx_j};
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_COMP_LOAD_B;
                end
            end

            S_COMP_LOAD_B: begin
                // Bridge: LOAD_B <- u_hat[j]
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_B;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= SL_U + {3'd0, idx_j};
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
                // j==0: COPY temp -> w
                // j>0:  ADD  w + temp -> w
                if (!started) begin
                    alu_algo_mode <= 1'b0;
                    if (idx_j == 2'd0) begin
                        alu_op         <= ALU_COPY;
                        alu_poly_a_id  <= SL_TMP;
                        alu_poly_b_id  <= 5'd0;
                        alu_poly_dst_id<= SL_W;
                    end else begin
                        alu_op         <= ALU_ADD;
                        alu_poly_a_id  <= SL_W;
                        alu_poly_b_id  <= SL_TMP;
                        alu_poly_dst_id<= SL_W;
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
                    // Inner product complete; proceed to INTT
                    state <= S_INTT_LOAD;
                end else begin
                    idx_j <= idx_j + 2'd1;
                    state <= S_COMP_LOAD_A;
                end
            end

            // --- INTT pipeline (no tomont — R^-1 * R = 1) ---
            S_INTT_LOAD: begin
                // Bridge: LOAD_A <- w_hat (NTT-domain accumulation)
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_LOAD_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= SL_W;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_INTT_RUN;
                end
            end

            S_INTT_RUN: begin
                // NTT core: INTT
                if (!started) begin
                    ntt_mode  <= 1'b0;
                    ntt_op    <= OP_INTT;
                    ntt_start <= 1'b1;
                    started   <= 1'b1;
                end else if (ntt_done) begin
                    started <= 1'b0;
                    state   <= S_INTT_STORE;
                end
            end

            S_INTT_STORE: begin
                // Bridge: STORE_A -> w slot (Barrett reduce)
                if (!started) begin
                    brg_start     <= 1'b1;
                    brg_cmd       <= BRG_STORE_A;
                    brg_algo_mode <= 1'b0;
                    brg_poly_id   <= SL_W;
                    started       <= 1'b1;
                end else if (brg_done) begin
                    started <= 1'b0;
                    state   <= S_ALU_SUB;
                end
            end

            // ============================================================
            // Phase 3: m_poly = v - w
            // ============================================================
            S_ALU_SUB: begin
                if (!started) begin
                    alu_algo_mode  <= 1'b0;
                    alu_op         <= ALU_SUB;
                    alu_poly_a_id  <= SL_V;
                    alu_poly_b_id  <= SL_W;
                    alu_poly_dst_id<= SL_M;
                    alu_start      <= 1'b1;
                    started        <= 1'b1;
                end else if (alu_done) begin
                    started <= 1'b0;
                    state   <= S_DONE;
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
