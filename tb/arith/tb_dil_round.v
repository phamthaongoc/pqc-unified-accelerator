`timescale 1ns / 1ps
// =============================================================================
// Testbench for dil_round — all 8 Dilithium rounding modes
// =============================================================================
module tb_dil_round;
    reg         clk, rst_n;
    reg         start;
    reg  [2:0]  mode;
    wire        busy, done;

    reg  [22:0] din;
    reg         din_valid;
    wire        din_next;
    reg  [22:0] din2;

    wire [22:0] dout;
    wire        dout_valid;
    wire        r0_phase;
    wire [7:0]  coeff_idx;

    dil_round uut (
        .clk(clk), .rst_n(rst_n),
        .start(start), .mode(mode),
        .busy(busy), .done(done),
        .din(din), .din_valid(din_valid), .din_next(din_next),
        .din2(din2),
        .dout(dout), .dout_valid(dout_valid),
        .r0_phase(r0_phase), .coeff_idx(coeff_idx)
    );

    always #5 clk = ~clk;

    reg [22:0] vec_in   [0:255];
    reg [22:0] vec_in2  [0:255];
    reg [22:0] vec_r1   [0:255];
    reg [22:0] vec_r0   [0:255];
    reg [22:0] vec_exp  [0:255];

    integer i, out_idx, errors, pass_cnt, fail_cnt;

    // -------------------------------------------------------------------------
    // Task: test a two-output mode (Power2Round, Decompose)
    // Outputs r1 first, then r0, alternating per coefficient
    // -------------------------------------------------------------------------
    task test_pair_mode;
        input [2:0]  tmode;
        input [8*24-1:0] label;
        input [8*48-1:0] r1_file;
        input [8*48-1:0] r0_file;
        reg [22:0] got_r1, got_r0;
        integer j, err;
        begin
            $readmemh(r1_file, vec_r1);
            $readmemh(r0_file, vec_r0);
            err = 0;

            @(posedge clk); #1;
            mode  = tmode;
            start = 1;
            @(posedge clk); #1;
            start = 0;

            for (j = 0; j < 256; j = j + 1) begin
                // Present input
                @(posedge clk); #1;
                din       = vec_in[j];
                din_valid = 1;
                din2      = 23'd0;

                // Wait for din_next handshake
                @(posedge clk); #1;
                while (!din_next) begin @(posedge clk); #1; end
                din_valid = 0;

                // Capture r1 output (first of pair)
                // dout_valid is set same cycle as din_next
                while (!dout_valid) begin @(posedge clk); #1; end
                got_r1 = dout;

                // Advance to next cycle for r0 (S_PAIR output)
                @(posedge clk); #1;
                while (!dout_valid) begin @(posedge clk); #1; end
                got_r0 = dout;

                if (got_r1 !== vec_r1[j]) begin
                    if (err < 5)
                        $display("  MISMATCH %0s r1[%0d]: got %h exp %h", label, j, got_r1, vec_r1[j]);
                    err = err + 1;
                end
                if (got_r0 !== vec_r0[j]) begin
                    if (err < 5)
                        $display("  MISMATCH %0s r0[%0d]: got %h exp %h", label, j, got_r0, vec_r0[j]);
                    err = err + 1;
                end
            end

            wait(done);
            @(posedge clk); #1;

            if (err == 0) begin
                $display("  PASS  %0s", label);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  FAIL  %0s: %0d errors", label, err);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // -------------------------------------------------------------------------
    // Task: test a single-output mode (HighBits, LowBits, MakeHint, UseHint)
    // -------------------------------------------------------------------------
    task test_single_mode;
        input [2:0]  tmode;
        input [8*24-1:0] label;
        input [8*48-1:0] exp_file;
        input        use_in2;    // 1 = provide din2 from vec_in2
        reg [22:0] got;
        integer j, err;
        begin
            $readmemh(exp_file, vec_exp);
            err = 0;

            @(posedge clk); #1;
            mode  = tmode;
            start = 1;
            @(posedge clk); #1;
            start = 0;

            for (j = 0; j < 256; j = j + 1) begin
                @(posedge clk); #1;
                din       = vec_in[j];
                din_valid = 1;
                din2      = use_in2 ? vec_in2[j] : 23'd0;

                @(posedge clk); #1;
                while (!din_next) begin @(posedge clk); #1; end
                din_valid = 0;

                while (!dout_valid) begin @(posedge clk); #1; end
                got = dout;

                if (got !== vec_exp[j]) begin
                    if (err < 5)
                        $display("  MISMATCH %0s [%0d]: got %h exp %h (in=%h in2=%h)",
                                 label, j, got, vec_exp[j], vec_in[j], vec_in2[j]);
                    err = err + 1;
                end
            end

            wait(done);
            @(posedge clk); #1;

            if (err == 0) begin
                $display("  PASS  %0s", label);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  FAIL  %0s: %0d errors", label, err);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // =========================================================================
    initial begin
        clk = 0; rst_n = 0; start = 0; mode = 0;
        din = 0; din_valid = 0; din2 = 0;
        pass_cnt = 0; fail_cnt = 0;

        #20 rst_n = 1;
        #10;

        $display("=== Dilithium Rounding Tests ===");

        // Load common input coefficients
        $readmemh("tb/arith/vectors/round_input.hex", vec_in);

        // ---- Test 1: Power2Round (mode 0) ----
        test_pair_mode(3'd0, "Power2Round",
            "tb/arith/vectors/round_p2r_r1.hex",
            "tb/arith/vectors/round_p2r_r0.hex");

        // ---- Test 2: Decompose_32 (mode 1) ----
        test_pair_mode(3'd1, "Decompose_32",
            "tb/arith/vectors/round_d32_r1.hex",
            "tb/arith/vectors/round_d32_r0.hex");

        // ---- Test 3: Decompose_88 (mode 2) ----
        test_pair_mode(3'd2, "Decompose_88",
            "tb/arith/vectors/round_d88_r1.hex",
            "tb/arith/vectors/round_d88_r0.hex");

        // ---- Test 4: HighBits_32 (mode 3) ----
        test_single_mode(3'd3, "HighBits_32",
            "tb/arith/vectors/round_high32.hex", 0);

        // ---- Test 5: LowBits_32 (mode 4) ----
        test_single_mode(3'd4, "LowBits_32",
            "tb/arith/vectors/round_low32.hex", 0);

        // ---- Test 6: MakeHint_32 (mode 5) ----
        // RTL interface: din=r0, din2=r1 (from decompose)
        // We reuse Decompose_32 outputs as inputs
        $readmemh("tb/arith/vectors/round_d32_r0.hex", vec_in);
        $readmemh("tb/arith/vectors/round_d32_r1.hex", vec_in2);
        test_single_mode(3'd5, "MakeHint_32",
            "tb/arith/vectors/round_mh_exp32.hex", 1);

        // ---- Test 7: UseHint_32 (mode 6) ----
        // RTL interface: din=coefficient (decomposed internally), din2=hint
        $readmemh("tb/arith/vectors/round_input.hex", vec_in);
        $readmemh("tb/arith/vectors/round_uh_hint.hex", vec_in2);
        test_single_mode(3'd6, "UseHint_32",
            "tb/arith/vectors/round_uh32_out.hex", 1);

        // ---- Test 8: UseHint_88 (mode 7) ----
        // Same inputs, different alpha
        test_single_mode(3'd7, "UseHint_88",
            "tb/arith/vectors/round_uh88_out.hex", 1);

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", pass_cnt, fail_cnt);
        if (fail_cnt == 0) $display("*** ALL TESTS PASSED ***");
        $finish;
    end

    // Timeout
    initial begin
        #50000000;
        $display("TIMEOUT");
        $finish;
    end
endmodule
