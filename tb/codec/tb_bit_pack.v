`timescale 1ns / 1ps
// ============================================================================
// Testbench — bit_pack (variable-width coefficients → 32-bit word stream)
// ============================================================================
module tb_bit_pack;

    reg         clk, rst_n;
    reg         start;
    reg  [4:0]  bit_width;
    reg  [8:0]  num_coeffs;
    wire        busy, done;
    reg  [22:0] coeff_in;
    reg         coeff_valid;
    wire        coeff_next;
    wire [31:0] word_out;
    wire        word_valid;

    bit_pack uut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
        .bit_width  (bit_width),
        .num_coeffs (num_coeffs),
        .busy       (busy),
        .done       (done),
        .coeff_in   (coeff_in),
        .coeff_valid(coeff_valid),
        .coeff_next (coeff_next),
        .word_out   (word_out),
        .word_valid (word_valid)
    );

    always #5 clk = ~clk;

    /* ---------- storage ---------- */
    reg [22:0] vec_coeffs [0:255];
    reg [31:0] vec_words  [0:511];   // max words for 20-bit × 256 = 160
    integer    num_words;

    integer errors, total_pass, total_fail;
    integer coeff_idx, word_idx;

    /* ---------- feeder: provide coefficients on request ---------- */
    reg suppress;
    always @(posedge clk) begin
        if (!rst_n) begin
            coeff_valid <= 1'b0;
            coeff_in    <= 23'd0;
            suppress    <= 1'b0;
            coeff_idx    = 0;
        end else if (busy && !done) begin
            if (coeff_next) begin
                suppress    <= 1'b1;
                coeff_valid <= 1'b0;
            end else if (suppress) begin
                suppress    <= 1'b0;
                if (coeff_idx < 256) begin
                    coeff_valid <= 1'b1;
                    coeff_in    <= vec_coeffs[coeff_idx];
                    coeff_idx    = coeff_idx + 1;
                end
            end else if (!coeff_valid && coeff_idx < 256) begin
                coeff_valid <= 1'b1;
                coeff_in    <= vec_coeffs[coeff_idx];
                coeff_idx    = coeff_idx + 1;
            end
        end else begin
            coeff_valid <= 1'b0;
        end
    end

    /* ---------- word checker ---------- */
    always @(posedge clk) begin
        if (word_valid) begin
            if (word_idx < num_words) begin
                if (word_out !== vec_words[word_idx]) begin
                    $display("  MISMATCH word[%0d]: got=%08h exp=%08h",
                             word_idx, word_out, vec_words[word_idx]);
                    errors = errors + 1;
                end
            end else begin
                $display("  EXTRA word[%0d]: got=%08h (unexpected)", word_idx, word_out);
                errors = errors + 1;
            end
            word_idx = word_idx + 1;
        end
    end

    /* ---------- run one test ---------- */
    task run_test(
        input [4:0]      t_bw,
        input [8:0]      t_nc,
        input integer    t_nw,
        input [80*8-1:0] coeff_file,
        input [80*8-1:0] word_file,
        input [16*8-1:0] label
    );
    begin
        $readmemh(coeff_file, vec_coeffs);
        $readmemh(word_file,  vec_words);
        bit_width  = t_bw;
        num_coeffs = t_nc;
        num_words  = t_nw;
        errors     = 0;
        coeff_idx  = 0;
        word_idx   = 0;

        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        wait (done);

        @(posedge clk);
        @(posedge clk);

        // Check word count
        if (word_idx != t_nw && errors == 0) begin
            $display("  WORD COUNT mismatch: got %0d, exp %0d", word_idx, t_nw);
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("  PASS  %0s (bw=%0d, %0d coeffs -> %0d words)",
                     label, t_bw, t_nc, t_nw);
            total_pass = total_pass + 1;
        end else begin
            $display("  FAIL  %0s — %0d errors", label, errors);
            total_fail = total_fail + 1;
        end
    end
    endtask

    /* ---------- main ---------- */
    initial begin
        clk = 0; rst_n = 0; start = 0;
        coeff_in = 0; coeff_valid = 0;
        bit_width = 0; num_coeffs = 0;
        total_pass = 0; total_fail = 0;

        #20 rst_n = 1;
        #10;

        $display("=== Bit-Pack Tests ===");

        run_test(5'd1,  9'd256, 8,
            "tb/codec/vectors/bp_ky_d1_coeffs.hex",
            "tb/codec/vectors/bp_ky_d1_words.hex", "ky_d1");

        run_test(5'd4,  9'd256, 32,
            "tb/codec/vectors/bp_ky_d4_coeffs.hex",
            "tb/codec/vectors/bp_ky_d4_words.hex", "ky_d4");

        run_test(5'd10, 9'd256, 80,
            "tb/codec/vectors/bp_ky_d10_coeffs.hex",
            "tb/codec/vectors/bp_ky_d10_words.hex", "ky_d10");

        run_test(5'd12, 9'd256, 96,
            "tb/codec/vectors/bp_ky_d12_coeffs.hex",
            "tb/codec/vectors/bp_ky_d12_words.hex", "ky_d12");

        run_test(5'd13, 9'd256, 104,
            "tb/codec/vectors/bp_dil_t0_coeffs.hex",
            "tb/codec/vectors/bp_dil_t0_words.hex", "dil_t0");

        run_test(5'd3,  9'd256, 24,
            "tb/codec/vectors/bp_dil_s2_coeffs.hex",
            "tb/codec/vectors/bp_dil_s2_words.hex", "dil_s2");

        run_test(5'd18, 9'd256, 144,
            "tb/codec/vectors/bp_dil_z18_coeffs.hex",
            "tb/codec/vectors/bp_dil_z18_words.hex", "dil_z18");

        run_test(5'd20, 9'd256, 160,
            "tb/codec/vectors/bp_dil_z20_coeffs.hex",
            "tb/codec/vectors/bp_dil_z20_words.hex", "dil_z20");

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", total_pass, total_fail);
        if (total_fail > 0) $display("*** SOME TESTS FAILED ***");
        else                $display("*** ALL TESTS PASSED ***");
        $finish;
    end

endmodule
