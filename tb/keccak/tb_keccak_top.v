// =============================================================================
// Testbench for keccak_top — SHAKE/SHA3 absorb-squeeze controller
// =============================================================================
// Runs 8 test cases loaded from hex files.
// Uses negedge-sampling handshake to avoid NBA timing issues.
// =============================================================================

`timescale 1ns / 1ps

module tb_keccak_top;

    reg         clk, rst_n;
    reg  [1:0]  func_sel;
    reg         start;
    wire        busy;
    reg  [31:0] din;
    reg         din_valid, din_last;
    reg  [1:0]  din_num;
    wire        din_ready;
    wire [31:0] dout;
    wire        dout_valid;
    reg         dout_next;

    // DUT
    keccak_top u_dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .func_sel  (func_sel),
        .start     (start),
        .busy      (busy),
        .din       (din),
        .din_valid (din_valid),
        .din_ready (din_ready),
        .din_last  (din_last),
        .din_num   (din_num),
        .dout      (dout),
        .dout_valid(dout_valid),
        .dout_next (dout_next)
    );

    // Clock: 10 ns period
    initial clk = 0;
    always #5 clk = ~clk;

    // Memory for test data
    reg [31:0] in_data  [0:255];
    reg [31:0] out_ref  [0:255];
    reg [31:0] meta     [0:4];

    integer pass_count, fail_count, total_tests;
    integer i, num_in, num_out, din_num_val, fn;
    integer wait_cycles;
    reg [31:0] got_word;
    reg test_fail;

    // =========================================================================
    // Task: run one test case
    // =========================================================================
    task run_test;
        input [255:0] test_name;
        input [255:0] in_file;
        input [255:0] out_file;
        input [255:0] meta_file;
        begin
            // Load files
            $readmemh(in_file,   in_data);
            $readmemh(out_file,  out_ref);
            $readmemh(meta_file, meta);

            fn         = meta[0];
            num_in     = meta[2];
            num_out    = meta[3];
            din_num_val = meta[4];
            test_fail  = 0;

            $display("");
            $display("=== %0s ===", test_name);
            $display("  func_sel=%0d, in_words=%0d, out_words=%0d, din_num=%0d",
                     fn, num_in, num_out, din_num_val);

            // Reset signals
            func_sel  = fn[1:0];
            din_valid = 0;
            din_last  = 0;
            dout_next = 0;
            din       = 0;
            din_num   = 0;

            // Start pulse
            @(posedge clk);
            start = 1;
            @(posedge clk);
            start = 0;

            // === Absorb phase ===
            // Handshake: set data at negedge, DUT samples at posedge.
            // Deassert after negedge so the last word isn't raced.
            for (i = 0; i < num_in; i = i + 1) begin
                // Wait until DUT is ready (sample at negedge for stability)
                wait_cycles = 0;
                @(negedge clk);
                while (!din_ready) begin
                    @(negedge clk);
                    wait_cycles = wait_cycles + 1;
                    if (wait_cycles > 10000) begin
                        $display("  ERROR: din_ready timeout at word %0d", i);
                        $finish;
                    end
                end

                // Present data between negedge and next posedge
                din       = in_data[i];
                din_valid = 1;
                din_last  = (i == num_in - 1) ? 1 : 0;
                din_num   = (i == num_in - 1) ? din_num_val[1:0] : 2'd0;

                // Transfer happens at the upcoming posedge
                @(posedge clk);
            end

            // Deassert at negedge — DUT has already sampled at posedge
            @(negedge clk);
            din_valid = 0;
            din_last  = 0;

            // === Wait for squeeze ready ===
            wait_cycles = 0;
            @(negedge clk);
            while (!dout_valid) begin
                @(negedge clk);
                wait_cycles = wait_cycles + 1;
                if (wait_cycles > 10000) begin
                    $display("  ERROR: dout_valid timeout");
                    $finish;
                end
            end
            $display("  Squeeze ready after ~%0d extra cycles", wait_cycles);

            // === Squeeze phase ===
            for (i = 0; i < num_out; i = i + 1) begin
                // Wait for dout_valid (may drop during squeeze permutations)
                wait_cycles = 0;
                @(negedge clk);
                while (!dout_valid) begin
                    @(negedge clk);
                    wait_cycles = wait_cycles + 1;
                    if (wait_cycles > 10000) begin
                        $display("  ERROR: dout_valid timeout at squeeze word %0d", i);
                        $finish;
                    end
                end

                // Sample output at negedge (stable)
                got_word = dout;

                if (got_word !== out_ref[i]) begin
                    $display("  FAIL word[%0d]: got=%08h exp=%08h", i, got_word, out_ref[i]);
                    test_fail = 1;
                end

                // Advance: assert dout_next at negedge, DUT samples at posedge
                dout_next = 1;
                @(posedge clk);
                // Deassert at negedge to avoid race on next iteration
                @(negedge clk);
                dout_next = 0;
            end

            if (!test_fail) begin
                $display("  PASS: all %0d output words match", num_out);
                pass_count = pass_count + 1;
            end else begin
                $display("  FAILED");
                fail_count = fail_count + 1;
            end

            // Let DUT settle
            @(posedge clk);
            @(posedge clk);
        end
    endtask

    // =========================================================================
    // Main test sequence
    // =========================================================================
    initial begin
        $dumpfile("tb_keccak_top.vcd");
        $dumpvars(0, tb_keccak_top);

        pass_count  = 0;
        fail_count  = 0;
        total_tests = 8;

        // Reset
        rst_n     = 0;
        start     = 0;
        din_valid = 0;
        din_last  = 0;
        dout_next = 0;
        din       = 0;
        func_sel  = 0;
        din_num   = 0;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (2) @(posedge clk);

        run_test("T1: SHAKE-128 32B",
                 "t1_shake128_in.hex", "t1_shake128_out.hex", "t1_shake128_meta.hex");

        run_test("T2: SHAKE-256 32B",
                 "t2_shake256_in.hex", "t2_shake256_out.hex", "t2_shake256_meta.hex");

        run_test("T3: SHA3-256 32B",
                 "t3_sha3_256_in.hex", "t3_sha3_256_out.hex", "t3_sha3_256_meta.hex");

        run_test("T4: SHA3-512 32B",
                 "t4_sha3_512_in.hex", "t4_sha3_512_out.hex", "t4_sha3_512_meta.hex");

        run_test("T5: SHAKE-128 multi-block 200B",
                 "t5_shake128_multi_in.hex", "t5_shake128_multi_out.hex", "t5_shake128_multi_meta.hex");

        run_test("T6: SHAKE-256 short 3B",
                 "t6_shake256_short_in.hex", "t6_shake256_short_out.hex", "t6_shake256_short_meta.hex");

        run_test("T7: SHAKE-128 exact rate 168B",
                 "t7_shake128_exact_in.hex", "t7_shake128_exact_out.hex", "t7_shake128_exact_meta.hex");

        run_test("T8: SHA3-256 1B",
                 "t8_sha3_256_1byte_in.hex", "t8_sha3_256_1byte_out.hex", "t8_sha3_256_1byte_meta.hex");

        $display("");
        $display("========================================");
        $display("  Results: %0d / %0d tests passed", pass_count, total_tests);
        $display("========================================");

        if (pass_count == total_tests)
            $display("ALL TESTS PASSED");
        else
            $display("SOME TESTS FAILED");

        $finish;
    end

    // Timeout
    initial begin
        #5000000;
        $display("ERROR: Global timeout");
        $finish;
    end

endmodule
