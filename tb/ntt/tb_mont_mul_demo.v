`timescale 1ns/1ps
// =====================================================================
// tb_mont_mul_demo — testbench DEMO cho mont_mul (nhap tay, khong can file vector)
// Muc dich: xem tin hieu vao/ra cua phep nhan Montgomery tren waveform.
//   result = a * b * R^-1 mod q   (so co dau, mien (-q, q))
// Meo kiem bang mat: cho a = X, b = Y*R mod q  =>  result = X*Y mod q
//   (neu result am, cong them q se ra gia tri "that")
// Chay: add file nay vao Simulation Sources, Set as Top, Run Behavioral Simulation.
// =====================================================================
module tb_mont_mul_demo;
    reg               mode;
    reg  signed [31:0] a, b;
    wire signed [31:0] result;
    integer errors = 0;

    mont_mul dut (.mode(mode), .a(a), .b(b), .result(result));

    task check(input m,
               input signed [31:0] va, input signed [31:0] vb,
               input signed [31:0] exp, input integer X, input integer Y);
        integer q; integer frz;
        begin
            mode = m; a = va; b = vb; #5;   // doi logic to hop on dinh
            q = m ? 8380417 : 3329;
            frz = result; if (frz < 0) frz = frz + q;
            $display("mode=%0d a=%0d b=%0d -> result=%0d (=%0d mod q) | X*Y=%0d*%0d=%0d, mod q=%0d  [%s]",
                     m, va, vb, result, frz, X, Y, X*Y, (X*Y)%q,
                     (result===exp) ? "PASS" : "FAIL");
            if (result !== exp) errors = errors + 1;
            #5;
        end
    endtask

    initial begin
        $dumpfile("tb_mont_mul_demo.vcd");
        $dumpvars(0, tb_mont_mul_demo);
        $display("===== mont_mul demo: result = a*b*R^-1 mod q =====");
        //    mode  a          b              expected     X       Y
        check(0, 32'sd3,     32'sd1438,     32'sd15,      3,      5);
        check(0, 32'sd100,   32'sd2679,     32'sd700,     100,    7);
        check(0, 32'sd50,    32'sd1064,    -32'sd829,     50,     50);
        check(1, 32'sd3,     32'sd4208126,  32'sd15,      3,      5);
        check(1, 32'sd1000,  32'sd4422039,  32'sd1234000, 1000,   1234);
        check(1, 32'sd123456,32'sd7017590, -32'sd3158220, 123456, 789);
        $display("=================================================");
        if (errors==0) $display("MONT_MUL_DEMO PASS (6/6 khop golden model)");
        else           $display("MONT_MUL_DEMO FAIL (%0d loi)", errors);
        $finish;
    end
endmodule
