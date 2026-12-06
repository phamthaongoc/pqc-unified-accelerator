`timescale 1ns / 1ps
// ============================================================================
// Testbench — dil_codec (all 8 modes x 2 directions)
// ============================================================================
module tb_dil_codec;

    reg         clk, rst_n;
    reg         start;
    reg  [2:0]  enc_mode;
    reg         direction;     // 0=encode, 1=decode
    wire        busy, done;
    reg  [22:0] din;
    reg         din_valid;
    wire        din_next;
    wire [22:0] dout;
    wire        dout_valid;
    wire [7:0]  coeff_idx;

    dil_codec uut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
        .enc_mode   (enc_mode),
        .direction  (direction),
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
    reg [22:0] vec_din [0:255];
    reg [22:0] vec_exp [0:255];

    integer errors, total_pass, total_fail;
    integer out_idx;

    /* ---------- feeder (suppress 1 cycle after din_next) ---------- */
    reg suppress;
    always @(posedge clk) begin
        if (!rst_n) begin
            din_valid <= 1'b0;
            din       <= 23'd0;
            suppress  <= 1'b0;
        end else if (busy && !done) begin
            if (din_next) begin
                suppress  <= 1'b1;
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
                $display("  MISMATCH idx=%0d: got=%0h exp=%0h (dec got=%0d exp=%0d)",
                         out_idx, dout, vec_exp[out_idx], dout, vec_exp[out_idx]);
                errors = errors + 1;
            end
            out_idx = out_idx + 1;
        end
    end

    /* ---------- run one test ---------- */
    task run_test(
        input [2:0]      t_mode,
        input            t_dir,
        input [80*8-1:0] din_file,
        input [80*8-1:0] exp_file,
        input [16*8-1:0] label
    );
    begin
        $readmemh(din_file, vec_din);
        $readmemh(exp_file, vec_exp);
        enc_mode  = t_mode;
        direction = t_dir;
        errors    = 0;
        out_idx   = 0;

        @(posedge clk);
        start <= 1'b1;
        @(posedge clk);
        start <= 1'b0;

        wait (done);
        @(posedge clk);
        @(posedge clk);

        if (errors == 0) begin
            $display("  PASS  %0s %s", label, t_dir ? "decode" : "encode");
            total_pass = total_pass + 1;
        end else begin
            $display("  FAIL  %0s %s — %0d errors", label, t_dir ? "decode" : "encode", errors);
            total_fail = total_fail + 1;
        end
    end
    endtask

    /* ---------- main ---------- */
    initial begin
        clk = 0; rst_n = 0; start = 0; din = 0; din_valid = 0;
        enc_mode = 0; direction = 0;
        total_pass = 0; total_fail = 0;

        #20 rst_n = 1;
        #10;

        $display("=== Dilithium Codec Tests ===");

        // t0  (mode 0)
        run_test(3'd0, 0, "tb/codec/vectors/dil_t0_enc_din.hex",   "tb/codec/vectors/dil_t0_enc_exp.hex",   "t0");
        run_test(3'd0, 1, "tb/codec/vectors/dil_t0_dec_din.hex",   "tb/codec/vectors/dil_t0_dec_exp.hex",   "t0");

        // t1  (mode 1)
        run_test(3'd1, 0, "tb/codec/vectors/dil_t1_enc_din.hex",   "tb/codec/vectors/dil_t1_enc_exp.hex",   "t1");
        run_test(3'd1, 1, "tb/codec/vectors/dil_t1_dec_din.hex",   "tb/codec/vectors/dil_t1_dec_exp.hex",   "t1");

        // s_e2 (mode 2)
        run_test(3'd2, 0, "tb/codec/vectors/dil_s_e2_enc_din.hex", "tb/codec/vectors/dil_s_e2_enc_exp.hex", "s_eta2");
        run_test(3'd2, 1, "tb/codec/vectors/dil_s_e2_dec_din.hex", "tb/codec/vectors/dil_s_e2_dec_exp.hex", "s_eta2");

        // s_e4 (mode 3)
        run_test(3'd3, 0, "tb/codec/vectors/dil_s_e4_enc_din.hex", "tb/codec/vectors/dil_s_e4_enc_exp.hex", "s_eta4");
        run_test(3'd3, 1, "tb/codec/vectors/dil_s_e4_dec_din.hex", "tb/codec/vectors/dil_s_e4_dec_exp.hex", "s_eta4");

        // w1_6 (mode 4)
        run_test(3'd4, 0, "tb/codec/vectors/dil_w1_6_enc_din.hex", "tb/codec/vectors/dil_w1_6_enc_exp.hex", "w1_6");
        run_test(3'd4, 1, "tb/codec/vectors/dil_w1_6_dec_din.hex", "tb/codec/vectors/dil_w1_6_dec_exp.hex", "w1_6");

        // w1_4 (mode 5)
        run_test(3'd5, 0, "tb/codec/vectors/dil_w1_4_enc_din.hex", "tb/codec/vectors/dil_w1_4_enc_exp.hex", "w1_4");
        run_test(3'd5, 1, "tb/codec/vectors/dil_w1_4_dec_din.hex", "tb/codec/vectors/dil_w1_4_dec_exp.hex", "w1_4");

        // z_18 (mode 6)
        run_test(3'd6, 0, "tb/codec/vectors/dil_z_18_enc_din.hex", "tb/codec/vectors/dil_z_18_enc_exp.hex", "z_18");
        run_test(3'd6, 1, "tb/codec/vectors/dil_z_18_dec_din.hex", "tb/codec/vectors/dil_z_18_dec_exp.hex", "z_18");

        // z_20 (mode 7)
        run_test(3'd7, 0, "tb/codec/vectors/dil_z_20_enc_din.hex", "tb/codec/vectors/dil_z_20_enc_exp.hex", "z_20");
        run_test(3'd7, 1, "tb/codec/vectors/dil_z_20_dec_din.hex", "tb/codec/vectors/dil_z_20_dec_exp.hex", "z_20");

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", total_pass, total_fail);
        if (total_fail > 0) $display("*** SOME TESTS FAILED ***");
        else                $display("*** ALL TESTS PASSED ***");
        $finish;
    end

endmodule
