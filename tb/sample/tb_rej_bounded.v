`timescale 1ns / 1ps
// ===========================================================================
// tb_rej_bounded.v — Testbench for rejection bounded sampler (Dilithium s)
// Tests eta=2 and eta=4.
// ===========================================================================

module tb_rej_bounded;

    reg         clk, rst_n;
    reg         start, eta_sel;
    wire        busy, done;

    // SHAKE data port
    reg  [31:0] din;
    reg         din_valid;
    wire        din_next;

    // Coefficient output
    wire [22:0] coeff;
    wire        coeff_valid;
    wire  [7:0] coeff_idx;

    rej_bounded uut (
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
    // Memory
    // -----------------------------------------------------------------------
    reg [31:0] input_mem  [0:1023];
    reg [23:0] expect_mem [0:255];
    integer    input_len;
    integer    feed_ptr;

    reg [22:0] got_coeffs [0:255];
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
    // Test task
    // -----------------------------------------------------------------------
    integer i, errors;

    task run_test;
        input [80*8-1:0] test_name;
        input             eta;
        input [80*8-1:0] in_file;
        input [80*8-1:0] out_file;
        begin
            $display("--- %0s ---", test_name);

            $readmemh(in_file,  input_mem);
            $readmemh(out_file, expect_mem);

            input_len = 0;
            for (i = 0; i < 1024; i = i + 1)
                if (input_mem[i] !== 32'hxxxxxxxx) input_len = i + 1;

            $display("  Loaded %0d input words", input_len);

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

            // Start
            @(negedge clk);
            start = 1;
            @(negedge clk);
            start = 0;

            // Wait for done with timeout
            fork
                @(posedge done);
                begin
                    #500000;
                    $display("  TIMEOUT!");
                    $finish;
                end
            join_any
            disable fork;

            @(negedge clk);

            // Verify
            errors = 0;
            for (i = 0; i < 256; i = i + 1) begin
                if (got_coeffs[i] !== expect_mem[i][22:0]) begin
                    $display("  MISMATCH coeff[%0d]: got %0d, expected %0d",
                             i, got_coeffs[i], expect_mem[i][22:0]);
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
        $dumpfile("tb_rej_bounded.vcd");
        $dumpvars(0, tb_rej_bounded);

        clk   = 0;
        rst_n = 0;
        start = 0;
        eta_sel = 0;
        din   = 0;
        din_valid = 0;
        got_cnt = 0;

        run_test("Rej Bounded eta=2", 1'b0,
                 "tb/sample/vectors/rej_bounded_eta2_input.hex",
                 "tb/sample/vectors/rej_bounded_eta2_output.hex");

        run_test("Rej Bounded eta=4", 1'b1,
                 "tb/sample/vectors/rej_bounded_eta4_input.hex",
                 "tb/sample/vectors/rej_bounded_eta4_output.hex");

        $display("");
        $display("All rejection bounded tests complete.");
        $finish;
    end

endmodule
