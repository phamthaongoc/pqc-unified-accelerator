`timescale 1ns / 1ps
// ===========================================================================
// tb_rej_uniform.v — Testbench for rejection uniform sampler (Dilithium A)
// ===========================================================================

module tb_rej_uniform;

    reg         clk, rst_n;
    reg         start;
    wire        busy, done;

    // SHAKE data port
    reg  [31:0] din;
    reg         din_valid;
    wire        din_next;

    // Coefficient output
    wire [22:0] coeff;
    wire        coeff_valid;
    wire  [7:0] coeff_idx;

    rej_uniform uut (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (start),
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
    // Input / expected output memory
    // -----------------------------------------------------------------------
    reg [31:0] input_mem  [0:1023];
    reg [23:0] expect_mem [0:255];     // 24-bit width for readmemh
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
                // DUT consumed current word; advance pointer, suppress valid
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
    // Main test
    // -----------------------------------------------------------------------
    integer i, errors;

    initial begin
        $dumpfile("tb_rej_uniform.vcd");
        $dumpvars(0, tb_rej_uniform);

        clk   = 0;
        rst_n = 0;
        start = 0;
        din   = 0;
        din_valid = 0;
        got_cnt = 0;

        $display("--- Rejection Uniform (Dilithium A) ---");

        // Load vectors
        $readmemh("tb/sample/vectors/rej_uniform_input.hex",  input_mem);
        $readmemh("tb/sample/vectors/rej_uniform_output.hex", expect_mem);

        // Count input words
        input_len = 0;
        for (i = 0; i < 1024; i = i + 1)
            if (input_mem[i] !== 32'hxxxxxxxx) input_len = i + 1;

        $display("  Loaded %0d input words", input_len);

        // Reset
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
        begin : wait_done
            integer timeout;
            timeout = 0;
            while (!done && timeout < 50000) begin
                @(posedge clk);
                timeout = timeout + 1;
                if (timeout % 10000 == 0)
                    $display("  ... still running, got_cnt=%0d, feed_ptr=%0d", got_cnt, feed_ptr);
            end
            if (!done) begin
                $display("  TIMEOUT: got_cnt=%0d, feed_ptr=%0d", got_cnt, feed_ptr);
                $finish;
            end
        end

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

        $display("");
        $display("Rejection uniform test complete.");
        $finish;
    end

endmodule
