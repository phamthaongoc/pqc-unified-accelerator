`timescale 1ns / 1ps
// =============================================================================
// Testbench — Kyber-768 K-PKE.Decrypt end-to-end
// =============================================================================
// Kiem tra toan bo quy trinh Decrypt:
//   1. Pre-load s_hat[0..2] vao poly_ram slots 0..2 qua Port B
//   2. Pre-load u[0..2] vao poly_ram slots 3..5 qua Port B
//   3. Pre-load v vao poly_ram slot 6 qua Port B
//   4. Pulse start, doi done
//   5. Doc nguoc w tu slot 7, m_poly tu slot 9
//   6. So sanh voi golden model (gen_decrypt_vectors.py)
//
// Cau truc: kyber_decrypt_ctrl (standalone) + unified_top (DUT)
//   - ctrl outputs drive DUT inputs
//   - DUT outputs feed back to ctrl
//   - Testbench dung Port B de pre-load va readback
// =============================================================================

module tb_kyber_decrypt;

    // ---- Tham so ----
    localparam CLK_PERIOD = 10;
    localparam TIMEOUT    = 500_000;   // max cycles before fail
    localparam Q_KYB      = 3329;

    // Poly RAM slot layout (Kyber-768 Decrypt)
    localparam [4:0] SL_S    = 5'd0;    // s_hat: slots 0..2
    localparam [4:0] SL_U    = 5'd3;    // u: slots 3..5 (NTT'd in place)
    localparam [4:0] SL_V    = 5'd6;    // v: slot 6
    localparam [4:0] SL_W    = 5'd7;    // w: slot 7
    localparam [4:0] SL_TMP  = 5'd8;    // temp: slot 8
    localparam [4:0] SL_M    = 5'd9;    // m_poly: slot 9

    // ---- Clock & reset ----
    reg clk, rst_n;
    always #(CLK_PERIOD/2) clk = ~clk;

    // ---- Control ----
    reg  start;
    wire busy, done;

    // ================================================================
    // Wires: decrypt_ctrl <-> unified_top
    // ================================================================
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

    // ---- Port A for pre-load (muxed: TB during preload, ctrl never uses it) ----
    reg         preload_phase;
    reg         tb_a_en, tb_a_we;
    reg  [12:0] tb_a_addr;
    reg  [22:0] tb_a_wdata;

    // Decrypt ctrl does not write directly to poly_ram Port A
    // (no sampling), so during run phase we just tie off
    wire        mux_a_en    = preload_phase ? tb_a_en    : 1'b0;
    wire        mux_a_we    = preload_phase ? tb_a_we    : 1'b0;
    wire [12:0] mux_a_addr  = preload_phase ? tb_a_addr  : 13'd0;
    wire [22:0] mux_a_wdata = preload_phase ? tb_a_wdata : 23'd0;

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

        // Poly RAM Port A — TB preload only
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

        // Keccak — tie off (Decrypt does not use Keccak)
        .keccak_func        (2'b00),
        .keccak_start       (1'b0),
        .keccak_busy        (),
        .keccak_din         (32'd0),
        .keccak_din_valid   (1'b0),
        .keccak_din_ready   (),
        .keccak_din_last    (1'b0),
        .keccak_din_num     (2'b00),
        .keccak_dout        (),
        .keccak_dout_valid  (),
        .keccak_dout_next   (1'b0),

        // Sampling — tie off
        .sample_mode        (2'b00),
        .sample_start       (1'b0),
        .sample_eta_sel     (1'b0),
        .sample_busy        (),
        .sample_done        (),
        .sample_din         (32'd0),
        .sample_din_valid   (1'b0),
        .sample_din_next    (),
        .sample_coeff       (),
        .sample_coeff_valid (),
        .sample_coeff_idx   (),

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
    // Controller: kyber_decrypt_ctrl
    // ================================================================
    kyber_decrypt_ctrl ctrl (
        .clk                (clk),
        .rst_n              (rst_n),
        .start              (start),
        .busy               (busy),
        .done               (done),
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
        .brg_busy           (w_brg_busy),
        .brg_done           (w_brg_done),
        .ntt_done           (w_ntt_done),
        .alu_busy           (w_alu_busy),
        .alu_done           (w_alu_done)
    );

    // ================================================================
    // Golden vectors
    // ================================================================
    reg [22:0] golden_s0   [0:255];
    reg [22:0] golden_s1   [0:255];
    reg [22:0] golden_s2   [0:255];
    reg [22:0] golden_u0   [0:255];
    reg [22:0] golden_u1   [0:255];
    reg [22:0] golden_u2   [0:255];
    reg [22:0] golden_v    [0:255];
    reg [22:0] golden_w    [0:255];
    reg [22:0] golden_m    [0:255];
    // Working buffer for verification
    reg [22:0] expected    [0:255];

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
    // Task: pre-load one polynomial from 'expected' array to poly_ram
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
        $dumpfile("tb_kyber_decrypt.vcd");
        $dumpvars(0, tb_kyber_decrypt);

        // ---- Init ----
        clk   = 0;
        rst_n = 0;
        start = 0;
        preload_phase = 1'b1;
        tb_a_en = 0; tb_a_we = 0; tb_a_addr = 0; tb_a_wdata = 0;
        tb_b_en = 0; tb_b_addr = 0;
        total_errors = 0;

        // ---- Load golden vectors ----
        $readmemh(`S0_DIR,  golden_s0);
        $readmemh(`S1_DIR,  golden_s1);
        $readmemh(`S2_DIR,  golden_s2);
        $readmemh(`U0_DIR,  golden_u0);
        $readmemh(`U1_DIR,  golden_u1);
        $readmemh(`U2_DIR,  golden_u2);
        $readmemh(`V_DIR,   golden_v);
        $readmemh(`W_DIR,   golden_w);
        $readmemh(`M_DIR,   golden_m);

        $display("==========================================================");
        $display("  Kyber-768 K-PKE.Decrypt end-to-end testbench");
        $display("==========================================================");

        // ---- Reset ----
        #(CLK_PERIOD * 5);
        rst_n = 1;
        #(CLK_PERIOD * 2);

        // ---- Phase 0: Pre-load data into poly_ram ----
        // Pre-load s_hat[0..2] into slots 0..2
        $display("[%0t] Pre-loading s_hat[0..2] into poly_ram...", $time);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_s0[i];
        preload_poly(SL_S + 5'd0);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_s1[i];
        preload_poly(SL_S + 5'd1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_s2[i];
        preload_poly(SL_S + 5'd2);

        // Pre-load u[0..2] into slots 3..5
        $display("[%0t] Pre-loading u[0..2] into poly_ram...", $time);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_u0[i];
        preload_poly(SL_U + 5'd0);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_u1[i];
        preload_poly(SL_U + 5'd1);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_u2[i];
        preload_poly(SL_U + 5'd2);

        // Pre-load v into slot 6
        $display("[%0t] Pre-loading v into poly_ram...", $time);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_v[i];
        preload_poly(SL_V);

        // ---- Phase 1: Run Decrypt ----
        preload_phase = 1'b0;
        $display("[%0t] Starting Decrypt...", $time);
        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        // Wait for done or timeout
        fork
            begin
                @(posedge done);
            end
            begin
                repeat(TIMEOUT) @(posedge clk);
                $display("TIMEOUT! Decrypt did not complete in %0d cycles", TIMEOUT);
                $finish;
            end
        join_any
        disable fork;

        $display("[%0t] Decrypt DONE in %0d cycles", $time, cycle_cnt);
        #(CLK_PERIOD * 5);

        // ---- Phase 2: Verify outputs ----

        // ---- Test 1: w (slot 7) ----
        $display("[%0t] Test 1: Verify w (slot %0d)...", $time, SL_W);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_w[i];
        verify_slot(SL_W);

        // ---- Test 2: m_poly (slot 9) ----
        $display("[%0t] Test 2: Verify m_poly (slot %0d)...", $time, SL_M);
        for (i = 0; i < 256; i = i + 1) expected[i] = golden_m[i];
        verify_slot(SL_M);

        // ---- Test 3: Range check w in [0, 3329) ----
        $display("[%0t] Test 3: Range check w in [0, %0d)...", $time, Q_KYB);
        errors = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_poly_b(SL_W, i[7:0]);
            if (readback >= Q_KYB) begin
                if (errors < 5)
                    $display("    OUT OF RANGE w[%0d] = %0d", i, readback);
                errors = errors + 1;
            end
        end
        if (errors == 0)
            $display("    PASS (256 coefficients all in range)");
        else
            $display("    FAIL (%0d out of range)", errors);
        total_errors = total_errors + errors;

        // ---- Test 4: Range check m_poly in [0, 3329) ----
        $display("[%0t] Test 4: Range check m_poly in [0, %0d)...", $time, Q_KYB);
        errors = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_poly_b(SL_M, i[7:0]);
            if (readback >= Q_KYB) begin
                if (errors < 5)
                    $display("    OUT OF RANGE m_poly[%0d] = %0d", i, readback);
                errors = errors + 1;
            end
        end
        if (errors == 0)
            $display("    PASS (256 coefficients all in range)");
        else
            $display("    FAIL (%0d out of range)", errors);
        total_errors = total_errors + errors;

        // ---- Test 5: Verify round-trip message recovery ----
        // Compress m_poly with d=1: bit = round(2*x/q) mod 2
        // = ((x*2 + q/2) / q) & 1
        $display("[%0t] Test 5: Message round-trip (compress d=1)...", $time);
        begin
            reg [31:0] recovered_msg [0:7];
            reg [31:0] original_msg  [0:7];
            integer    bi, wi2;
            reg        bit_val;

            $readmemh(`MSG_DIR, original_msg);
            for (wi2 = 0; wi2 < 8; wi2 = wi2 + 1) recovered_msg[wi2] = 32'd0;

            errors = 0;
            for (bi = 0; bi < 256; bi = bi + 1) begin
                read_poly_b(SL_M, bi[7:0]);
                // Compress_1(x) = round(2*x/q) mod 2
                bit_val = (((readback * 2) + (Q_KYB / 2)) / Q_KYB) & 1;
                recovered_msg[bi / 32] = recovered_msg[bi / 32] | (bit_val << (bi % 32));
            end

            for (wi2 = 0; wi2 < 8; wi2 = wi2 + 1) begin
                if (recovered_msg[wi2] !== original_msg[wi2]) begin
                    if (errors < 4)
                        $display("    MSG MISMATCH word %0d: got %08h, exp %08h",
                                 wi2, recovered_msg[wi2], original_msg[wi2]);
                    errors = errors + 1;
                end
            end
            if (errors == 0)
                $display("    PASS (32-byte message recovered correctly)");
            else
                $display("    FAIL (%0d word mismatches)", errors);
            total_errors = total_errors + errors;
        end

        // ---- Summary ----
        $display("==========================================================");
        if (total_errors == 0)
            $display("  ALL 5 TESTS PASSED  (%0d cycles)", cycle_cnt);
        else
            $display("  FAILED with %0d total errors", total_errors);
        $display("==========================================================");
        $finish;
    end

endmodule
