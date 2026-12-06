`timescale 1ns / 1ps
// =============================================================================
// Testbench — Dilithium-3 (ML-DSA-65) KeyGen end-to-end
// =============================================================================
// Verifies the complete Dilithium-3 KeyGen flow:
//   1. Load 32-byte seed (8 words) via seed_wr interface
//   2. Pulse start, wait for done
//   3. Read back t1[0..5] and t0[0..5] from poly_ram Port B
//   4. Compare against golden model (gen_dil_keygen_vectors.py)
//   5. Spot-check intermediate results: s1, s2, s1_hat, A_hat
//
// Architecture: dil_keygen_ctrl (standalone) + unified_top (DUT)
//   - ctrl outputs drive DUT inputs
//   - DUT outputs feed back to ctrl
//   - Testbench uses Port B for readback after KeyGen completes
// =============================================================================

module tb_dil_keygen;

    // ---- Parameters ----
    localparam CLK_PERIOD = 10;
    localparam TIMEOUT    = 5_000_000;   // max cycles before fail (Dilithium is slow)
    localparam DIL_Q      = 8380417;
    localparam DIL_K      = 6;
    localparam DIL_L      = 5;

    // Poly RAM slot layout (Dilithium-3)
    localparam [4:0] SL_S1   = 5'd0;   // s1/s1_hat: slots 0..4
    localparam [4:0] SL_S2   = 5'd5;   // s2: slots 5..10
    localparam [4:0] SL_A    = 5'd11;  // A_hat row: slots 11..15
    localparam [4:0] SL_TMP  = 5'd16;  // scratch
    localparam [4:0] SL_T1   = 5'd17;  // t1: slots 17..22
    localparam [4:0] SL_T0   = 5'd23;  // t0: slots 23..28

    // ---- Clock & reset ----
    reg clk, rst_n;
    always #(CLK_PERIOD/2) clk = ~clk;

    // ---- Seed load interface ----
    reg        seed_wr;
    reg [2:0]  seed_addr;
    reg [31:0] seed_data;

    // ---- Control ----
    reg  start;
    wire busy, done;

    // ================================================================
    // Wires: dil_keygen_ctrl <-> unified_top
    // ================================================================
    // Keccak
    wire [1:0]  w_kec_func;
    wire        w_kec_start;
    wire [31:0] w_kec_din;
    wire        w_kec_din_valid, w_kec_din_last;
    wire [1:0]  w_kec_din_num;
    wire        w_kec_dout_next;
    wire        w_kec_din_ready, w_kec_busy;
    wire [31:0] w_kec_dout;
    wire        w_kec_dout_valid;

    // Sampling
    wire [1:0]  w_sample_mode;
    wire        w_sample_start, w_sample_eta_sel;
    wire [31:0] w_sample_din;
    wire        w_sample_din_valid;
    wire        w_sample_busy, w_sample_done, w_sample_din_next;
    wire [22:0] w_sample_coeff;
    wire        w_sample_coeff_valid;
    wire [7:0]  w_sample_coeff_idx;

    // RAM Port A from ctrl (sampled coefficient writes + P2R writes)
    wire        w_ctrl_ram_a_en, w_ctrl_ram_a_we;
    wire [12:0] w_ctrl_ram_a_addr;
    wire [22:0] w_ctrl_ram_a_wdata;

    // RAM Port B from ctrl (P2R reads)
    wire        w_ctrl_ram_b_en, w_ctrl_ram_b_we;
    wire [12:0] w_ctrl_ram_b_addr;
    wire [22:0] w_ctrl_ram_b_wdata;
    wire [22:0] w_ctrl_ram_b_rdata;

    // Bridge
    wire        w_brg_start;
    wire [1:0]  w_brg_cmd;
    wire        w_brg_algo_mode;
    wire [4:0]  w_brg_poly_id;
    wire        w_brg_busy, w_brg_done;

    // NTT core
    wire        w_ntt_mode;
    wire [1:0]  w_ntt_op;
    wire        w_ntt_start, w_ntt_done;

    // ALU
    wire        w_alu_start, w_alu_algo_mode;
    wire [1:0]  w_alu_op;
    wire [4:0]  w_alu_poly_a_id, w_alu_poly_b_id, w_alu_poly_dst_id;
    wire        w_alu_busy, w_alu_done;

    // Rounding
    wire        w_round_start;
    wire [2:0]  w_round_mode;
    wire [22:0] w_round_din;
    wire        w_round_din_valid;
    wire        w_round_busy, w_round_done;
    wire        w_round_din_next;
    wire [22:0] w_round_dout;
    wire        w_round_dout_valid;
    wire        w_round_r0_phase;
    wire [7:0]  w_round_coeff_idx;

    // ---- Port B mux: ctrl vs testbench readback ----
    reg         tb_b_en;
    reg  [12:0] tb_b_addr;
    wire [22:0] tb_b_rdata_raw;

    // During KeyGen, ctrl drives Port B (for P2R reads).
    // After KeyGen, testbench drives Port B (for readback).
    wire        mux_b_en    = busy ? w_ctrl_ram_b_en    : tb_b_en;
    wire        mux_b_we    = busy ? w_ctrl_ram_b_we    : 1'b0;
    wire [12:0] mux_b_addr  = busy ? w_ctrl_ram_b_addr  : tb_b_addr;
    wire [22:0] mux_b_wdata = busy ? w_ctrl_ram_b_wdata : 23'd0;

    // Port B read data goes to both ctrl and testbench
    assign w_ctrl_ram_b_rdata = tb_b_rdata_raw;

    // ================================================================
    // DUT: unified_top
    // ================================================================
    unified_top dut (
        .clk                (clk),
        .rst_n              (rst_n),

        // Poly RAM Port A — driven by ctrl
        .pram_ext_a_en      (w_ctrl_ram_a_en),
        .pram_ext_a_we      (w_ctrl_ram_a_we),
        .pram_ext_a_addr    (w_ctrl_ram_a_addr),
        .pram_ext_a_wdata   (w_ctrl_ram_a_wdata),
        .pram_ext_a_rdata   (),

        // Poly RAM Port B — muxed (ctrl during KeyGen, testbench after)
        .pram_ext_b_en      (mux_b_en),
        .pram_ext_b_we      (mux_b_we),
        .pram_ext_b_addr    (mux_b_addr),
        .pram_ext_b_wdata   (mux_b_wdata),
        .pram_ext_b_rdata   (tb_b_rdata_raw),

        // ALU
        .alu_start          (w_alu_start),
        .alu_algo_mode      (w_alu_algo_mode),
        .alu_op             (w_alu_op),
        .alu_poly_a_id      (w_alu_poly_a_id),
        .alu_poly_b_id      (w_alu_poly_b_id),
        .alu_poly_dst_id    (w_alu_poly_dst_id),
        .alu_busy           (w_alu_busy),
        .alu_done           (w_alu_done),

        // Rounding — driven by ctrl
        .round_start        (w_round_start),
        .round_mode         (w_round_mode),
        .round_busy         (w_round_busy),
        .round_done         (w_round_done),
        .round_din          (w_round_din),
        .round_din_valid    (w_round_din_valid),
        .round_din_next     (w_round_din_next),
        .round_din2         (23'd0),
        .round_dout         (w_round_dout),
        .round_dout_valid   (w_round_dout_valid),
        .round_r0_phase     (w_round_r0_phase),
        .round_coeff_idx    (w_round_coeff_idx),

        // NTT-RAM Bridge
        .brg_start          (w_brg_start),
        .brg_cmd            (w_brg_cmd),
        .brg_algo_mode      (w_brg_algo_mode),
        .brg_poly_id        (w_brg_poly_id),
        .brg_busy           (w_brg_busy),
        .brg_done           (w_brg_done),

        // NTT core
        .ntt_mode           (w_ntt_mode),
        .ntt_op             (w_ntt_op),
        .ntt_start          (w_ntt_start),
        .ntt_done           (w_ntt_done),
        // NTT direct access — tie off
        .ext_we             (1'b0),
        .ext_sel            (1'b0),
        .ext_addr           (8'd0),
        .ext_wdata          (32'sd0),
        .ext_rdata          (),

        // Keccak
        .keccak_func        (w_kec_func),
        .keccak_start       (w_kec_start),
        .keccak_busy        (w_kec_busy),
        .keccak_din         (w_kec_din),
        .keccak_din_valid   (w_kec_din_valid),
        .keccak_din_ready   (w_kec_din_ready),
        .keccak_din_last    (w_kec_din_last),
        .keccak_din_num     (w_kec_din_num),
        .keccak_dout        (w_kec_dout),
        .keccak_dout_valid  (w_kec_dout_valid),
        .keccak_dout_next   (w_kec_dout_next),

        // Sampling
        .sample_mode        (w_sample_mode),
        .sample_start       (w_sample_start),
        .sample_eta_sel     (w_sample_eta_sel),
        .sample_busy        (w_sample_busy),
        .sample_done        (w_sample_done),
        .sample_din         (w_sample_din),
        .sample_din_valid   (w_sample_din_valid),
        .sample_din_next    (w_sample_din_next),
        .sample_coeff       (w_sample_coeff),
        .sample_coeff_valid (w_sample_coeff_valid),
        .sample_coeff_idx   (w_sample_coeff_idx),

        // Codec — tie off
        .codec_mode           (2'd0),
        .codec_start          (1'b0),
        .codec_busy           (),
        .codec_done           (),
        .codec_ky_d           (4'd0),
        .codec_ky_decomp      (1'b0),
        .codec_dil_mode       (3'd0),
        .codec_dil_decode     (1'b0),
        .codec_bit_width      (5'd0),
        .codec_num_coeffs     (9'd0),
        .codec_coeff_in       (23'd0),
        .codec_coeff_in_valid (1'b0),
        .codec_coeff_in_next  (),
        .codec_coeff_out      (),
        .codec_coeff_out_valid(),
        .codec_coeff_idx      (),
        .codec_word_in        (32'd0),
        .codec_word_in_valid  (1'b0),
        .codec_word_in_next   (),
        .codec_word_out       (),
        .codec_word_out_valid ()
    );

    // ================================================================
    // Controller: dil_keygen_ctrl
    // ================================================================
    dil_keygen_ctrl ctrl (
        .clk                (clk),
        .rst_n              (rst_n),
        .start              (start),
        .busy               (busy),
        .done               (done),
        .seed_wr            (seed_wr),
        .seed_addr          (seed_addr),
        .seed_data          (seed_data),
        // Keccak
        .kec_func           (w_kec_func),
        .kec_start          (w_kec_start),
        .kec_din            (w_kec_din),
        .kec_din_valid      (w_kec_din_valid),
        .kec_din_last       (w_kec_din_last),
        .kec_din_num        (w_kec_din_num),
        .kec_dout_next      (w_kec_dout_next),
        // Sampling
        .sample_mode        (w_sample_mode),
        .sample_start       (w_sample_start),
        .sample_eta_sel     (w_sample_eta_sel),
        .sample_din         (w_sample_din),
        .sample_din_valid   (w_sample_din_valid),
        // RAM Port A
        .ram_a_en           (w_ctrl_ram_a_en),
        .ram_a_we           (w_ctrl_ram_a_we),
        .ram_a_addr         (w_ctrl_ram_a_addr),
        .ram_a_wdata        (w_ctrl_ram_a_wdata),
        // RAM Port B
        .ram_b_en           (w_ctrl_ram_b_en),
        .ram_b_we           (w_ctrl_ram_b_we),
        .ram_b_addr         (w_ctrl_ram_b_addr),
        .ram_b_wdata        (w_ctrl_ram_b_wdata),
        // Bridge
        .brg_start          (w_brg_start),
        .brg_cmd            (w_brg_cmd),
        .brg_algo_mode      (w_brg_algo_mode),
        .brg_poly_id        (w_brg_poly_id),
        // NTT
        .ntt_mode           (w_ntt_mode),
        .ntt_op             (w_ntt_op),
        .ntt_start          (w_ntt_start),
        // ALU
        .alu_start          (w_alu_start),
        .alu_algo_mode      (w_alu_algo_mode),
        .alu_op             (w_alu_op),
        .alu_poly_a_id      (w_alu_poly_a_id),
        .alu_poly_b_id      (w_alu_poly_b_id),
        .alu_poly_dst_id    (w_alu_poly_dst_id),
        // Rounding
        .round_start        (w_round_start),
        .round_mode         (w_round_mode),
        .round_din          (w_round_din),
        .round_din_valid    (w_round_din_valid),
        // Feedback from unified_top
        .kec_din_ready      (w_kec_din_ready),
        .kec_busy           (w_kec_busy),
        .kec_dout           (w_kec_dout),
        .kec_dout_valid     (w_kec_dout_valid),
        .sample_busy_in     (w_sample_busy),
        .sample_done_in     (w_sample_done),
        .sample_din_next_in (w_sample_din_next),
        .sample_coeff_in    (w_sample_coeff),
        .sample_coeff_valid_in(w_sample_coeff_valid),
        .sample_coeff_idx_in(w_sample_coeff_idx),
        .brg_busy           (w_brg_busy),
        .brg_done           (w_brg_done),
        .ntt_done           (w_ntt_done),
        .alu_busy           (w_alu_busy),
        .alu_done           (w_alu_done),
        // Rounding feedback
        .round_busy_in      (w_round_busy),
        .round_done_in      (w_round_done),
        .round_din_next_in  (w_round_din_next),
        .round_dout_in      (w_round_dout),
        .round_dout_valid_in(w_round_dout_valid),
        .round_r0_phase_in  (w_round_r0_phase),
        .round_coeff_idx_in (w_round_coeff_idx),
        // Port B readback
        .ram_b_rdata        (w_ctrl_ram_b_rdata)
    );

    // ================================================================
    // Golden vectors
    // ================================================================
    reg [31:0] seed_words [0:7];

    // t1 — 6 polynomials × 256 coefficients (10-bit values stored as 23-bit)
    reg [22:0] golden_t1_0 [0:255];
    reg [22:0] golden_t1_1 [0:255];
    reg [22:0] golden_t1_2 [0:255];
    reg [22:0] golden_t1_3 [0:255];
    reg [22:0] golden_t1_4 [0:255];
    reg [22:0] golden_t1_5 [0:255];

    // t0 — 6 polynomials × 256 coefficients (23-bit unsigned)
    reg [22:0] golden_t0_0 [0:255];
    reg [22:0] golden_t0_1 [0:255];
    reg [22:0] golden_t0_2 [0:255];
    reg [22:0] golden_t0_3 [0:255];
    reg [22:0] golden_t0_4 [0:255];
    reg [22:0] golden_t0_5 [0:255];

    // s1 — 5 polynomials for spot-check
    reg [22:0] golden_s1_0 [0:255];
    // s2 — first polynomial for spot-check
    reg [22:0] golden_s2_0 [0:255];
    // s1_hat — first polynomial for spot-check
    reg [22:0] golden_s1h_0 [0:255];
    // A_hat[0][0] — first polynomial for spot-check
    reg [22:0] golden_a00  [0:255];

    // Working buffer for verification
    reg [22:0] expected [0:255];

    // ================================================================
    // Test infrastructure
    // ================================================================
    integer cycle_cnt;
    integer errors;
    integer total_errors;
    integer test_num;
    integer i, j;
    reg [22:0] readback;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_cnt <= 0;
        else        cycle_cnt <= cycle_cnt + 1;
    end

    // ================================================================
    // Task: read one coefficient from poly_ram via Port B
    // ================================================================
    task read_poly_b;
        input [4:0] slot;
        input [7:0] idx;
        begin
            @(posedge clk);
            tb_b_en   <= 1'b1;
            tb_b_addr <= {slot, idx};
            @(posedge clk);         // present address
            @(posedge clk);         // BRAM latency: data ready
            readback = tb_b_rdata_raw;
            tb_b_en <= 1'b0;
        end
    endtask

    // ================================================================
    // Task: verify one polynomial slot against 'expected' buffer
    // ================================================================
    task verify_slot;
        input [4:0]   slot;
        input [639:0] label;
        integer vi;
        begin
            errors = 0;
            for (vi = 0; vi < 256; vi = vi + 1) begin
                read_poly_b(slot, vi[7:0]);
                if (readback !== expected[vi]) begin
                    if (errors < 10)
                        $display("    MISMATCH [%0d]: got %06h, exp %06h",
                                 vi, readback, expected[vi]);
                    errors = errors + 1;
                end
            end
            if (errors == 0)
                $display("    PASS (256 coefficients match)");
            else
                $display("    FAIL (%0d mismatches)", errors);
            total_errors = total_errors + errors;
        end
    endtask

    // ================================================================
    // Main test sequence
    // ================================================================
    initial begin
        $dumpfile("tb_dil_keygen.vcd");
        $dumpvars(0, tb_dil_keygen);

        // Load golden vectors
        $readmemh(`VEC_SEED,     seed_words);
        $readmemh(`VEC_T1_0,     golden_t1_0);
        $readmemh(`VEC_T1_1,     golden_t1_1);
        $readmemh(`VEC_T1_2,     golden_t1_2);
        $readmemh(`VEC_T1_3,     golden_t1_3);
        $readmemh(`VEC_T1_4,     golden_t1_4);
        $readmemh(`VEC_T1_5,     golden_t1_5);
        $readmemh(`VEC_T0_0,     golden_t0_0);
        $readmemh(`VEC_T0_1,     golden_t0_1);
        $readmemh(`VEC_T0_2,     golden_t0_2);
        $readmemh(`VEC_T0_3,     golden_t0_3);
        $readmemh(`VEC_T0_4,     golden_t0_4);
        $readmemh(`VEC_T0_5,     golden_t0_5);
        $readmemh(`VEC_S1_0,     golden_s1_0);
        $readmemh(`VEC_S2_0,     golden_s2_0);
        $readmemh(`VEC_S1H_0,    golden_s1h_0);
        $readmemh(`VEC_A00,      golden_a00);

        // Init
        clk          = 0;
        rst_n        = 0;
        start        = 0;
        seed_wr      = 0;
        seed_addr    = 0;
        seed_data    = 0;
        tb_b_en      = 0;
        tb_b_addr    = 0;
        total_errors = 0;
        test_num     = 0;

        // Reset
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);

        $display("==========================================================");
        $display("  Dilithium-3 (ML-DSA-65) KeyGen end-to-end testbench");
        $display("==========================================================");

        // ---- Phase 0: Load 32-byte seed (8 x 32-bit words) ----
        $display("[%0t] Loading seed (8 words)...", $time);
        for (i = 0; i < 8; i = i + 1) begin
            @(posedge clk);
            seed_wr   <= 1'b1;
            seed_addr <= i[2:0];
            seed_data <= seed_words[i];
        end
        @(posedge clk);
        seed_wr <= 1'b0;

        repeat (2) @(posedge clk);

        // ---- Start KeyGen ----
        $display("[%0t] Starting Dilithium KeyGen...", $time);
        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        // ---- Wait for done or timeout ----
        fork
            begin : wait_done
                @(posedge done);
                $display("[%0t] KeyGen DONE in %0d cycles", $time, cycle_cnt);
            end
            begin : timeout_check
                repeat (TIMEOUT) @(posedge clk);
                $display("[%0t] TIMEOUT after %0d cycles!", $time, cycle_cnt);
                total_errors = total_errors + 1;
                disable wait_done;
            end
        join_any
        disable wait_done;
        disable timeout_check;

        if (total_errors > 0) begin
            $display("FAIL - KeyGen did not complete within %0d cycles", TIMEOUT);
            $finish;
        end

        repeat (5) @(posedge clk);

        // ================================================================
        // Verify results by reading back from poly_ram Port B
        // ================================================================

        // ---- Test 1-6: t1[0..5] (slots 17..22) ----
        test_num = 1;
        $display("[%0t] Test %0d: Verify t1[0] (slot %0d)...", $time, test_num, SL_T1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1_0[i];
        verify_slot(SL_T1 + 5'd0, "t1[0]");

        test_num = 2;
        $display("[%0t] Test %0d: Verify t1[1] (slot %0d)...", $time, test_num, SL_T1 + 1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1_1[i];
        verify_slot(SL_T1 + 5'd1, "t1[1]");

        test_num = 3;
        $display("[%0t] Test %0d: Verify t1[2] (slot %0d)...", $time, test_num, SL_T1 + 2);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1_2[i];
        verify_slot(SL_T1 + 5'd2, "t1[2]");

        test_num = 4;
        $display("[%0t] Test %0d: Verify t1[3] (slot %0d)...", $time, test_num, SL_T1 + 3);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1_3[i];
        verify_slot(SL_T1 + 5'd3, "t1[3]");

        test_num = 5;
        $display("[%0t] Test %0d: Verify t1[4] (slot %0d)...", $time, test_num, SL_T1 + 4);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1_4[i];
        verify_slot(SL_T1 + 5'd4, "t1[4]");

        test_num = 6;
        $display("[%0t] Test %0d: Verify t1[5] (slot %0d)...", $time, test_num, SL_T1 + 5);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1_5[i];
        verify_slot(SL_T1 + 5'd5, "t1[5]");

        // ---- Test 7-12: t0[0..5] (slots 23..28) ----
        test_num = 7;
        $display("[%0t] Test %0d: Verify t0[0] (slot %0d)...", $time, test_num, SL_T0);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0_0[i];
        verify_slot(SL_T0 + 5'd0, "t0[0]");

        test_num = 8;
        $display("[%0t] Test %0d: Verify t0[1] (slot %0d)...", $time, test_num, SL_T0 + 1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0_1[i];
        verify_slot(SL_T0 + 5'd1, "t0[1]");

        test_num = 9;
        $display("[%0t] Test %0d: Verify t0[2] (slot %0d)...", $time, test_num, SL_T0 + 2);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0_2[i];
        verify_slot(SL_T0 + 5'd2, "t0[2]");

        test_num = 10;
        $display("[%0t] Test %0d: Verify t0[3] (slot %0d)...", $time, test_num, SL_T0 + 3);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0_3[i];
        verify_slot(SL_T0 + 5'd3, "t0[3]");

        test_num = 11;
        $display("[%0t] Test %0d: Verify t0[4] (slot %0d)...", $time, test_num, SL_T0 + 4);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0_4[i];
        verify_slot(SL_T0 + 5'd4, "t0[4]");

        test_num = 12;
        $display("[%0t] Test %0d: Verify t0[5] (slot %0d)...", $time, test_num, SL_T0 + 5);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0_5[i];
        verify_slot(SL_T0 + 5'd5, "t0[5]");

        // ---- Test 13: Spot-check s1[0] (slot 0) ----
        test_num = 13;
        $display("[%0t] Test %0d: Spot-check s1_hat[0] (slot %0d)...", $time, test_num, SL_S1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_s1h_0[i];
        verify_slot(SL_S1, "s1_hat[0]");

        // ---- Test 14: Spot-check s2[0] (slot 5) ----
        test_num = 14;
        $display("[%0t] Test %0d: Spot-check s2[0] (slot %0d)...", $time, test_num, SL_S2);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_s2_0[i];
        verify_slot(SL_S2, "s2[0]");

        // ---- Test 15: Range check t1[0..5] in [0, 1023] ----
        test_num = 15;
        $display("[%0t] Test %0d: Range check t1[0..5] in [0, 1023]...", $time, test_num);
        errors = 0;
        for (i = 0; i < DIL_K; i = i + 1) begin
            for (j = 0; j < 256; j = j + 1) begin
                read_poly_b(SL_T1 + i[4:0], j[7:0]);
                if (readback > 23'd1023) begin
                    if (errors < 10)
                        $display("    RANGE t1[%0d][%0d] = %0d > 1023",
                                 i, j, readback);
                    errors = errors + 1;
                end
            end
        end
        if (errors == 0)
            $display("    PASS (%0d coefficients all in [0, 1023])", DIL_K * 256);
        else
            $display("    FAIL (%0d out-of-range)", errors);
        total_errors = total_errors + errors;

        // ---- Test 16: Range check t0[0..5] in [0, q-1] ----
        test_num = 16;
        $display("[%0t] Test %0d: Range check t0[0..5] in [0, %0d)...", $time, test_num, DIL_Q);
        errors = 0;
        for (i = 0; i < DIL_K; i = i + 1) begin
            for (j = 0; j < 256; j = j + 1) begin
                read_poly_b(SL_T0 + i[4:0], j[7:0]);
                if (readback >= DIL_Q) begin
                    if (errors < 10)
                        $display("    RANGE t0[%0d][%0d] = %0d >= %0d",
                                 i, j, readback, DIL_Q);
                    errors = errors + 1;
                end
            end
        end
        if (errors == 0)
            $display("    PASS (%0d coefficients all in range)", DIL_K * 256);
        else
            $display("    FAIL (%0d out-of-range)", errors);
        total_errors = total_errors + errors;

        // ================================================================
        // Final report
        // ================================================================
        $display("==========================================================");
        if (total_errors == 0) begin
            $display("  ALL %0d TESTS PASSED  (%0d cycles)", test_num, cycle_cnt);
        end else begin
            $display("  FAILED with %0d total errors", total_errors);
        end
        $display("==========================================================");
        $finish;
    end

    // Hard watchdog
    initial begin
        #(CLK_PERIOD * TIMEOUT * 2);
        $display("HARD TIMEOUT - simulation killed");
        $finish;
    end

endmodule
