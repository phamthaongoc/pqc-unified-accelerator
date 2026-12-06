`timescale 1ns / 1ps
// ===========================================================================
// tb_expand_mask.v — unit test cho expand_mask.v
// Nap 160 word (640 byte) tu em_input.hex, so khop 256 he so voi em_expected.hex
// ===========================================================================
module tb_expand_mask;
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n;

    // DUT ports
    reg         start;
    wire        busy;
    wire        done;
    reg  [31:0] din;
    reg         din_valid;
    wire        din_next;
    wire [22:0] coeff;
    wire        coeff_valid;
    wire  [7:0] coeff_idx;

    expand_mask dut (
        .clk(clk), .rst_n(rst_n),
        .start(start), .busy(busy), .done(done),
        .din(din), .din_valid(din_valid), .din_next(din_next),
        .coeff(coeff), .coeff_valid(coeff_valid), .coeff_idx(coeff_idx)
    );

    reg [31:0] words   [0:159];
    reg [22:0] expected [0:255];
    integer widx;
    integer errors;
    integer got;

    initial begin
        $readmemh("vectors/em_input.hex", words);
        $readmemh("vectors/em_expected.hex", expected);
        rst_n = 0; start = 0; din = 0; din_valid = 0;
        widx = 0; errors = 0; got = 0;
        repeat (4) @(posedge clk);
        rst_n = 1;
        @(posedge clk);

        // present first word
        din = words[0]; din_valid = 1;
        start = 1; @(posedge clk); start = 0;

        // advance word pointer when din_next pulses
        // capture coeffs when coeff_valid
        while (got < 256) begin
            @(posedge clk);
            if (din_next) begin
                widx = widx + 1;
                if (widx < 160) din = words[widx];
                else            din_valid = 0;
            end
            if (coeff_valid) begin
                if (coeff !== expected[got]) begin
                    if (errors < 12)
                        $display("  MISMATCH idx %0d: got %06x exp %06x",
                                 got, coeff, expected[got]);
                    errors = errors + 1;
                end
                got = got + 1;
            end
        end

        if (errors == 0)
            $display("EXPAND_MASK PASS  (256/256 coefficients match)");
        else
            $display("EXPAND_MASK FAIL  (%0d mismatches)", errors);
        $finish;
    end

    // timeout
    initial begin
        #2000000;
        $display("EXPAND_MASK TIMEOUT (got=%0d)", got);
        $finish;
    end
endmodule
