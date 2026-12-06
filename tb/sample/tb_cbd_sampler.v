`timescale 1ns / 1ps
// ===========================================================================
// tb_cbd_sampler.v — Testbench for CBD sampler (Kyber)
// Tests eta=2 and eta=3 against golden-model vectors.
// ===========================================================================

module tb_cbd_sampler;

    reg         clk, rst_n;
    reg         start, eta_sel;
    wire        busy, done;

    // SHAKE data port
    reg  [31:0] din;
    reg         din_valid;
    wire        din_next;

    // Coefficient output
    wire [11:0] coeff;
    wire        coeff_valid;
    wire  [7:0] coeff_idx;

    cbd_sampler uut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
        .eta_sel    (eta_sel),
        .busy       (busy),
        .done       (done),
        .din        (din),
        .din_valid  (din_valid),
        .din_next   (din_next),
        .coeff      (coeff),
        .coeff_valid(coeff_valid),
        .coeff_idx  (coeff_idx)
    );

    // Clock: 10 ns period
    initial clk = 0;
    always #5 clk = ~clk;

    // -----------------------------------------------------------------------
    // Input word memory and expected output
    // -----------------------------------------------------------------------
    reg [31:0] input_mem  [0:1023];
    reg [11:0] expect_mem [0:255];
    integer    input_len;

    // Feed pointer — tracks which word to serve next
    integer feed_ptr;

    // Collected output
    reg [11:0] got_coeffs [0:255];
    integer    got_cnt;

    // -----------------------------------------------------------------------
    // SHAKE data feeder — suppresses din_valid for 1 cycle after din_next
    // to avoid presenting stale data while feed_ptr advances (NBA delay).
    // -----------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            feed_ptr  <= 0;
            din_valid <= 1'b0;
            din       <= 32'd0;
        end else begin
            if (din_next) begin
                feed_ptr  <= feed_ptr + 1;
                din_valid <= 1'b0;
            end else if (feed_ptr < input_len && busy) begin
                din       <= input_mem[feed_ptr];
                din_valid <= 1'b1;
            end else begin
                din_valid <= 1'b0;
            end
        end
    end

    // -----------------------------------------------------------------------
    // Output collector
    // -----------------------------------------------------------------------
    always @(posedge clk) begin
        if (coeff_valid) begin
            got_coeffs[got_cnt] = coeff;
            got_cnt = got_cnt + 1;
        end
    end

    // -----------------------------------------------------------------------
    // Test tasks
    // -----------------------------------------------------------------------
    integer i, errors;

    task run_test;
        input [80*8-1:0] test_name;
        input             eta;
        input [80*8-1:0] in_file;
        input [80*8-1:0] out_file;
        begin
            $display("--- %0s ---", test_name);

            // Load vectors
            $readmemh(in_file,  input_mem);
            $readmemh(out_file, expect_mem);

            // Count input words
            input_len = 0;
            for (i = 0; i < 1024; i = i + 1)
                if (input_mem[i] !== 32'hxxxxxxxx) input_len = i + 1;

            got_cnt  = 0;
            feed_ptr = 0;

            // Reset
            rst_n = 0;
            start = 0;
            eta_sel = eta;
            @(negedge clk);
            @(negedge clk);
            rst_n = 1;
            @(negedge clk);

            // Pulse start
            @(negedge clk);
            start = 1;
            @(negedge clk);
            start = 0;

            // Wait for done
            @(posedge done);
            @(negedge clk);

            // Verify
            errors = 0;
            for (i = 0; i < 256; i = i + 1) begin
                if (got_coeffs[i] !== expect_mem[i]) begin
                    $display("  MISMATCH coeff[%0d]: got %0d, expected %0d",
                             i, got_coeffs[i], expect_mem[i]);
                    errors = errors + 1;
                    if (errors > 10) begin
                        $display("  ... stopping after 10 errors");
                        i = 256;
                    end
                end
            end

            if (errors == 0)
                $display("  PASS (%0d coefficients verified)", got_cnt);
            else
                $display("  FAIL (%0d errors)", errors);
        end
    endtask

    // -----------------------------------------------------------------------
    // Main
    // -----------------------------------------------------------------------
    initial begin
        $dumpfile("tb_cbd_sampler.vcd");
        $dumpvars(0, tb_cbd_sampler);

        clk   = 0;
        rst_n = 0;
        start = 0;
        eta_sel = 0;
        din   = 0;
        din_valid = 0;
        got_cnt = 0;

        run_test("CBD eta=2", 1'b0,
                 "tb/sample/vectors/cbd_eta2_input.hex",
                 "tb/sample/vectors/cbd_eta2_output.hex");

        run_test("CBD eta=3", 1'b1,
                 "tb/sample/vectors/cbd_eta3_input.hex",
                 "tb/sample/vectors/cbd_eta3_output.hex");

        $display("");
        $display("All CBD tests complete.");
        $finish;
    end

endmodule
