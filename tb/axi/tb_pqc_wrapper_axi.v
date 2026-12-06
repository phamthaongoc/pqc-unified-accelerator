`timescale 1ns / 1ps
// ============================================================================
// tb_pqc_wrapper_axi.v  —  Test pqc_top qua AXI4-Lite (Dilithium KeyGen end-to-end)
//   - nạp seed qua thanh ghi AXI
//   - START op=3 (DilKeyGen), poll STATUS tới done
//   - đọc t1[0] (slot 17) qua MEM_RDATA, so khớp golden
// ============================================================================
module tb_pqc_wrapper_axi;
    localparam CLK=10;
    // register offsets
    localparam A_CTRL=8'h00, A_STATUS=8'h04, A_SEEDA=8'h08, A_SEEDD=8'h0C,
               A_MEMADDR=8'h10, A_MEMWD=8'h14, A_MEMRD=8'h18;

    reg clk=0; always #(CLK/2) clk=~clk;
    reg resetn;

    reg [7:0] awaddr; reg awvalid; wire awready;
    reg [31:0] wdata; reg [3:0] wstrb; reg wvalid; wire wready;
    wire [1:0] bresp; wire bvalid; reg bready;
    reg [7:0] araddr; reg arvalid; wire arready;
    wire [31:0] rdata; wire [1:0] rresp; wire rvalid; reg rready;

    pqc_axi_wrapper #(.C_S_AXI_ADDR_WIDTH(8)) dut (
        .s_axi_aclk(clk), .s_axi_aresetn(resetn), .s_axi_awprot(3'd0), .s_axi_arprot(3'd0),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready)
    );

    // ---- AXI master BFM ----
    task axi_wr(input [7:0] a, input [31:0] d);
    begin
        @(posedge clk); awaddr<=a; awvalid<=1; wdata<=d; wstrb<=4'hF; wvalid<=1;
        @(posedge clk); while(!(awready&&wready)) @(posedge clk);
        awvalid<=0; wvalid<=0; bready<=1;
        @(posedge clk); while(!bvalid) @(posedge clk);
        @(posedge clk); bready<=0;
    end endtask

    task axi_rd(input [7:0] a, output [31:0] d);
    begin
        @(posedge clk); araddr<=a; arvalid<=1;
        @(posedge clk); while(!arready) @(posedge clk);
        arvalid<=0; rready<=1;
        @(posedge clk); while(!rvalid) @(posedge clk);
        d=rdata; @(posedge clk); rready<=0;
    end endtask


    reg [31:0] seed_w [0:7];
    reg [22:0] gold_t1 [0:255];
    reg [31:0] rv;
    integer i, errors, polls;

    initial begin
        $readmemh("../ctrl/vectors/dil_seed.hex", seed_w);
        $readmemh("../ctrl/vectors/dil_expected_t1_0.hex", gold_t1);
        resetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; errors=0;
        repeat(6) @(posedge clk); resetn=1; repeat(3) @(posedge clk);
        $display("===== PQC AXI test: Dilithium KeyGen =====");

        // 1) chon op=3 (DilKeyGen) TRUOC khi nap seed, de seed_wr duoc dinh tuyen dung FSM
        axi_wr(A_CTRL, (3<<4));          // op_sel=3, START=0 (chi cau hinh, chua chay)

        // 2) nap seed (8 word)
        for (i=0;i<8;i=i+1) begin axi_wr(A_SEEDA, i); axi_wr(A_SEEDD, seed_w[i]); end
        $display("[%0t] seed loaded", $time);

        // 3) START op=3
        axi_wr(A_CTRL, (3<<4)|1);
        $display("[%0t] started DilKeyGen", $time);

        // 3) poll STATUS toi done (bit1)
        polls=0;
        rv=0;
        while(!rv[1]) begin axi_rd(A_STATUS, rv); polls=polls+1; if(polls>2000000) begin $display("TIMEOUT"); $finish; end end
        $display("[%0t] DONE (status=%08h, polls=%0d)", $time, rv, polls);

        // 4) doc t1[0] (slot 17) qua AXI MEM, so khop golden
        axi_wr(A_MEMADDR, 17*256);
        for (i=0;i<256;i=i+1) begin
            axi_rd(A_MEMRD, rv);
            if (rv[22:0] !== gold_t1[i]) begin
                if (errors<8) $display("  t1[0][%0d] got %06h exp %06h", i, rv[22:0], gold_t1[i]);
                errors=errors+1;
            end
        end
        if (errors==0) $display("  t1[0] via AXI: PASS (256 match)");
        else           $display("  t1[0] via AXI: FAIL (%0d mismatch)", errors);

        $display("=====================================");
        if (errors==0) $display("  PQC AXI KEYGEN TEST PASSED");
        else           $display("  PQC AXI KEYGEN TEST FAILED (%0d)", errors);
        $finish;
    end
    initial begin #(CLK*200000000); $display("HARD TIMEOUT"); $finish; end
endmodule
