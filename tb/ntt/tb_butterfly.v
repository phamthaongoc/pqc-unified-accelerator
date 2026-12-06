`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/25/2026 10:02:18
// Design Name: 
// Module Name: tb_butterfly
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

`ifndef VEC_DIR
  `define VEC_DIR ""
`endif
module tb_butterfly;
    reg               mode;
    reg  signed [31:0] a, b, zeta;
    wire signed [31:0] a_out, b_out;

    // Vector golden là CT butterfly (Cooley-Tukey, NTT thuận) -> gs=0.
    butterfly dut(.mode(mode), .gs(1'b0), .a(a), .b(b), .zeta(zeta),
                  .a_out(a_out), .b_out(b_out));

    integer fd, r, errors, total;
    reg [8*256:1] line;
    reg [31:0] va, vb, vz, vea, veb;

    task run_file(input [8*256:1] fname, input m);
        begin
            fd = $fopen(fname, "r");
            if (fd == 0) begin $display("KHONG MO DUOC %0s", fname); $finish; end
            // bỏ dòng comment đầu
            r = $fgets(line, fd);
            while (!$feof(fd)) begin
                r = $fscanf(fd, "%h %h %h %h %h\n", va, vb, vz, vea, veb);
                if (r == 5) begin
                    mode = m; a = va; b = vb; zeta = vz; #1;
                    total = total + 1;
                    if (a_out !== vea || b_out !== veb) begin
                        errors = errors + 1;
                        if (errors <= 5)
                          $display("FAIL m=%0d a=%h b=%h z=%h -> got(%h,%h) exp(%h,%h)",
                                    m, va, vb, vz, a_out, b_out, vea, veb);
                    end
                end
            end
            $fclose(fd);
        end
    endtask

    initial begin
        errors = 0; total = 0;
        run_file({`VEC_DIR, "butterfly_kyber.txt"}, 1'b0);
        run_file({`VEC_DIR, "butterfly_dilithium.txt"}, 1'b1);
        $display("tb_butterfly: %0d vectors, %0d errors", total, errors);
        if (errors == 0) $display("BUTTERFLY PASS"); else $display("BUTTERFLY FAIL");
        $finish;
    end
endmodule
