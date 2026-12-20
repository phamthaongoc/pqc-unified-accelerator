`timescale 1ns/1ps
module ntt_tb_top;
    import uvm_pkg::*;
    import ntt_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    ntt_if vif(clk);

    ntt_core dut (
        .clk(clk), .rst_n(vif.rst_n),
        .mode(vif.mode), .op(vif.op),
        .start(vif.start), .done(vif.done),
        .ext_we(vif.ext_we), .ext_sel(vif.ext_sel),
        .ext_addr(vif.ext_addr), .ext_wdata(vif.ext_wdata), .ext_rdata(vif.ext_rdata)
    );

    initial begin
        vif.rst_n=0; vif.mode=0; vif.op=0; vif.start=0;
        vif.ext_we=0; vif.ext_sel=0; vif.ext_addr=0; vif.ext_wdata=0;
        repeat (4) @(negedge clk);
        vif.rst_n = 1;
    end

    initial begin
        uvm_config_db#(virtual ntt_if)::set(null, "*", "vif", vif);
        run_test("ntt_test");
    end
endmodule
