`timescale 1ns / 1ps
// ============================================================================
// Testbench — kyber_compress (Compress + Decompress, all d values)
// ============================================================================
module tb_kyber_compress;

    reg         clk, rst_n;
    reg         start;
    reg  [3:0]  d_val;
    reg         mode;          // 0=compress, 1=decompress
    wire        busy, done;
    reg  [11:0] din;
    reg         din_valid;
    wire        din_next;
    wire [11:0] dout;
    wire        dout_valid;
    wire [7:0]  coeff_idx;

    kyber_compress uut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
        .d_val      (d_val),
        .mode       (mode),
        .busy       (busy),
        .done       (done),
        .din        (din),
        .din_valid  (din_valid),
        .din_next   (din_next),
        .dout       (dout),
        .dout_valid (dout_valid),
        .coeff_idx  (coeff_idx)
    );

    always #5 clk = ~clk;

    /* ---------- vector storage ---------- */
    reg [11:0] vec_din [0:255];
    reg [11:0] vec_exp [0:255];

    integer errors, total_pass, total_fail;
    integer out_idx;

    /* ---------- feeder ---------- */
    reg suppress;
    always @(posedge clk) begin
        if (!rst_n) begin
            din_valid <= 1'b0;
            din       <= 12'd0;
            suppress  <= 1'b0;
        end else if (busy && !done) begin
            if (din_next) begin
                suppress <= 1'b1;
                din_valid <= 1'b0;
            end else if (suppress) begin
                suppress  <= 1'b0;
                din_valid <= 1'b1;
                din       <= vec_din[coeff_idx];
            end else if (!din_valid) begin
                din_valid <= 1'b1;
                din       <= vec_din[coeff_idx];
            end
        end else begin
            din_valid <= 1'b0;
        end
    end

    /* ---------- checker ---------- */
    always @(posedge clk) begin
        if (dout_valid) begin
            if (dout !== vec_exp[out_idx]) begin
                $display("  MISMATCH idx=%0d: got=%0d exp=%0d", out_idx, dout, vec_exp[out_idx]);
                errors = errors + 1;
            end
            out_idx = out_idx + 1;
        end
    end

    /* ---------- run one test ---------- */
    task run_test(
        input [3:0]  t_d,
        input        t_mode,
        input [80*8-1:0] din_file,
        input [80*8-1:0] exp_file
    );
    begin
        $readmemh(din_file, vec_din);
        $readmemh(exp_file, vec_exp);
        d_val   = t_d;
        mode    = t_mode;
        errors  = 0;
        out_idx = 0;

        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        wait (done);
        @(posedge clk);
        @(posedge clk);

        if (errors == 0) begin
            $display("  PASS  (d=%0d, %s)", t_d, t_mode ? "decompress" : "compress");
            total_pass = total_pass + 1;
        end else begin
            $display("  FAIL  (d=%0d, %s) — %0d errors", t_d, t_mode ? "decompress" : "compress", errors);
            total_fail = total_fail + 1;
        end
    end
    endtask

    /* ---------- main ---------- */
    initial begin
        clk = 0; rst_n = 0; start = 0; din = 0; din_valid = 0;
        d_val = 0; mode = 0;
        total_pass = 0; total_fail = 0;

        #20 rst_n = 1;
        #10;

        $display("=== Kyber Compress/Decompress Tests ===");

        // d=1
        run_test(4'd1,  0, "tb/codec/vectors/kyber_comp_d1_din.hex",    "tb/codec/vectors/kyber_comp_d1_exp.hex");
        run_test(4'd1,  1, "tb/codec/vectors/kyber_decomp_d1_din.hex",  "tb/codec/vectors/kyber_decomp_d1_exp.hex");
        // d=4
        run_test(4'd4,  0, "tb/codec/vectors/kyber_comp_d4_din.hex",    "tb/codec/vectors/kyber_comp_d4_exp.hex");
        run_test(4'd4,  1, "tb/codec/vectors/kyber_decomp_d4_din.hex",  "tb/codec/vectors/kyber_decomp_d4_exp.hex");
        // d=5
        run_test(4'd5,  0, "tb/codec/vectors/kyber_comp_d5_din.hex",    "tb/codec/vectors/kyber_comp_d5_exp.hex");
        run_test(4'd5,  1, "tb/codec/vectors/kyber_decomp_d5_din.hex",  "tb/codec/vectors/kyber_decomp_d5_exp.hex");
        // d=10
        run_test(4'd10, 0, "tb/codec/vectors/kyber_comp_d10_din.hex",   "tb/codec/vectors/kyber_comp_d10_exp.hex");
        run_test(4'd10, 1, "tb/codec/vectors/kyber_decomp_d10_din.hex", "tb/codec/vectors/kyber_decomp_d10_exp.hex");
        // d=11
        run_test(4'd11, 0, "tb/codec/vectors/kyber_comp_d11_din.hex",   "tb/codec/vectors/kyber_comp_d11_exp.hex");
        run_test(4'd11, 1, "tb/codec/vectors/kyber_decomp_d11_din.hex", "tb/codec/vectors/kyber_decomp_d11_exp.hex");

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", total_pass, total_fail);
        if (total_fail > 0) $display("*** SOME TESTS FAILED ***");
        else                $display("*** ALL TESTS PASSED ***");
        $finish;
    end

endmodule
