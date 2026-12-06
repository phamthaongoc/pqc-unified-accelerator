`timescale 1ns / 1ps
// =============================================================================
// Testbench — Kyber-768 K-PKE.Encrypt end-to-end
// =============================================================================
// Kiem tra toan bo quy trinh Encrypt:
//   1. Pre-load t_hat[0..2] vao poly_ram slots 16..18 qua Port B
//   2. Pre-load msg_poly vao poly_ram slot 24 qua Port B
//   3. Nap rho (8 words) va r_seed (8 words) qua dedicated interfaces
//   4. Pulse start, doi done
//   5. Doc nguoc u[0..2] tu poly_ram slots 20..22, v tu slot 23
//   6. So sanh voi golden model (gen_encrypt_vectors.py)
//
// Cau truc: kyber_encrypt_ctrl (standalone) + unified_top (DUT)
//   - ctrl outputs drive DUT inputs
//   - DUT outputs feed back to ctrl
//   - Testbench dung Port B de pre-load va readback
// =============================================================================

module tb_kyber_encrypt;

    // ---- Tham so ----
    localparam CLK_PERIOD = 10;
    localparam TIMEOUT    = 1_000_000;  // max cycles before fail (encrypt is longer)
    localparam Q_KYB      = 3329;

    // Poly RAM slot layout (Kyber-768 Encrypt)
    localparam [4:0] SL_A    = 5'd0;    // A_hat base: slots 0..8
    localparam [4:0] SL_R    = 5'd9;    // r_hat: slots 9..11
    localparam [4:0] SL_E1   = 5'd12;   // e1: slots 12..14
    localparam [4:0] SL_E2   = 5'd15;   // e2: slot 15
    localparam [4:0] SL_T    = 5'd16;   // t_hat: slots 16..18
    localparam [4:0] SL_TMP  = 5'd19;   // scratch
    localparam [4:0] SL_U    = 5'd20;   // u: slots 20..22
    localparam [4:0] SL_V    = 5'd23;   // v: slot 23
    localparam [4:0] SL_MSG  = 5'd24;   // msg_poly: slot 24

    // ---- Clock & reset ----
    reg clk, rst_n;
    always #(CLK_PERIOD/2) clk = ~clk;

    // ---- Input load interfaces ----
    reg        rho_wr;
    reg [2:0]  rho_addr;
    reg [31:0] rho_data;
    reg        rseed_wr;
    reg [2:0]  rseed_addr;
    reg [31:0] rseed_data;

    // ---- Control ----
    reg  start;
    wire busy, done;

    // ================================================================
    // Wires: encrypt_ctrl <-> unified_top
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

    // RAM Port A from ctrl (for sampled coefficient writes)
    wire        w_ctrl_ram_a_en, w_ctrl_ram_a_we;
    wire [12:0] w_ctrl_ram_a_addr;
    wire [22:0] w_ctrl_ram_a_wdata;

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

    // ---- Port A for pre-load (muxed with ctrl) ----
    // During pre-load: testbench drives Port A directly
    // During encrypt:  ctrl drives Port A via w_ctrl_ram_a_*
    reg         preload_phase;
    reg         tb_a_en, tb_a_we;
    reg  [12:0] tb_a_addr;
    reg  [22:0] tb_a_wdata;

    wire        mux_a_en    = preload_phase ? tb_a_en    : w_ctrl_ram_a_en;
    wire        mux_a_we    = preload_phase ? tb_a_we    : w_ctrl_ram_a_we;
    wire [12:0] mux_a_addr  = preload_phase ? tb_a_addr  : w_ctrl_ram_a_addr;
    wire [22:0] mux_a_wdata = preload_phase ? tb_a_wdata : w_ctrl_ram_a_wdata;

    // ---- Port B for readback ----
    reg         tb_b_en;
    reg  [12:0] tb_b_addr;
    wire [22:0] tb_b_rdata;

    // ================================================================
    // DUT: unified_top
    // ================================================================
    unified_top dut (
        .clk                (clk),
        .rst_n              (rst_n),

        // Poly RAM Port A — muxed: preload or ctrl writes
        .pram_ext_a_en      (mux_a_en),
        .pram_ext_a_we      (mux_a_we),
        .pram_ext_a_addr    (mux_a_addr),
        .pram_ext_a_wdata   (mux_a_wdata),
        .pram_ext_a_rdata   (),

        // Poly RAM Port B — testbench readback
        .pram_ext_b_en      (tb_b_en),
        .pram_ext_b_we      (1'b0),
        .pram_ext_b_addr    (tb_b_addr),
        .pram_ext_b_wdata   (23'd0),
        .pram_ext_b_rdata   (tb_b_rdata),

        // ALU
        .alu_start          (w_alu_start),
        .alu_algo_mode      (w_alu_algo_mode),
        .alu_op             (w_alu_op),
        .alu_poly_a_id      (w_alu_poly_a_id),
        .alu_poly_b_id      (w_alu_poly_b_id),
        .alu_poly_dst_id    (w_alu_poly_dst_id),
        .alu_busy           (w_alu_busy),
        .alu_done           (w_alu_done),

        // Rounding — tie off
        .round_start        (1'b0),
        .round_mode         (3'd0),
        .round_busy         (),
        .round_done         (),
        .round_din          (23'd0),
        .round_din_valid    (1'b0),
        .round_din_next     (),
        .round_din2         (23'd0),
        .round_dout         (),
        .round_dout_valid   (),
        .round_r0_phase     (),
        .round_coeff_idx    (),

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
    // Controller: kyber_encrypt_ctrl
    // ================================================================
    kyber_encrypt_ctrl ctrl (
        .clk                (clk),
        .rst_n              (rst_n),
        .start              (start),
        .busy               (busy),
        .done               (done),
        // rho load
        .rho_wr             (rho_wr),
        .rho_addr           (rho_addr),
        .rho_data           (rho_data),
        // r_seed load
        .rseed_wr           (rseed_wr),
        .rseed_addr         (rseed_addr),
        .rseed_data         (rseed_data),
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
        // Feedback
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
        .alu_done           (w_alu_done)
    );

    // ================================================================
    // Golden vectors
    // ================================================================
    reg [31:0] rho_words    [0:7];
    reg [31:0] rseed_words  [0:7];
    reg [22:0] golden_t0    [0:255];
    reg [22:0] golden_t1    [0:255];
    reg [22:0] golden_t2    [0:255];
    reg [22:0] golden_msg   [0:255];
    reg [22:0] golden_u0    [0:255];
    reg [22:0] golden_u1    [0:255];
    reg [22:0] golden_u2    [0:255];
    reg [22:0] golden_v     [0:255];
    // Working buffer for verification
    reg [22:0] expected     [0:255];

    // ================================================================
    // Test infrastructure
    // ================================================================
    integer cycle_cnt;
    integer errors;
    integer total_errors;
    integer i;
    reg [22:0] readback;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_cnt <= 0;
        else        cycle_cnt <= cycle_cnt + 1;
    end

    // ================================================================
    // Task: write one coefficient to poly_ram via Port A (preload)
    // ================================================================
    task write_poly_a;
        input [4:0]  slot;
        input [7:0]  idx;
        input [22:0] data;
        begin
            @(posedge clk);
            tb_a_en    <= 1'b1;
            tb_a_we    <= 1'b1;
            tb_a_addr  <= {slot, idx};
            tb_a_wdata <= data;
            @(posedge clk);
            tb_a_en    <= 1'b0;
            tb_a_we    <= 1'b0;
        end
    endtask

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
            readback = tb_b_rdata;
            tb_b_en <= 1'b0;
        end
    endtask

    // ================================================================
    // Task: verify one polynomial slot against 'expected' buffer
    // ================================================================
    task verify_slot;
        input [4:0]   slot;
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
    // Task: pre-load one polynomial from register array to poly_ram
    // ================================================================
    task preload_poly;
        input [4:0] slot;
        integer pi;
        begin
            for (pi = 0; pi < 256; pi = pi + 1) begin
                write_poly_a(slot, pi[7:0], expected[pi]);
            end
        end
    endtask

    // ================================================================
    // Main test sequence
    // ================================================================
    initial begin
        $dumpfile("tb_kyber_encrypt.vcd");
        $dumpvars(0, tb_kyber_encrypt);

        // Load golden vectors
        $readmemh(`RHO_DIR,       rho_words);
        $readmemh(`RSEED_DIR,     rseed_words);
        $readmemh(`T0_DIR,        golden_t0);
        $readmemh(`T1_DIR,        golden_t1);
        $readmemh(`T2_DIR,        golden_t2);
        $readmemh(`MSG_DIR,       golden_msg);
        $readmemh(`EXPECT_U0_DIR, golden_u0);
        $readmemh(`EXPECT_U1_DIR, golden_u1);
        $readmemh(`EXPECT_U2_DIR, golden_u2);
        $readmemh(`EXPECT_V_DIR,  golden_v);

        // Init
        clk           = 0;
        rst_n         = 0;
        start         = 0;
        rho_wr        = 0;
        rho_addr      = 0;
        rho_data      = 0;
        rseed_wr      = 0;
        rseed_addr    = 0;
        rseed_data    = 0;
        tb_a_en       = 0;
        tb_a_we       = 0;
        tb_a_addr     = 0;
        tb_a_wdata    = 0;
        tb_b_en       = 0;
        tb_b_addr     = 0;
        total_errors  = 0;
        preload_phase = 1'b1;  // start in preload mode

        // Reset
        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);

        $display("==========================================================");
        $display("  Kyber-768 K-PKE.Encrypt end-to-end testbench");
        $display("==========================================================");

        // ---- Phase 0a: Pre-load t_hat[0..2] into poly_ram slots 16..18 ----
        $display("[%0t] Pre-loading t_hat[0..2] into poly_ram...", $time);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t0[i];
        preload_poly(SL_T + 5'd0);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t1[i];
        preload_poly(SL_T + 5'd1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_t2[i];
        preload_poly(SL_T + 5'd2);

        // ---- Phase 0b: Pre-load msg_poly into poly_ram slot 24 ----
        $display("[%0t] Pre-loading msg_poly into poly_ram...", $time);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_msg[i];
        preload_poly(SL_MSG);

        // Switch to ctrl-driven mode
        preload_phase <= 1'b0;
        repeat (3) @(posedge clk);

        // ---- Phase 0c: Load rho (8 words) ----
        $display("[%0t] Loading rho (8 words)...", $time);
        for (i = 0; i < 8; i = i + 1) begin
            @(posedge clk);
            rho_wr   <= 1'b1;
            rho_addr <= i[2:0];
            rho_data <= rho_words[i];
        end
        @(posedge clk);
        rho_wr <= 1'b0;

        // ---- Phase 0d: Load r_seed (8 words) ----
        $display("[%0t] Loading r_seed (8 words)...", $time);
        for (i = 0; i < 8; i = i + 1) begin
            @(posedge clk);
            rseed_wr   <= 1'b1;
            rseed_addr <= i[2:0];
            rseed_data <= rseed_words[i];
        end
        @(posedge clk);
        rseed_wr <= 1'b0;

        repeat (2) @(posedge clk);

        // ---- Start Encrypt ----
        $display("[%0t] Starting Encrypt...", $time);
        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        // ---- Wait for done or timeout ----
        fork
            begin : wait_done
                @(posedge done);
                $display("[%0t] Encrypt DONE in %0d cycles", $time, cycle_cnt);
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
            $display("FAIL — Encrypt did not complete within %0d cycles", TIMEOUT);
            $finish;
        end

        repeat (5) @(posedge clk);

        // ================================================================
        // Verify results by reading back from poly_ram Port B
        // ================================================================

        // ---- Test 1: u[0] (slot 20) ----
        $display("[%0t] Test 1: Verify u[0] (slot %0d)...", $time, SL_U);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_u0[i];
        verify_slot(SL_U + 5'd0);

        // ---- Test 2: u[1] (slot 21) ----
        $display("[%0t] Test 2: Verify u[1] (slot %0d)...", $time, SL_U + 1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_u1[i];
        verify_slot(SL_U + 5'd1);

        // ---- Test 3: u[2] (slot 22) ----
        $display("[%0t] Test 3: Verify u[2] (slot %0d)...", $time, SL_U + 2);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_u2[i];
        verify_slot(SL_U + 5'd2);

        // ---- Test 4: v (slot 23) ----
        $display("[%0t] Test 4: Verify v (slot %0d)...", $time, SL_V);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_v[i];
        verify_slot(SL_V);

        // ---- Test 5: Range check u[0..2] in [0, q) ----
        $display("[%0t] Test 5: Range check u[0..2] in [0, %0d)...", $time, Q_KYB);
        errors = 0;
        begin : range_u
            integer ri, rj;
            for (ri = 0; ri < 3; ri = ri + 1) begin
                for (rj = 0; rj < 256; rj = rj + 1) begin
                    read_poly_b(SL_U + ri[4:0], rj[7:0]);
                    if (readback >= Q_KYB) begin
                        if (errors < 10)
                            $display("    RANGE u[%0d][%0d] = %0d >= %0d",
                                     ri, rj, readback, Q_KYB);
                        errors = errors + 1;
                    end
                end
            end
        end
        if (errors == 0)
            $display("    PASS (768 coefficients all in range)");
        else
            $display("    FAIL (%0d out-of-range)", errors);
        total_errors = total_errors + errors;

        // ---- Test 6: Range check v in [0, q) ----
        $display("[%0t] Test 6: Range check v in [0, %0d)...", $time, Q_KYB);
        errors = 0;
        begin : range_v
            integer rk;
            for (rk = 0; rk < 256; rk = rk + 1) begin
                read_poly_b(SL_V, rk[7:0]);
                if (readback >= Q_KYB) begin
                    if (errors < 10)
                        $display("    RANGE v[%0d] = %0d >= %0d",
                                 rk, readback, Q_KYB);
                    errors = errors + 1;
                end
            end
        end
        if (errors == 0)
            $display("    PASS (256 coefficients all in range)");
        else
            $display("    FAIL (%0d out-of-range)", errors);
        total_errors = total_errors + errors;

        // ================================================================
        // Final report
        // ================================================================
        $display("==========================================================");
        if (total_errors == 0) begin
            $display("  ALL 6 TESTS PASSED  (%0d cycles)", cycle_cnt);
        end else begin
            $display("  FAILED with %0d total errors", total_errors);
        end
        $display("==========================================================");
        $finish;
    end

    // Hard watchdog
    initial begin
        #(CLK_PERIOD * TIMEOUT * 3);
        $display("HARD TIMEOUT — simulation killed");
        $finish;
    end

endmodule
