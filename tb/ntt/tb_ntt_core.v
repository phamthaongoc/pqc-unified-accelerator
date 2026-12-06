`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/25/2026 10:05:47
// Design Name: 
// Module Name: tb_ntt_core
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
module tb_ntt_core;
    reg clk=0, rst_n=0, mode=0, start=0;
    wire done;
    reg ext_we=0; reg [7:0] ext_addr=0; reg signed [31:0] ext_wdata=0;
    wire signed [31:0] ext_rdata;

    ntt_core dut(.clk(clk), .rst_n(rst_n), .mode(mode), .start(start), .done(done),
                 .ext_we(ext_we), .ext_addr(ext_addr), .ext_wdata(ext_wdata), .ext_rdata(ext_rdata));

    always #5 clk = ~clk;

    reg signed [31:0] vin  [0:1023];
    reg signed [31:0] vout [0:1023];
    integer errors, total, v, i, base;
    reg signed [63:0] q, got, exp_;

    task load_and_run(input m, input [8*300:1] fin, input [8*300:1] fout);
        begin
            $readmemh(fin,  vin);
            $readmemh(fout, vout);
            q = m ? 64'd8380417 : 64'd3329;
            mode = m;
            for (v = 0; v < 4; v = v + 1) begin
                base = v*256;
                // nạp 256 hệ số
                @(negedge clk);
                for (i = 0; i < 256; i = i + 1) begin
                    ext_we <= 1; ext_addr <= i[7:0]; ext_wdata <= vin[base+i];
                    @(negedge clk);
                end
                ext_we <= 0;
                // chạy
                start <= 1; @(negedge clk); start <= 0;
                wait (done == 1); @(negedge clk);
                // đọc lại, so mod q
                for (i = 0; i < 256; i = i + 1) begin
                    ext_addr <= i[7:0]; @(negedge clk);
                    got = ext_rdata;              // signed 32
                    got = ((got % q) + q) % q;
                    exp_ = vout[base+i];
                    exp_ = ((exp_ % q) + q) % q;
                    total = total + 1;
                    if (got !== exp_) begin
                        errors = errors + 1;
                        if (errors <= 5)
                          $display("FAIL mode=%0d vec=%0d i=%0d got=%0d exp=%0d", m, v, i, got, exp_);
                    end
                end
            end
        end
    endtask

    initial begin
        errors = 0; total = 0;
        @(negedge clk); rst_n = 1; @(negedge clk);
        load_and_run(1'b0, {`VEC_DIR,"ntt_kyber_in.hex"},     {`VEC_DIR,"ntt_kyber_out.hex"});
        load_and_run(1'b1, {`VEC_DIR,"ntt_dilithium_in.hex"}, {`VEC_DIR,"ntt_dilithium_out.hex"});
        $display("tb_ntt_core: %0d coeffs checked, %0d errors", total, errors);
        if (errors == 0) $display("NTT_CORE PASS"); else $display("NTT_CORE FAIL");
        $finish;
    end
endmodule
