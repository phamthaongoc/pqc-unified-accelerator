`timescale 1ns / 1ps
// =============================================================================
// Unified Kyber-Dilithium Post-Quantum Crypto Accelerator — Top Level
// =============================================================================
// Integrates:
//   1. NTT/INTT/Pointwise core (shared Kyber/Dilithium, 23-bit datapath)
//   2. Keccak/SHAKE/SHA3 engine (SHAKE-128/256, SHA3-256/512)
//   3. Sampling modules: CBD (Kyber), Rejection Uniform/Bounded (Dilithium)
//   4. Codec modules: Kyber Compress/Decompress, Dilithium Encode/Decode,
//      Bit-Pack, Bit-Unpack
//   5. Polynomial RAM (true dual-port BRAM, 32 slots x 256 x 23-bit)
//   6. Polynomial ALU (add/sub/copy/neg mod q, shared Kyber/Dilithium)
//   7. Dilithium Rounding (Power2Round, Decompose, HighBits, LowBits,
//      MakeHint, UseHint)
//   8. NTT-RAM Bridge (data mover giua poly_ram va ntt_core)
//
// Target: Zynq UltraScale+ MPSoC (KV260 / ZCU106)
// =============================================================================

module unified_top (
    input  wire               clk,
    input  wire               rst_n,

    // =========================================================================
    // Polynomial RAM external interface
    // =========================================================================
    // Direct access to poly_ram when no compute unit is active.
    // Port A — external read/write
    input  wire               pram_ext_a_en,
    input  wire               pram_ext_a_we,
    input  wire [12:0]        pram_ext_a_addr,
    input  wire [22:0]        pram_ext_a_wdata,
    output wire [22:0]        pram_ext_a_rdata,
    // Port B — external read/write
    input  wire               pram_ext_b_en,
    input  wire               pram_ext_b_we,
    input  wire [12:0]        pram_ext_b_addr,
    input  wire [22:0]        pram_ext_b_wdata,
    output wire [22:0]        pram_ext_b_rdata,

    // =========================================================================
    // Polynomial ALU interface
    // =========================================================================
    input  wire               alu_start,
    input  wire               alu_algo_mode,  // 0=Kyber, 1=Dilithium
    input  wire [1:0]         alu_op,         // 00=ADD, 01=SUB, 10=COPY, 11=NEG
    input  wire [4:0]         alu_poly_a_id,
    input  wire [4:0]         alu_poly_b_id,
    input  wire [4:0]         alu_poly_dst_id,
    output wire               alu_busy,
    output wire               alu_done,

    // =========================================================================
    // Dilithium Rounding interface
    // =========================================================================
    input  wire               round_start,
    input  wire [2:0]         round_mode,
    output wire               round_busy,
    output wire               round_done,
    input  wire [22:0]        round_din,
    input  wire               round_din_valid,
    output wire               round_din_next,
    input  wire [22:0]        round_din2,
    output wire [22:0]        round_dout,
    output wire               round_dout_valid,
    output wire               round_r0_phase,
    output wire  [7:0]        round_coeff_idx,

    // =========================================================================
    // NTT-RAM Bridge interface
    // =========================================================================
    input  wire               brg_start,
    input  wire [1:0]         brg_cmd,       // 00=LOAD_A, 01=LOAD_B, 10=STORE_A, 11=STORE_B
    input  wire               brg_algo_mode, // 0=Kyber, 1=Dilithium
    input  wire [4:0]         brg_poly_id,   // poly_ram slot
    output wire               brg_busy,
    output wire               brg_done,

    // =========================================================================
    // NTT core interface
    // =========================================================================
    input  wire               ntt_mode,    // 0=Kyber, 1=Dilithium
    input  wire [1:0]         ntt_op,      // 00=NTT, 01=INTT, 10=PMUL
    input  wire               ntt_start,
    output wire               ntt_done,
    // Coefficient memory port (direct external access, khi bridge va ALU deu IDLE)
    input  wire               ext_we,
    input  wire               ext_sel,     // 0=mem_a, 1=mem_b
    input  wire        [7:0]  ext_addr,
    input  wire signed [31:0] ext_wdata,
    output wire signed [31:0] ext_rdata,

    // =========================================================================
    // Keccak/SHAKE/SHA3 interface
    // =========================================================================
    input  wire [1:0]         keccak_func, // 00=SHAKE128, 01=SHAKE256,
                                           // 10=SHA3-256, 11=SHA3-512
    input  wire               keccak_start,
    output wire               keccak_busy,
    // Absorb port
    input  wire [31:0]        keccak_din,
    input  wire               keccak_din_valid,
    output wire               keccak_din_ready,
    input  wire               keccak_din_last,
    input  wire [1:0]         keccak_din_num,  // Valid bytes: 0=4, 1=1, 2=2, 3=3
    // Squeeze port
    output wire [31:0]        keccak_dout,
    output wire               keccak_dout_valid,
    input  wire               keccak_dout_next,

    // =========================================================================
    // Sampling interface
    // =========================================================================
    input  wire [2:0]         sample_mode,   // 000=CBD, 001=RejUniform, 010=RejBounded, 011=KyberParse, 100=ExpandMask, 101=SampleInBall
    input  wire               sample_start,
    input  wire               sample_eta_sel,// CBD: 0=eta2, 1=eta3
                                             // RejBound: 0=eta2, 1=eta4
    output wire               sample_busy,
    output wire               sample_done,
    // Sampling data input (from SHAKE squeeze or external)
    input  wire [31:0]        sample_din,
    input  wire               sample_din_valid,
    output wire               sample_din_next,
    // Coefficient output
    output wire [22:0]        sample_coeff,
    output wire               sample_coeff_valid,
    output wire  [7:0]        sample_coeff_idx,

    // =========================================================================
    // Codec interface
    // =========================================================================
    input  wire [1:0]         codec_mode,      // 00=KyCompress, 01=DilCodec,
                                               // 10=BitPack,    11=BitUnpack
    input  wire               codec_start,
    output wire               codec_busy,
    output wire               codec_done,
    // Kyber compress config
    input  wire [3:0]         codec_ky_d,      // d parameter (1,4,5,10,11)
    input  wire               codec_ky_decomp, // 0=compress, 1=decompress
    // Dilithium codec config
    input  wire [2:0]         codec_dil_mode,  // enc_mode (8 modes)
    input  wire               codec_dil_decode, // 0=encode, 1=decode
    // Bit-packing config
    input  wire [4:0]         codec_bit_width,
    input  wire [8:0]         codec_num_coeffs,
    // Coefficient data port (shared in/out)
    input  wire [22:0]        codec_coeff_in,
    input  wire               codec_coeff_in_valid,
    output wire               codec_coeff_in_next,
    output wire [22:0]        codec_coeff_out,
    output wire               codec_coeff_out_valid,
    output wire  [7:0]        codec_coeff_idx,
    // Word data port (bit_pack output / bit_unpack input)
    input  wire [31:0]        codec_word_in,
    input  wire               codec_word_in_valid,
    output wire               codec_word_in_next,
    output wire [31:0]        codec_word_out,
    output wire               codec_word_out_valid
);

    // =========================================================================
    // NTT/INTT/Pointwise Core
    // =========================================================================
    // Forward declarations: wires duoc dinh nghia trong khoi bridge/mux ben duoi,
    // nhung ntt_core can dung chung.
    wire                ntt_we_mux, ntt_sel_mux;
    wire         [7:0]  ntt_addr_mux;
    wire signed [31:0]  ntt_wdata_mux;
    wire signed [31:0]  ntt_rdata_w;

    ntt_core u_ntt (
        .clk     (clk),
        .rst_n   (rst_n),
        .mode    (ntt_mode),
        .op      (ntt_op),
        .start   (ntt_start),
        .done    (ntt_done),
        .ext_we  (ntt_we_mux),
        .ext_sel (ntt_sel_mux),
        .ext_addr(ntt_addr_mux),
        .ext_wdata(ntt_wdata_mux),
        .ext_rdata(ntt_rdata_w)
    );

    // =========================================================================
    // Keccak/SHAKE/SHA3 Engine
    // =========================================================================
    keccak_top u_keccak (
        .clk       (clk),
        .rst_n     (rst_n),
        .func_sel  (keccak_func),
        .start     (keccak_start),
        .busy      (keccak_busy),
        .din       (keccak_din),
        .din_valid (keccak_din_valid),
        .din_ready (keccak_din_ready),
        .din_last  (keccak_din_last),
        .din_num   (keccak_din_num),
        .dout      (keccak_dout),
        .dout_valid(keccak_dout_valid),
        .dout_next (keccak_dout_next)
    );

    // =========================================================================
    // Sampling Modules
    // =========================================================================

    // --- CBD Sampler (Kyber) ---
    wire        cbd_busy, cbd_done, cbd_din_next, cbd_coeff_valid;
    wire [11:0] cbd_coeff;
    wire  [7:0] cbd_coeff_idx;

    cbd_sampler u_cbd (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (sample_start & (sample_mode == 3'b000)),
        .eta_sel    (sample_eta_sel),
        .busy       (cbd_busy),
        .done       (cbd_done),
        .din        (sample_din),
        .din_valid  (sample_din_valid & (sample_mode == 3'b000)),
        .din_next   (cbd_din_next),
        .coeff      (cbd_coeff),
        .coeff_valid(cbd_coeff_valid),
        .coeff_idx  (cbd_coeff_idx)
    );

    // --- Rejection Uniform Sampler (Dilithium A matrix) ---
    wire        reju_busy, reju_done, reju_din_next, reju_coeff_valid;
    wire [22:0] reju_coeff;
    wire  [7:0] reju_coeff_idx;

    rej_uniform u_rej_uniform (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (sample_start & (sample_mode == 3'b001)),
        .busy       (reju_busy),
        .done       (reju_done),
        .din        (sample_din),
        .din_valid  (sample_din_valid & (sample_mode == 3'b001)),
        .din_next   (reju_din_next),
        .coeff      (reju_coeff),
        .coeff_valid(reju_coeff_valid),
        .coeff_idx  (reju_coeff_idx)
    );

    // --- Rejection Bounded Sampler (Dilithium secret s) ---
    wire        rejb_busy, rejb_done, rejb_din_next, rejb_coeff_valid;
    wire [22:0] rejb_coeff;
    wire  [7:0] rejb_coeff_idx;

    rej_bounded u_rej_bounded (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (sample_start & (sample_mode == 3'b010)),
        .eta_sel    (sample_eta_sel),
        .busy       (rejb_busy),
        .done       (rejb_done),
        .din        (sample_din),
        .din_valid  (sample_din_valid & (sample_mode == 3'b010)),
        .din_next   (rejb_din_next),
        .coeff      (rejb_coeff),
        .coeff_valid(rejb_coeff_valid),
        .coeff_idx  (rejb_coeff_idx)
    );

    // --- Kyber Parse / SampleNTT (Kyber A matrix) ---
    wire        kp_busy, kp_done, kp_din_next, kp_coeff_valid;
    wire [11:0] kp_coeff;
    wire  [7:0] kp_coeff_idx;

    kyber_parse u_kyber_parse (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (sample_start & (sample_mode == 3'b011)),
        .busy       (kp_busy),
        .done       (kp_done),
        .din        (sample_din),
        .din_valid  (sample_din_valid & (sample_mode == 3'b011)),
        .din_next   (kp_din_next),
        .coeff      (kp_coeff),
        .coeff_valid(kp_coeff_valid),
        .coeff_idx  (kp_coeff_idx)
    );

    // --- ExpandMask (Dilithium y sampling, mode 100) ---
    wire        em_busy, em_done, em_din_next, em_coeff_valid;
    wire [22:0] em_coeff;
    wire  [7:0] em_coeff_idx;

    expand_mask u_expand_mask (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (sample_start & (sample_mode == 3'b100)),
        .busy       (em_busy),
        .done       (em_done),
        .din        (sample_din),
        .din_valid  (sample_din_valid & (sample_mode == 3'b100)),
        .din_next   (em_din_next),
        .coeff      (em_coeff),
        .coeff_valid(em_coeff_valid),
        .coeff_idx  (em_coeff_idx)
    );

    // --- SampleInBall (Dilithium challenge c, mode 101) ---
    wire        sib_busy, sib_done, sib_din_next, sib_coeff_valid;
    wire [22:0] sib_coeff;
    wire  [7:0] sib_coeff_idx;

    sample_in_ball u_sample_in_ball (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (sample_start & (sample_mode == 3'b101)),
        .busy       (sib_busy),
        .done       (sib_done),
        .din        (sample_din),
        .din_valid  (sample_din_valid & (sample_mode == 3'b101)),
        .din_next   (sib_din_next),
        .coeff      (sib_coeff),
        .coeff_valid(sib_coeff_valid),
        .coeff_idx  (sib_coeff_idx)
    );

    // --- Sampling output mux ---
    assign sample_busy       = cbd_busy  | reju_busy  | rejb_busy  | kp_busy  | em_busy  | sib_busy;
    assign sample_done       = cbd_done  | reju_done  | rejb_done  | kp_done  | em_done  | sib_done;
    assign sample_din_next   = cbd_din_next | reju_din_next | rejb_din_next | kp_din_next | em_din_next | sib_din_next;

    assign sample_coeff      = reju_busy ? reju_coeff :
                               rejb_busy ? rejb_coeff :
                               em_busy   ? em_coeff   :
                               sib_busy  ? sib_coeff  :
                               kp_busy   ? {11'd0, kp_coeff} :   // zero-extend 12→23 bits
                               {11'd0, cbd_coeff};                // zero-extend 12→23 bits
    assign sample_coeff_valid = cbd_coeff_valid | reju_coeff_valid | rejb_coeff_valid |
                                kp_coeff_valid  | em_coeff_valid   | sib_coeff_valid;
    assign sample_coeff_idx   = cbd_busy  ? cbd_coeff_idx :
                                reju_busy ? reju_coeff_idx :
                                kp_busy   ? kp_coeff_idx :
                                em_busy   ? em_coeff_idx :
                                sib_busy  ? sib_coeff_idx :
                                rejb_coeff_idx;

    // =========================================================================
    // Codec Modules
    // =========================================================================

    // --- Kyber Compress/Decompress ---
    wire        kyc_busy, kyc_done, kyc_din_next, kyc_dout_valid;
    wire [11:0] kyc_dout;
    wire  [7:0] kyc_coeff_idx;

    kyber_compress u_kyber_compress (
        .clk       (clk),
        .rst_n     (rst_n),
        .start     (codec_start & (codec_mode == 2'b00)),
        .d_val     (codec_ky_d),
        .mode      (codec_ky_decomp),
        .busy      (kyc_busy),
        .done      (kyc_done),
        .din       (codec_coeff_in[11:0]),
        .din_valid (codec_coeff_in_valid & (codec_mode == 2'b00)),
        .din_next  (kyc_din_next),
        .dout      (kyc_dout),
        .dout_valid(kyc_dout_valid),
        .coeff_idx (kyc_coeff_idx)
    );

    // --- Dilithium Coefficient Codec ---
    wire        dcc_busy, dcc_done, dcc_din_next, dcc_dout_valid;
    wire [22:0] dcc_dout;
    wire  [7:0] dcc_coeff_idx;

    dil_codec u_dil_codec (
        .clk       (clk),
        .rst_n     (rst_n),
        .start     (codec_start & (codec_mode == 2'b01)),
        .enc_mode  (codec_dil_mode),
        .direction (codec_dil_decode),
        .busy      (dcc_busy),
        .done      (dcc_done),
        .din       (codec_coeff_in),
        .din_valid (codec_coeff_in_valid & (codec_mode == 2'b01)),
        .din_next  (dcc_din_next),
        .dout      (dcc_dout),
        .dout_valid(dcc_dout_valid),
        .coeff_idx (dcc_coeff_idx)
    );

    // --- Bit-Pack: coefficients → 32-bit words ---
    wire        bpk_busy, bpk_done, bpk_coeff_next, bpk_word_valid;
    wire [31:0] bpk_word_out;

    bit_pack u_bit_pack (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (codec_start & (codec_mode == 2'b10)),
        .bit_width  (codec_bit_width),
        .num_coeffs (codec_num_coeffs),
        .busy       (bpk_busy),
        .done       (bpk_done),
        .coeff_in   (codec_coeff_in),
        .coeff_valid(codec_coeff_in_valid & (codec_mode == 2'b10)),
        .coeff_next (bpk_coeff_next),
        .word_out   (bpk_word_out),
        .word_valid (bpk_word_valid)
    );

    // --- Bit-Unpack: 32-bit words → coefficients ---
    wire        bup_busy, bup_done, bup_word_next, bup_coeff_valid;
    wire [22:0] bup_coeff_out;
    wire  [7:0] bup_coeff_idx;

    bit_unpack u_bit_unpack (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (codec_start & (codec_mode == 2'b11)),
        .bit_width  (codec_bit_width),
        .num_coeffs (codec_num_coeffs),
        .busy       (bup_busy),
        .done       (bup_done),
        .word_in    (codec_word_in),
        .word_valid (codec_word_in_valid & (codec_mode == 2'b11)),
        .word_next  (bup_word_next),
        .coeff_out  (bup_coeff_out),
        .coeff_valid(bup_coeff_valid),
        .coeff_idx  (bup_coeff_idx)
    );

    // --- Codec output mux ---
    assign codec_busy      = kyc_busy  | dcc_busy  | bpk_busy  | bup_busy;
    assign codec_done      = kyc_done  | dcc_done  | bpk_done  | bup_done;

    // Coefficient input handshake: din_next / coeff_next back-pressure
    assign codec_coeff_in_next = kyc_din_next | dcc_din_next | bpk_coeff_next;

    // Coefficient output: kyber(12-bit zero-ext), dilithium(23-bit), bit_unpack(23-bit)
    assign codec_coeff_out = dcc_busy ? dcc_dout :
                             bup_busy ? bup_coeff_out :
                             {11'd0, kyc_dout};
    assign codec_coeff_out_valid = kyc_dout_valid | dcc_dout_valid | bup_coeff_valid;
    assign codec_coeff_idx = kyc_busy ? kyc_coeff_idx :
                             dcc_busy ? dcc_coeff_idx :
                             bup_coeff_idx;

    // Word data: bit_pack output, bit_unpack input handshake
    assign codec_word_out       = bpk_word_out;
    assign codec_word_out_valid = bpk_word_valid;
    assign codec_word_in_next   = bup_word_next;

    // =========================================================================
    // NTT-RAM Bridge
    // =========================================================================
    // Data mover giua poly_ram (23-bit BRAM) va ntt_core (32-bit registers).
    // Bridge chiem poly_ram Port A va ntt_core ext port khi busy.

    wire        brg_ram_en, brg_ram_we;
    wire [12:0] brg_ram_addr;
    wire [22:0] brg_ram_wdata;
    wire [22:0] brg_ram_rdata;

    wire                brg_ntt_we, brg_ntt_sel;
    wire         [7:0]  brg_ntt_addr;
    wire signed [31:0]  brg_ntt_wdata;
    wire signed [31:0]  brg_ntt_rdata;

    ntt_ram_bridge u_bridge (
        .clk          (clk),
        .rst_n        (rst_n),
        .start        (brg_start),
        .cmd          (brg_cmd),
        .algo_mode    (brg_algo_mode),
        .poly_id      (brg_poly_id),
        .busy         (brg_busy),
        .done         (brg_done),
        .ram_en       (brg_ram_en),
        .ram_we       (brg_ram_we),
        .ram_addr     (brg_ram_addr),
        .ram_wdata    (brg_ram_wdata),
        .ram_rdata    (brg_ram_rdata),
        .ntt_ext_we   (brg_ntt_we),
        .ntt_ext_sel  (brg_ntt_sel),
        .ntt_ext_addr (brg_ntt_addr),
        .ntt_ext_wdata(brg_ntt_wdata),
        .ntt_ext_rdata(brg_ntt_rdata)
    );

    // =========================================================================
    // NTT core ext port mux: bridge khi bridge busy, external khi khong
    // =========================================================================
    assign ntt_we_mux    = brg_busy ? brg_ntt_we    : ext_we;
    assign ntt_sel_mux   = brg_busy ? brg_ntt_sel   : ext_sel;
    assign ntt_addr_mux  = brg_busy ? brg_ntt_addr  : ext_addr;
    assign ntt_wdata_mux = brg_busy ? brg_ntt_wdata : ext_wdata;

    assign brg_ntt_rdata = ntt_rdata_w;
    assign ext_rdata     = ntt_rdata_w;

    // =========================================================================
    // Polynomial RAM — Shared Coefficient Memory
    // =========================================================================
    // True dual-port BRAM: 32 polynomial slots x 256 coefficients x 23 bits.
    // Port A: mux giua ALU > Bridge > External (chi 1 active tai 1 thoi diem)
    // Port B: mux giua ALU > External

    // ALU-to-RAM wires
    wire        alu_ram_a_en, alu_ram_a_we, alu_ram_b_en, alu_ram_b_we;
    wire [12:0] alu_ram_a_addr, alu_ram_b_addr;
    wire [22:0] alu_ram_a_wdata, alu_ram_b_wdata;
    wire [22:0] ram_a_rdata_w, ram_b_rdata_w;

    // Port A mux: ALU (uu tien cao nhat) > Bridge > External
    wire        pram_a_en    = alu_busy ? alu_ram_a_en    :
                               brg_busy ? brg_ram_en      : pram_ext_a_en;
    wire        pram_a_we    = alu_busy ? alu_ram_a_we    :
                               brg_busy ? brg_ram_we      : pram_ext_a_we;
    wire [12:0] pram_a_addr  = alu_busy ? alu_ram_a_addr  :
                               brg_busy ? brg_ram_addr    : pram_ext_a_addr;
    wire [22:0] pram_a_wdata = alu_busy ? alu_ram_a_wdata :
                               brg_busy ? brg_ram_wdata   : pram_ext_a_wdata;

    // Port B mux: ALU > External (bridge khong dung Port B)
    wire        pram_b_en    = alu_busy ? alu_ram_b_en    : pram_ext_b_en;
    wire        pram_b_we    = alu_busy ? alu_ram_b_we    : pram_ext_b_we;
    wire [12:0] pram_b_addr  = alu_busy ? alu_ram_b_addr  : pram_ext_b_addr;
    wire [22:0] pram_b_wdata = alu_busy ? alu_ram_b_wdata : pram_ext_b_wdata;

    // Read data: tat ca nguoi dung cung doc (chi active user su dung)
    assign pram_ext_a_rdata = ram_a_rdata_w;
    assign pram_ext_b_rdata = ram_b_rdata_w;
    assign brg_ram_rdata    = ram_a_rdata_w;

    poly_ram #(
        .NUM_POLYS (32),
        .COEFF_W   (23)
    ) u_poly_ram (
        .clk     (clk),
        .a_en    (pram_a_en),
        .a_we    (pram_a_we),
        .a_addr  (pram_a_addr),
        .a_wdata (pram_a_wdata),
        .a_rdata (ram_a_rdata_w),
        .b_en    (pram_b_en),
        .b_we    (pram_b_we),
        .b_addr  (pram_b_addr),
        .b_wdata (pram_b_wdata),
        .b_rdata (ram_b_rdata_w)
    );

    // =========================================================================
    // Polynomial ALU — Add / Sub / Copy / Neg mod q
    // =========================================================================

    poly_alu u_poly_alu (
        .clk         (clk),
        .rst_n       (rst_n),
        .start       (alu_start),
        .algo_mode   (alu_algo_mode),
        .op          (alu_op),
        .poly_a_id   (alu_poly_a_id),
        .poly_b_id   (alu_poly_b_id),
        .poly_dst_id (alu_poly_dst_id),
        .busy        (alu_busy),
        .done        (alu_done),
        // RAM Port A (read source a / write result)
        .ram_a_en    (alu_ram_a_en),
        .ram_a_we    (alu_ram_a_we),
        .ram_a_addr  (alu_ram_a_addr),
        .ram_a_wdata (alu_ram_a_wdata),
        .ram_a_rdata (ram_a_rdata_w),
        // RAM Port B (read source b, read-only)
        .ram_b_en    (alu_ram_b_en),
        .ram_b_we    (alu_ram_b_we),
        .ram_b_addr  (alu_ram_b_addr),
        .ram_b_wdata (alu_ram_b_wdata),
        .ram_b_rdata (ram_b_rdata_w)
    );

    // =========================================================================
    // Dilithium Rounding
    // =========================================================================

    dil_round u_dil_round (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (round_start),
        .mode       (round_mode),
        .busy       (round_busy),
        .done       (round_done),
        .din        (round_din),
        .din_valid  (round_din_valid),
        .din_next   (round_din_next),
        .din2       (round_din2),
        .dout       (round_dout),
        .dout_valid (round_dout_valid),
        .r0_phase   (round_r0_phase),
        .coeff_idx  (round_coeff_idx)
    );

endmodule
