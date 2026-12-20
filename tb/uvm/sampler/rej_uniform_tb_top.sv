`timescale 1ns/1ps
module rej_uniform_tb_top;
    import uvm_pkg::*;
    import rej_uniform_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;

    rej_uniform_if vif(clk);

    rej_uniform dut (
        .clk(clk), .rst_n(vif.rst_n),
        .start(vif.start), .busy(vif.busy), .done(vif.done),
        .din(vif.din), .din_valid(vif.din_valid), .din_next(vif.din_next),
        .coeff(vif.coeff), .coeff_valid(vif.coeff_valid), .coeff_idx(vif.coeff_idx)
    );

    initial begin
        vif.rst_n = 0; vif.start = 0; vif.din = 0; vif.din_valid = 0;
        repeat (4) @(negedge clk);
        vif.rst_n = 1;
    end

    initial begin
        uvm_config_db#(virtual rej_uniform_if)::set(null, "*", "vif", vif);
        run_test("ru_test");
    end
endmodule
