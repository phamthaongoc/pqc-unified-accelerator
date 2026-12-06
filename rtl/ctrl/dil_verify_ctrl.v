`timescale 1ns / 1ps
// ============================================================================
// dil_verify_ctrl.v — Dilithium-3 (ML-DSA-65) Verify Control FSM
// FIPS 204 Algorithm 8 — ML-DSA.Verify_internal
//
//   w'[i] = INTT( sum_j A_hat[i][j] (.) NTT(z[j]) - c_hat (.) NTT(t1[i]*2^d) )
//   w1'[i] = UseHint(h[i], w'[i])        (combinational, gamma2=(q-1)/32)
//   c_tilde' = SHAKE256( mu || w1Encode(w1') )
//   accept iff c_tilde' == c_tilde (and ||z||<g1-b, wt(h)<=omega checked in golden)
//
//   Poly RAM slots:
//     0..4   z (NTT'd in place)        SL_Z
//     5..10  t1*2^d (NTT'd in place)   SL_T1
//     11..16 w' accumulator / w1'      SL_W
//     17..22 h (hint bits)             SL_H
//     23     c then c_hat              SL_CHAT
//     24     TMP_A (GenA / c_hat copy) SL_TMP_A
//     25     TMP_MUL (PMUL result)     SL_TMP_MUL
//
//   Inputs loaded before start via seed_wr:
//     seed_addr 0..7  = rho (8w), 8..23 = mu (16w), 24..35 = c_tilde (12w)
//   z, t1*2^d, h preloaded into poly_ram by caller.
// ============================================================================
module dil_verify_ctrl (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start,
    output reg         busy,
    output reg         done,
    output reg         accept,      // 1 = signature valid (c_tilde' == c_tilde)

    // Seed/input load
    input  wire        seed_wr,
    input  wire [5:0]  seed_addr,   // 0..7 rho, 8..23 mu, 24..35 c_tilde
    input  wire [31:0] seed_data,

    // Keccak
    output reg  [1:0]  kec_func,
    output reg         kec_start,
    output wire [31:0] kec_din,
    output wire        kec_din_valid,
    output wire        kec_din_last,
    output wire [1:0]  kec_din_num,
    output wire        kec_dout_next,
    // Sampling
    output wire [2:0]  sample_mode,
    output reg         sample_start,
    output reg         sample_eta_sel,
    output wire [31:0] sample_din,
    output wire        sample_din_valid,
    // Poly RAM A/B
    output wire        ram_a_en, output wire ram_a_we,
    output wire [12:0] ram_a_addr, output wire [22:0] ram_a_wdata,
    output wire        ram_b_en, output wire ram_b_we,
    output wire [12:0] ram_b_addr, output wire [22:0] ram_b_wdata,
    // Bridge
    output reg         brg_start,
    output reg  [1:0]  brg_cmd,
    output reg         brg_algo_mode,
    output reg  [4:0]  brg_poly_id,
    // NTT
    output reg         ntt_mode,
    output reg  [1:0]  ntt_op,
    output reg         ntt_start,
    // ALU
    output reg         alu_start,
    output reg         alu_algo_mode,
    output reg  [1:0]  alu_op,
    output reg  [4:0]  alu_poly_a_id,
    output reg  [4:0]  alu_poly_b_id,
    output reg  [4:0]  alu_poly_dst_id,

    // Inputs from datapath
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
    input  wire [22:0] ram_a_rdata,
    input  wire [22:0] ram_b_rdata
);

    // Constants
    localparam DIL_K = 6, DIL_L = 5;
    localparam [22:0] Q = 23'd8380417;
    localparam [22:0] GAMMA2 = 23'd261888;
    localparam [23:0] ALPHA  = 24'd523776;     // 2*gamma2
    localparam [24:0] QHALF  = 25'd4190208;    // (Q-1)/2

    localparam [4:0] SL_Z=5'd0, SL_T1=5'd5, SL_W=5'd11, SL_H=5'd17,
                     SL_CHAT=5'd23, SL_TMP_A=5'd24, SL_TMP_MUL=5'd25;

    localparam BRG_LOAD_A=2'b00, BRG_LOAD_B=2'b01, BRG_STORE_A=2'b10;
    localparam NTT_FWD=2'b00, NTT_INV=2'b01, NTT_PMUL=2'b10;
    localparam ALU_ADD=2'b00, ALU_SUB=2'b01, ALU_COPY=2'b10;
    localparam KEC_SHAKE128=2'b00, KEC_SHAKE256=2'b01;

    // Seed storage
    reg [31:0] rho_reg [0:7];
    reg [31:0] mu_reg  [0:15];
    reg [31:0] ctilde_mem [0:11];
    always @(posedge clk) begin
        if (seed_wr) begin
            if      (seed_addr < 6'd8)  rho_reg[seed_addr[2:0]]      <= seed_data;
            else if (seed_addr < 6'd24) mu_reg[seed_addr - 6'd8]     <= seed_data;
            else                        ctilde_mem[seed_addr - 6'd24] <= seed_data;
        end
    end

    // c_tilde' squeezed (12 words) for final compare
    reg [31:0] ctilde2 [0:11];

    // ================= State encoding =================
    localparam [7:0]
      S_IDLE=0,
      // P0 SampleInBall(c_tilde)->c, NTT(c)->c_hat
      P0_KINIT=1, P0_KABS=2, P0_KWAIT=3, P0_SIB_ST=4, P0_SIB_STR=5, P0_SIB_DN=6,
      P0_NC_LD=7, P0_NC_LW=8, P0_NC_GO=9, P0_NC_WT=10, P0_NC_ST=11, P0_NC_SW=12,
      // P1 NTT z[0..4]
      P1_LD=13, P1_LW=14, P1_GO=15, P1_WT=16, P1_ST=17, P1_SW=18,
      // P2 NTT t1d[0..5]
      P2_LD=19, P2_LW=20, P2_GO=21, P2_WT=22, P2_ST=23, P2_SW=24,
      // P3a A*z accumulate (column-major)
      P3_INIT=25, P3_LDB_Z=26, P3_LDB_W=27,
      P3_GENA_INIT=28, P3_GENA_ABS=29, P3_GENA_KW=30, P3_GENA_SMP=31, P3_GENA_STR=32, P3_GENA_DN=33,
      P3_LDA_TMP=34, P3_LDA_TW=35, P3_PMUL=36, P3_PMUL_W=37, P3_STMUL=38, P3_STMUL_W=39,
      P3_ACC=40, P3_ACC_W=41, P3_NEXT_ROW=42, P3_NEXT_COL=43,
      // P3b ct1 = c_hat*t1d_hat[i], w[i]=w[i]-ct1
      P3B_INIT=44, P3B_LDA_C=45, P3B_LDA_CW=46, P3B_LDB_T1=47, P3B_LDB_T1W=48,
      P3B_PMUL=49, P3B_PMUL_W=50, P3B_STMUL=51, P3B_STMUL_W=52, P3B_SUB=53, P3B_SUB_W=54, P3B_NEXT=55,
      // P3c INTT(w[i])
      P3C_INIT=56, P3C_LD=57, P3C_LW=58, P3C_GO=59, P3C_WT=60, P3C_ST=61, P3C_SW=62,
      // P4 UseHint(h[i], w[i]) -> w1'[i] (combinational)
      P4_INIT=63, P4_READ=64, P4_RWAIT=65, P4_LATCH=66, P4_WRITE=67, P4_NEXT=68,
      // P5 hash mu || w1pack(w1')
      P5_KINIT=69, P5_ABS_MU=70, P5_HB_INIT=71, P5_HB_READ=72, P5_HB_RWAIT=73,
      P5_HB_LATCH=74, P5_HB_PACK=75, P5_HB_ABSORB=76, P5_HB_NEXT=77, P5_KFIN=78, P5_SQ=79,
      // P6 compare
      P6_CMP=80,
      S_DONE=81;

    reg [7:0] state, state_next;

    // Working regs
    reg [4:0] cnt_i, cnt_j;
    reg [5:0] abs_cnt;
    reg       sq_wait;
    reg [4:0] sq_cnt;
    reg       started;
    reg [7:0] coeff_cnt;
    reg       phase_streaming;
    reg [2:0] sample_mode_r;

    // Phase 5 packing
    reg [31:0] hb_pack;
    reg [2:0]  hb_nibble_cnt;
    reg [4:0]  p5_poly_cnt;
    reg [7:0]  p5_coeff_cnt;

    // Phase 4 UseHint regs
    reg [22:0] uh_r;       // latched w coeff
    reg        uh_h;       // latched hint bit

    // ---- Keccak absorb mux ----
    reg [31:0] abs_word;
    reg [1:0]  abs_num;
    reg        abs_last, abs_valid;
    assign kec_din = abs_word; assign kec_din_valid = abs_valid;
    assign kec_din_last = abs_last; assign kec_din_num = abs_num;
    reg sq_next; assign kec_dout_next = sq_next;
    assign sample_din = kec_dout;
    assign sample_din_valid = kec_dout_valid & phase_streaming & ~sq_wait;
    assign sample_mode = sample_mode_r;

    // ---- RAM port drive ----
    reg        ram_a_en_r, ram_a_we_r;
    reg [12:0] ram_a_addr_r;
    reg [22:0] ram_a_wdata_r;
    reg        ram_b_en_r, ram_b_we_r;
    reg [12:0] ram_b_addr_r;
    reg [22:0] ram_b_wdata_r;
    assign ram_a_en=ram_a_en_r; assign ram_a_we=ram_a_we_r;
    assign ram_a_addr=ram_a_addr_r; assign ram_a_wdata=ram_a_wdata_r;
    assign ram_b_en=ram_b_en_r; assign ram_b_we=ram_b_we_r;
    assign ram_b_addr=ram_b_addr_r; assign ram_b_wdata=ram_b_wdata_r;

    // ---- UseHint combinational (gamma2=(q-1)/32) ----
    wire [23:0] uh_t0 = {1'b0, uh_r} + 24'd127;
    wire [16:0] uh_t1 = uh_t0[23:7];
    wire [26:0] uh_t2 = {10'd0, uh_t1} + {uh_t1, 10'd0};   // *1025
    wire [26:0] uh_t3 = uh_t2 + 27'd2097152;               // +2^21
    wire [3:0]  uh_a1 = uh_t3[25:22];                       // >>22 & 15
    wire [23:0] uh_a1a = uh_a1 * ALPHA;                     // a1*alpha (<2^24)
    wire signed [25:0] uh_a0_pre = $signed({2'b0, uh_r}) - $signed({2'b0, uh_a1a});
    wire signed [25:0] uh_a0 = (uh_a0_pre > $signed({1'b0,QHALF})) ?
                               (uh_a0_pre - $signed({3'b0,Q})) : uh_a0_pre;
    wire        uh_a0_pos = (uh_a0 > 0);
    wire [3:0]  uh_up = (uh_a1==4'd15) ? 4'd0  : uh_a1+4'd1;
    wire [3:0]  uh_dn = (uh_a1==4'd0)  ? 4'd15 : uh_a1-4'd1;
    wire [3:0]  uh_w1 = (uh_h==1'b0) ? uh_a1 : (uh_a0_pos ? uh_up : uh_dn);

    // ---- w1 nibble for Phase 5 pack (w1' already 0..15 in SL_W) ----
    wire [3:0]  p5_nibble = ram_a_rdata[3:0];

    // ================= State register =================
    always @(posedge clk or negedge rst_n)
        if (!rst_n) state <= S_IDLE; else state <= state_next;

    // ================= Sequential outputs =================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy<=0; done<=0; accept<=0;
            kec_func<=0; kec_start<=0;
            sample_start<=0; sample_eta_sel<=0;
            brg_start<=0; brg_cmd<=0; brg_algo_mode<=0; brg_poly_id<=0;
            ntt_mode<=0; ntt_op<=0; ntt_start<=0;
            alu_start<=0; alu_algo_mode<=0; alu_op<=0;
            alu_poly_a_id<=0; alu_poly_b_id<=0; alu_poly_dst_id<=0;
            cnt_i<=0; cnt_j<=0; abs_cnt<=0; sq_wait<=0; sq_cnt<=0; started<=0;
            coeff_cnt<=0; phase_streaming<=0; sample_mode_r<=0;
            hb_pack<=0; hb_nibble_cnt<=0; p5_poly_cnt<=0; p5_coeff_cnt<=0;
            uh_r<=0; uh_h<=0;
            abs_word<=0; abs_num<=0; abs_last<=0; abs_valid<=0; sq_next<=0;
            ram_a_en_r<=0; ram_a_we_r<=0; ram_a_addr_r<=0; ram_a_wdata_r<=0;
            ram_b_en_r<=0; ram_b_we_r<=0; ram_b_addr_r<=0; ram_b_wdata_r<=0;
        end else begin
            // per-cycle pulse defaults
            kec_start<=0; sample_start<=0; brg_start<=0; ntt_start<=0; alu_start<=0;
            abs_valid<=0; sq_next<=0; done<=0;
            ram_a_en_r<=0; ram_a_we_r<=0; ram_b_en_r<=0; ram_b_we_r<=0;

            case (state)
            S_IDLE: begin
                if (start) begin busy<=1; accept<=0; cnt_i<=0; cnt_j<=0; started<=0; end
            end

            // ===== P0: SampleInBall(c_tilde) =====
            P0_KINIT: begin kec_func<=KEC_SHAKE256; kec_start<=1; abs_cnt<=0; started<=0; end
            P0_KABS: begin
                if (kec_din_ready) begin
                    if (abs_cnt < 6'd11) begin
                        abs_word<=ctilde_mem[abs_cnt]; abs_num<=0; abs_last<=0; abs_valid<=1;
                        abs_cnt<=abs_cnt+1;
                    end else if (abs_cnt==6'd11 && !started) begin
                        abs_word<=ctilde_mem[11]; abs_num<=0; abs_last<=1; abs_valid<=1; started<=1;
                    end
                end
            end
            P0_KWAIT: started<=0;
            P0_SIB_ST: if (!started) begin sample_mode_r<=3'd5; sample_start<=1; phase_streaming<=1; started<=1; end
            P0_SIB_STR: begin
                if (sample_din_next_in && !sq_wait) begin sq_next<=1; sq_wait<=1; end
                else if (sq_wait) sq_wait<=0;
                if (sample_coeff_valid_in) begin
                    ram_a_en_r<=1; ram_a_we_r<=1;
                    ram_a_addr_r<={SL_CHAT, sample_coeff_idx_in}; ram_a_wdata_r<=sample_coeff_in;
                end
            end
            P0_SIB_DN: begin phase_streaming<=0; sq_wait<=0; started<=0; end
            P0_NC_LD: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_A; brg_algo_mode<=1; brg_poly_id<=SL_CHAT; started<=1; end
            P0_NC_LW: started<=0;
            P0_NC_GO: if (!started) begin ntt_mode<=1; ntt_op<=NTT_FWD; ntt_start<=1; started<=1; end
            P0_NC_WT: started<=0;
            P0_NC_ST: if (!started) begin brg_start<=1; brg_cmd<=BRG_STORE_A; brg_algo_mode<=1; brg_poly_id<=SL_CHAT; started<=1; end
            P0_NC_SW: if (brg_done) started<=0;

            // ===== P1: NTT z[j] in place =====
            P1_LD: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_A; brg_algo_mode<=1; brg_poly_id<=SL_Z+cnt_j[4:0]; started<=1; end
            P1_LW: started<=0;
            P1_GO: if (!started) begin ntt_mode<=1; ntt_op<=NTT_FWD; ntt_start<=1; started<=1; end
            P1_WT: started<=0;
            P1_ST: if (!started) begin brg_start<=1; brg_cmd<=BRG_STORE_A; brg_algo_mode<=1; brg_poly_id<=SL_Z+cnt_j[4:0]; started<=1; end
            P1_SW: if (brg_done) begin if (cnt_j<DIL_L-1) cnt_j<=cnt_j+1; else cnt_j<=0; started<=0; end

            // ===== P2: NTT t1d[i] in place =====
            P2_LD: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_A; brg_algo_mode<=1; brg_poly_id<=SL_T1+cnt_i[4:0]; started<=1; end
            P2_LW: started<=0;
            P2_GO: if (!started) begin ntt_mode<=1; ntt_op<=NTT_FWD; ntt_start<=1; started<=1; end
            P2_WT: started<=0;
            P2_ST: if (!started) begin brg_start<=1; brg_cmd<=BRG_STORE_A; brg_algo_mode<=1; brg_poly_id<=SL_T1+cnt_i[4:0]; started<=1; end
            P2_SW: if (brg_done) begin if (cnt_i<DIL_K-1) cnt_i<=cnt_i+1; else cnt_i<=0; started<=0; end

            // ===== P3a: A*z accumulate (for each col j, for each row i) =====
            P3_INIT: begin cnt_j<=0; cnt_i<=0; started<=0; end
            P3_LDB_Z: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_B; brg_algo_mode<=1; brg_poly_id<=SL_Z+cnt_j[4:0]; started<=1; end
            P3_LDB_W: begin started<=0; cnt_i<=0; end
            P3_GENA_INIT: begin kec_func<=KEC_SHAKE128; kec_start<=1; abs_cnt<=0; started<=0; end
            P3_GENA_ABS: begin
                if (kec_din_ready) begin
                    if (abs_cnt<6'd8) begin
                        abs_word<=rho_reg[abs_cnt[2:0]]; abs_num<=0; abs_last<=0; abs_valid<=1; abs_cnt<=abs_cnt+1;
                    end else if (!started) begin
                        abs_word<={16'd0, 3'd0, cnt_i, 3'd0, cnt_j}; abs_num<=2'b10; abs_last<=1; abs_valid<=1; started<=1;
                    end
                end
            end
            P3_GENA_KW: started<=0;
            P3_GENA_SMP: if (!started) begin sample_mode_r<=3'd1; sample_start<=1; phase_streaming<=1; started<=1; end
            P3_GENA_STR: begin
                if (sample_din_next_in && !sq_wait) begin sq_next<=1; sq_wait<=1; end
                else if (sq_wait) sq_wait<=0;
                if (sample_coeff_valid_in) begin
                    ram_a_en_r<=1; ram_a_we_r<=1; ram_a_addr_r<={SL_TMP_A, sample_coeff_idx_in}; ram_a_wdata_r<=sample_coeff_in;
                end
            end
            P3_GENA_DN: begin phase_streaming<=0; sq_wait<=0; started<=0; end
            P3_LDA_TMP: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_A; brg_algo_mode<=1; brg_poly_id<=SL_TMP_A; started<=1; end
            P3_LDA_TW: started<=0;
            P3_PMUL: if (!started) begin ntt_mode<=1; ntt_op<=NTT_PMUL; ntt_start<=1; started<=1; end
            P3_PMUL_W: started<=0;
            P3_STMUL: if (!started) begin brg_start<=1; brg_cmd<=BRG_STORE_A; brg_algo_mode<=1; brg_poly_id<=SL_TMP_MUL; started<=1; end
            P3_STMUL_W: started<=0;
            P3_ACC: if (!started) begin
                alu_start<=1; alu_algo_mode<=1;
                if (cnt_j==5'd0) begin alu_op<=ALU_COPY; alu_poly_a_id<=SL_TMP_MUL; end
                else begin alu_op<=ALU_ADD; alu_poly_a_id<=SL_W+cnt_i[4:0]; alu_poly_b_id<=SL_TMP_MUL; end
                alu_poly_dst_id<=SL_W+cnt_i[4:0]; started<=1;
            end
            P3_ACC_W: started<=0;
            P3_NEXT_ROW: if (cnt_i<DIL_K-1) begin cnt_i<=cnt_i+1; started<=0; end
            P3_NEXT_COL: begin cnt_i<=0; if (cnt_j<DIL_L-1) begin cnt_j<=cnt_j+1; started<=0; end else begin cnt_j<=0; started<=0; end end

            // ===== P3b: ct1 = c_hat (.) t1d_hat[i]; w[i] = w[i] - ct1 =====
            P3B_INIT: begin cnt_i<=0; started<=0; end
            P3B_LDA_C: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_A; brg_algo_mode<=1; brg_poly_id<=SL_CHAT; started<=1; end
            P3B_LDA_CW: started<=0;
            P3B_LDB_T1: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_B; brg_algo_mode<=1; brg_poly_id<=SL_T1+cnt_i[4:0]; started<=1; end
            P3B_LDB_T1W: started<=0;
            P3B_PMUL: if (!started) begin ntt_mode<=1; ntt_op<=NTT_PMUL; ntt_start<=1; started<=1; end
            P3B_PMUL_W: started<=0;
            P3B_STMUL: if (!started) begin brg_start<=1; brg_cmd<=BRG_STORE_A; brg_algo_mode<=1; brg_poly_id<=SL_TMP_MUL; started<=1; end
            P3B_STMUL_W: started<=0;
            P3B_SUB: if (!started) begin
                alu_start<=1; alu_algo_mode<=1; alu_op<=ALU_SUB;
                alu_poly_a_id<=SL_W+cnt_i[4:0]; alu_poly_b_id<=SL_TMP_MUL; alu_poly_dst_id<=SL_W+cnt_i[4:0]; started<=1;
            end
            P3B_SUB_W: started<=0;
            P3B_NEXT: if (cnt_i<DIL_K-1) begin cnt_i<=cnt_i+1; started<=0; end else begin cnt_i<=0; started<=0; end

            // ===== P3c: INTT(w[i]) =====
            P3C_INIT: begin cnt_i<=0; started<=0; end
            P3C_LD: if (!started) begin brg_start<=1; brg_cmd<=BRG_LOAD_A; brg_algo_mode<=1; brg_poly_id<=SL_W+cnt_i[4:0]; started<=1; end
            P3C_LW: started<=0;
            P3C_GO: if (!started) begin ntt_mode<=1; ntt_op<=NTT_INV; ntt_start<=1; started<=1; end
            P3C_WT: started<=0;
            P3C_ST: if (!started) begin brg_start<=1; brg_cmd<=BRG_STORE_A; brg_algo_mode<=1; brg_poly_id<=SL_W+cnt_i[4:0]; started<=1; end
            P3C_SW: if (brg_done) begin if (cnt_i<DIL_K-1) cnt_i<=cnt_i+1; else cnt_i<=0; started<=0; end

            // ===== P4: UseHint(h[i], w[i]) -> w1'[i] =====
            P4_INIT: begin cnt_i<=0; coeff_cnt<=0; started<=0; end
            P4_READ: begin
                // Port A: w[i][coeff], Port B: h[i][coeff]
                ram_a_en_r<=1; ram_a_we_r<=0; ram_a_addr_r<={SL_W+cnt_i[4:0], coeff_cnt};
                ram_b_en_r<=1; ram_b_we_r<=0; ram_b_addr_r<={SL_H+cnt_i[4:0], coeff_cnt};
            end
            P4_RWAIT: ; // BRAM latency
            P4_LATCH: begin uh_r<=ram_a_rdata; uh_h<=ram_b_rdata[0]; end
            P4_WRITE: begin
                // write UseHint result to SL_W[i][coeff] (overwrite w with w1')
                ram_a_en_r<=1; ram_a_we_r<=1; ram_a_addr_r<={SL_W+cnt_i[4:0], coeff_cnt}; ram_a_wdata_r<={19'd0, uh_w1};
                if (coeff_cnt<8'd255) coeff_cnt<=coeff_cnt+1;
            end
            P4_NEXT: begin
                coeff_cnt<=0;
                if (cnt_i<DIL_K-1) cnt_i<=cnt_i+1; else cnt_i<=0;
                started<=0;
            end

            // ===== P5: c_tilde' = SHAKE256(mu || w1pack(w1')) =====
            P5_KINIT: begin kec_func<=KEC_SHAKE256; kec_start<=1; abs_cnt<=0; started<=0; sq_cnt<=0; sq_wait<=0; end
            P5_ABS_MU: begin
                if (kec_din_ready) begin
                    if (abs_cnt<6'd15) begin abs_word<=mu_reg[abs_cnt[3:0]]; abs_num<=0; abs_last<=0; abs_valid<=1; abs_cnt<=abs_cnt+1; end
                    else if (abs_cnt==6'd15 && !started) begin abs_word<=mu_reg[15]; abs_num<=0; abs_last<=0; abs_valid<=1; started<=1; end
                end
            end
            P5_HB_INIT: begin p5_poly_cnt<=0; p5_coeff_cnt<=0; hb_pack<=0; hb_nibble_cnt<=0; started<=0; end
            P5_HB_READ: begin ram_a_en_r<=1; ram_a_we_r<=0; ram_a_addr_r<={SL_W+p5_poly_cnt[4:0], p5_coeff_cnt}; end
            P5_HB_RWAIT: ;
            P5_HB_LATCH: uh_r<=ram_a_rdata;   // reuse uh_r to hold w1' coeff
            P5_HB_PACK: begin
                hb_pack <= hb_pack | ({28'd0, uh_r[3:0]} << (hb_nibble_cnt*4));
                hb_nibble_cnt <= hb_nibble_cnt+1;
                p5_coeff_cnt  <= p5_coeff_cnt+1;
            end
            P5_HB_ABSORB: begin
                if (kec_din_ready) begin
                    abs_last <= (p5_poly_cnt==DIL_K-1) && (p5_coeff_cnt==8'd0);
                    abs_word <= hb_pack; abs_num<=0; abs_valid<=1;
                    hb_pack<=0; hb_nibble_cnt<=0;
                end
            end
            P5_HB_NEXT: begin if (p5_poly_cnt<DIL_K-1) begin p5_poly_cnt<=p5_poly_cnt+1; p5_coeff_cnt<=0; started<=0; end else started<=0; end
            P5_KFIN: begin started<=0; sq_cnt<=0; sq_wait<=0; end
            P5_SQ: begin
                if (sq_cnt<5'd12) begin
                    if (!sq_wait) begin sq_next<=1; sq_wait<=1; end
                    else begin sq_wait<=0; if (kec_dout_valid) begin ctilde2[sq_cnt[3:0]]<=kec_dout; sq_cnt<=sq_cnt+1; end end
                end
            end

            // ===== P6: compare =====
            P6_CMP: begin
                accept <= (ctilde2[0]==ctilde_mem[0]) && (ctilde2[1]==ctilde_mem[1]) &&
                          (ctilde2[2]==ctilde_mem[2]) && (ctilde2[3]==ctilde_mem[3]) &&
                          (ctilde2[4]==ctilde_mem[4]) && (ctilde2[5]==ctilde_mem[5]) &&
                          (ctilde2[6]==ctilde_mem[6]) && (ctilde2[7]==ctilde_mem[7]) &&
                          (ctilde2[8]==ctilde_mem[8]) && (ctilde2[9]==ctilde_mem[9]) &&
                          (ctilde2[10]==ctilde_mem[10]) && (ctilde2[11]==ctilde_mem[11]);
            end

            S_DONE: begin busy<=0; done<=1; end
            default: ;
            endcase
        end
    end

    // ================= Next-state (combinational) =================
    always @(*) begin
        state_next = state;
        case (state)
        S_IDLE: if (start) state_next = P0_KINIT;
        // P0
        P0_KINIT: state_next=P0_KABS;
        P0_KABS: if (started) state_next=P0_KWAIT;
        P0_KWAIT: if (kec_dout_valid) state_next=P0_SIB_ST;
        P0_SIB_ST: if (started) state_next=P0_SIB_STR;
        P0_SIB_STR: if (sample_done_in) state_next=P0_SIB_DN;
        P0_SIB_DN: state_next=P0_NC_LD;
        P0_NC_LD: if (started) state_next=P0_NC_LW;
        P0_NC_LW: if (brg_done) state_next=P0_NC_GO;
        P0_NC_GO: if (started) state_next=P0_NC_WT;
        P0_NC_WT: if (ntt_done) state_next=P0_NC_ST;
        P0_NC_ST: if (started) state_next=P0_NC_SW;
        P0_NC_SW: if (brg_done) state_next=P1_LD;
        // P1
        P1_LD: if (started) state_next=P1_LW;
        P1_LW: if (brg_done) state_next=P1_GO;
        P1_GO: if (started) state_next=P1_WT;
        P1_WT: if (ntt_done) state_next=P1_ST;
        P1_ST: if (started) state_next=P1_SW;
        P1_SW: if (brg_done) state_next = (cnt_j<DIL_L-1) ? P1_LD : P2_LD;
        // P2
        P2_LD: if (started) state_next=P2_LW;
        P2_LW: if (brg_done) state_next=P2_GO;
        P2_GO: if (started) state_next=P2_WT;
        P2_WT: if (ntt_done) state_next=P2_ST;
        P2_ST: if (started) state_next=P2_SW;
        P2_SW: if (brg_done) state_next = (cnt_i<DIL_K-1) ? P2_LD : P3_INIT;
        // P3a
        P3_INIT: state_next=P3_LDB_Z;
        P3_LDB_Z: if (started) state_next=P3_LDB_W;
        P3_LDB_W: if (brg_done) state_next=P3_GENA_INIT;
        P3_GENA_INIT: state_next=P3_GENA_ABS;
        P3_GENA_ABS: if (started) state_next=P3_GENA_KW;
        P3_GENA_KW: if (kec_dout_valid) state_next=P3_GENA_SMP;
        P3_GENA_SMP: if (started) state_next=P3_GENA_STR;
        P3_GENA_STR: if (sample_done_in) state_next=P3_GENA_DN;
        P3_GENA_DN: state_next=P3_LDA_TMP;
        P3_LDA_TMP: if (started) state_next=P3_LDA_TW;
        P3_LDA_TW: if (brg_done) state_next=P3_PMUL;
        P3_PMUL: if (started) state_next=P3_PMUL_W;
        P3_PMUL_W: if (ntt_done) state_next=P3_STMUL;
        P3_STMUL: if (started) state_next=P3_STMUL_W;
        P3_STMUL_W: if (brg_done) state_next=P3_ACC;
        P3_ACC: if (started) state_next=P3_ACC_W;
        P3_ACC_W: if (alu_done) state_next=P3_NEXT_ROW;
        P3_NEXT_ROW: state_next = (cnt_i<DIL_K-1) ? P3_GENA_INIT : P3_NEXT_COL;
        P3_NEXT_COL: state_next = (cnt_j<DIL_L-1) ? P3_LDB_Z : P3B_INIT;
        // P3b
        P3B_INIT: state_next=P3B_LDA_C;
        P3B_LDA_C: if (started) state_next=P3B_LDA_CW;
        P3B_LDA_CW: if (brg_done) state_next=P3B_LDB_T1;
        P3B_LDB_T1: if (started) state_next=P3B_LDB_T1W;
        P3B_LDB_T1W: if (brg_done) state_next=P3B_PMUL;
        P3B_PMUL: if (started) state_next=P3B_PMUL_W;
        P3B_PMUL_W: if (ntt_done) state_next=P3B_STMUL;
        P3B_STMUL: if (started) state_next=P3B_STMUL_W;
        P3B_STMUL_W: if (brg_done) state_next=P3B_SUB;
        P3B_SUB: if (started) state_next=P3B_SUB_W;
        P3B_SUB_W: if (alu_done) state_next=P3B_NEXT;
        P3B_NEXT: state_next = (cnt_i<DIL_K-1) ? P3B_LDA_C : P3C_INIT;
        // P3c
        P3C_INIT: state_next=P3C_LD;
        P3C_LD: if (started) state_next=P3C_LW;
        P3C_LW: if (brg_done) state_next=P3C_GO;
        P3C_GO: if (started) state_next=P3C_WT;
        P3C_WT: if (ntt_done) state_next=P3C_ST;
        P3C_ST: if (started) state_next=P3C_SW;
        P3C_SW: if (brg_done) state_next = (cnt_i<DIL_K-1) ? P3C_LD : P4_INIT;
        // P4
        P4_INIT: state_next=P4_READ;
        P4_READ: state_next=P4_RWAIT;
        P4_RWAIT: state_next=P4_LATCH;
        P4_LATCH: state_next=P4_WRITE;
        P4_WRITE: state_next = (coeff_cnt==8'd255) ? P4_NEXT : P4_READ;
        P4_NEXT: state_next = (cnt_i<DIL_K-1) ? P4_READ : P5_KINIT;
        // P5
        P5_KINIT: state_next=P5_ABS_MU;
        P5_ABS_MU: if (started) state_next=P5_HB_INIT;
        P5_HB_INIT: state_next=P5_HB_READ;
        P5_HB_READ: state_next=P5_HB_RWAIT;
        P5_HB_RWAIT: state_next=P5_HB_LATCH;
        P5_HB_LATCH: state_next=P5_HB_PACK;
        P5_HB_PACK: state_next = (hb_nibble_cnt==3'd7) ? P5_HB_ABSORB : P5_HB_READ;
        P5_HB_ABSORB: if (kec_din_ready) begin
                         if (p5_coeff_cnt==8'd0 && p5_poly_cnt==DIL_K-1) state_next=P5_KFIN;
                         else if (p5_coeff_cnt==8'd0) state_next=P5_HB_NEXT;
                         else state_next=P5_HB_READ;
                      end
        P5_HB_NEXT: state_next=P5_HB_READ;
        P5_KFIN: if (kec_dout_valid) state_next=P5_SQ;
        P5_SQ: if (sq_cnt>=5'd12) state_next=P6_CMP;
        P6_CMP: state_next=S_DONE;
        S_DONE: state_next=S_IDLE;
        default: state_next=S_IDLE;
        endcase
    end

endmodule
