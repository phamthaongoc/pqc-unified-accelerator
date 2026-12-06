`timescale 1ns / 1ps
// ============================================================================
// Testbench — bit_unpack (32-bit word stream → variable-width coefficients)
// ============================================================================
module tb_bit_unpack;

    reg         clk, rst_n;
    reg         start;
    reg  [4:0]  bit_width;
    reg  [8:0]  num_coeffs;
    wire        busy, done;
    reg  [31:0] word_in;
    reg         word_valid;
    wire        word_next;
    wire [22:0] coeff_out;
    wire        coeff_valid;
    wire [7:0]  coeff_idx;

    bit_unpack uut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
        .bit_width  (bit_width),
        .num_coeffs (num_coeffs),
        .busy       (busy),
        .done       (done),
        .word_in    (word_in),
        .word_valid (word_valid),
        .word_next  (word_next),
        .coeff_out  (coeff_out),
        .coeff_valid(coeff_valid),
        .coeff_idx  (coeff_idx)
    );

    always #5 clk = ~clk;

    /* ---------- storage ---------- */
    reg [31:0] vec_words  [0:511];
    reg [22:0] vec_coeffs [0:255];
    integer    num_words;

    integer errors, total_pass, total_fail;
    integer word_feed_idx, coeff_check_idx;

    /* ---------- word feeder ---------- */
    reg suppress;
    always @(posedge clk) begin
        if (!rst_n) begin
            word_valid    <= 1'b0;
            word_in       <= 32'd0;
            suppress      <= 1'b0;
            word_feed_idx  = 0;
        end else if (busy && !done) begin
            if (word_next) begin
                suppress   <= 1'b1;
                word_valid <= 1'b0;
            end else if (suppress) begin
                suppress   <= 1'b0;
                if (word_feed_idx < num_words) begin
                    word_valid <= 1'b1;
                    word_in    <= vec_words[word_feed_idx];
                    word_feed_idx = word_feed_idx + 1;
                end else begin
                    word_valid <= 1'b0;
                end
            end else if (!word_valid && word_feed_idx < num_words) begin
                word_valid <= 1'b1;
                word_in    <= vec_words[word_feed_idx];
                word_feed_idx = word_feed_idx + 1;
            end
        end else begin
            word_valid <= 1'b0;
        end
    end

    /* ---------- coefficient checker ---------- */
    always @(posedge clk) begin
        if (coeff_valid) begin
            if (coeff_check_idx < 256) begin
                if (coeff_out !== vec_coeffs[coeff_check_idx]) begin
                    $display("  MISMATCH coeff[%0d]: got=%06h exp=%06h",
                             coeff_check_idx, coeff_out, vec_coeffs[coeff_check_idx]);
                    errors = errors + 1;
                end
            end
            coeff_check_idx = coeff_check_idx + 1;
        end
    end

    /* ---------- run one test ---------- */
    task run_test(
        input [4:0]      t_bw,
        input [8:0]      t_nc,
        input integer    t_nw,
        input [80*8-1:0] word_file,
        input [80*8-1:0] coeff_file,
        input [16*8-1:0] label
    );
    begin
        $readmemh(word_file,  vec_words);
        $readmemh(coeff_file, vec_coeffs);
        bit_width       = t_bw;
        num_coeffs      = t_nc;
        num_words       = t_nw;
        errors          = 0;
        word_feed_idx   = 0;
        coeff_check_idx = 0;

        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        wait (done);

        @(posedge clk);
        @(posedge clk);

        if (coeff_check_idx != t_nc && errors == 0) begin
            $display("  COEFF COUNT mismatch: got %0d, exp %0d", coeff_check_idx, t_nc);
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("  PASS  %0s (bw=%0d, %0d words -> %0d coeffs)",
                     label, t_bw, t_nw, t_nc);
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
        word_in = 0; word_valid = 0;
        bit_width = 0; num_coeffs = 0;
        total_pass = 0; total_fail = 0;

        #20 rst_n = 1;
        #10;

        $display("=== Bit-Unpack Tests ===");

        run_test(5'd1,  9'd256, 8,
            "tb/codec/vectors/bp_ky_d1_words.hex",
            "tb/codec/vectors/bp_ky_d1_coeffs.hex", "ky_d1");

        run_test(5'd4,  9'd256, 32,
            "tb/codec/vectors/bp_ky_d4_words.hex",
            "tb/codec/vectors/bp_ky_d4_coeffs.hex", "ky_d4");

        run_test(5'd10, 9'd256, 80,
            "tb/codec/vectors/bp_ky_d10_words.hex",
            "tb/codec/vectors/bp_ky_d10_coeffs.hex", "ky_d10");

        run_test(5'd12, 9'd256, 96,
            "tb/codec/vectors/bp_ky_d12_words.hex",
            "tb/codec/vectors/bp_ky_d12_coeffs.hex", "ky_d12");

        run_test(5'd13, 9'd256, 104,
            "tb/codec/vectors/bp_dil_t0_words.hex",
            "tb/codec/vectors/bp_dil_t0_coeffs.hex", "dil_t0");

        run_test(5'd3,  9'd256, 24,
            "tb/codec/vectors/bp_dil_s2_words.hex",
            "tb/codec/vectors/bp_dil_s2_coeffs.hex", "dil_s2");

        run_test(5'd18, 9'd256, 144,
            "tb/codec/vectors/bp_dil_z18_words.hex",
            "tb/codec/vectors/bp_dil_z18_coeffs.hex", "dil_z18");

        run_test(5'd20, 9'd256, 160,
            "tb/codec/vectors/bp_dil_z20_words.hex",
            "tb/codec/vectors/bp_dil_z20_coeffs.hex", "dil_z20");

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", total_pass, total_fail);
        if (total_fail > 0) $display("*** SOME TESTS FAILED ***");
        else                $display("*** ALL TESTS PASSED ***");
        $finish;
    end

endmodule
