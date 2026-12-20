`timescale 1ns/1ps
module pqc_uvm_top;
    import uvm_pkg::*;
    import pqc_uvm_pkg::*;

    logic clk = 0;
    always #5 clk = ~clk;
    pqc_axi_if bus(clk);

    pqc_top #(.ADDR_W(8)) dut (
        .clk(clk), .resetn(bus.resetn),
        .s_awaddr(bus.awaddr), .s_awvalid(bus.awvalid), .s_awready(bus.awready),
        .s_wdata(bus.wdata), .s_wstrb(bus.wstrb), .s_wvalid(bus.wvalid),
        .s_wready(bus.wready), .s_bresp(bus.bresp), .s_bvalid(bus.bvalid),
        .s_bready(bus.bready), .s_araddr(bus.araddr), .s_arvalid(bus.arvalid),
        .s_arready(bus.arready), .s_rdata(bus.rdata), .s_rresp(bus.rresp),
        .s_rvalid(bus.rvalid), .s_rready(bus.rready)
    );

    initial begin
        bus.resetn = 0;
        bus.awaddr = 0; bus.awvalid = 0;
        bus.wdata = 0; bus.wstrb = 0; bus.wvalid = 0; bus.bready = 0;
        bus.araddr = 0; bus.arvalid = 0; bus.rready = 0;
        repeat (8) @(negedge clk);
        bus.resetn = 1;
    end

    initial begin
        uvm_config_db#(virtual pqc_axi_if)::set(null, "*", "vif", bus);
        run_test("pqc_axi_test");
    end
endmodule
