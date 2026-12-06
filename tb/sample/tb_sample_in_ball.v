`timescale 1ns / 1ps
// ===========================================================================
// tb_sample_in_ball.v — unit test cho sample_in_ball.v
// Nap stream tu sib_input.hex, so khop 256 he so voi sib_expected.hex
// ===========================================================================
module tb_sample_in_ball;
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n;

    reg         start;
    wire        busy;
    wire        done;
    reg  [31:0] din;
    reg         din_valid;
    wire        din_next;
    wire [22:0] coeff;
    wire        coeff_valid;
    wire  [7:0] coeff_idx;

    sample_in_ball dut (
        .clk(clk), .rst_n(rst_n),
        .start(start), .busy(busy), .done(done),
        .din(din), .din_valid(din_valid), .din_next(din_next),
        .coeff(coeff), .coeff_valid(coeff_valid), .coeff_idx(coeff_idx)
    );

    reg [31:0] words    [0:255];
    reg [22:0] expected [0:255];
    integer widx, errors, got;

    initial begin
        $readmemh("vectors/sib_input.hex", words);
        $readmemh("vectors/sib_expected.hex", expected);
        rst_n = 0; start = 0; din = 0; din_valid = 0;
        widx = 0; errors = 0; got = 0;
        repeat (4) @(posedge clk);
        rst_n = 1;
        @(posedge clk);

        din = words[0]; din_valid = 1;
        start = 1; @(posedge clk); start = 0;

        while (got < 256) begin
            @(posedge clk);
            if (din_next) begin
                widx = widx + 1;
                din = words[widx];       // luon co san (stream du dai)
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
            $display("SAMPLE_IN_BALL PASS  (256/256 coefficients match)");
        else
            $display("SAMPLE_IN_BALL FAIL  (%0d mismatches)", errors);
        $finish;
    end

    initial begin
        #2000000;
        $display("SAMPLE_IN_BALL TIMEOUT (got=%0d)", got);
        $finish;
    end
endmodule
