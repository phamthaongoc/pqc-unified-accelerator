`timescale 1ns / 1ps
// ============================================================================
// tb_pqc_kyber_decrypt_axi.v — Kyber-768 Decrypt qua AXI4-Lite (pqc_top, op=2)
//   - CTRL op=2 (không seed)
//   - nạp s_hat[0..2]->slot0..2, u[0..2]->slot3..5, v->slot6 qua MEM
//   - START -> poll done -> đọc m_poly (slot9), Compress_1 -> khôi phục 32B message
//     so với dec_expected_msg (round-trip giải mã thật).
// Chạy từ tb/axi.
// ============================================================================
module tb_pqc_kyber_decrypt_axi;
    localparam CLK=10;
    localparam Q=3329;
    localparam A_CTRL=8'h00, A_STATUS=8'h04, A_SEEDA=8'h08, A_SEEDD=8'h0C,
               A_MEMADDR=8'h10, A_MEMWD=8'h14, A_MEMRD=8'h18;
    localparam [4:0] SL_S=5'd0, SL_U=5'd3, SL_V=5'd6, SL_M=5'd9;

    reg clk=0; always #(CLK/2) clk=~clk;
    reg resetn;
    reg [7:0] awaddr; reg awvalid; wire awready;
    reg [31:0] wdata; reg [3:0] wstrb; reg wvalid; wire wready;
    wire [1:0] bresp; wire bvalid; reg bready;
    reg [7:0] araddr; reg arvalid; wire arready;
    wire [31:0] rdata; wire [1:0] rresp; wire rvalid; reg rready;

    pqc_top #(.ADDR_W(8)) dut (
        .clk(clk), .resetn(resetn),
        .s_awaddr(awaddr), .s_awvalid(awvalid), .s_awready(awready),
        .s_wdata(wdata), .s_wstrb(wstrb), .s_wvalid(wvalid), .s_wready(wready),
        .s_bresp(bresp), .s_bvalid(bvalid), .s_bready(bready),
        .s_araddr(araddr), .s_arvalid(arvalid), .s_arready(arready),
        .s_rdata(rdata), .s_rresp(rresp), .s_rvalid(rvalid), .s_rready(rready)
    );

    task axi_wr(input [7:0] a, input [31:0] d); begin
        @(posedge clk); awaddr<=a; awvalid<=1; wdata<=d; wstrb<=4'hF; wvalid<=1;
        @(posedge clk); while(!(awready&&wready)) @(posedge clk);
        awvalid<=0; wvalid<=0; bready<=1;
        @(posedge clk); while(!bvalid) @(posedge clk);
        @(posedge clk); bready<=0;
    end endtask
    task axi_rd(input [7:0] a, output [31:0] d); begin
        @(posedge clk); araddr<=a; arvalid<=1;
        @(posedge clk); while(!arready) @(posedge clk);
        arvalid<=0; rready<=1;
        @(posedge clk); while(!rvalid) @(posedge clk);
        d=rdata; @(posedge clk); rready<=0;
    end endtask

    reg [22:0] sh[0:2][0:255], uu[0:2][0:255], vv[0:255], tmp[0:255];
    reg [31:0] exp_msg[0:7], rec_msg[0:7];
    integer i, cpk, c, polls, errors, total_err, bi; reg [31:0] rv; reg bit_val;

    task load_slot(input [4:0] slot); begin
        axi_wr(A_MEMADDR, slot*256);
        for (c=0;c<256;c=c+1) axi_wr(A_MEMWD, {9'd0, tmp[c]});
    end endtask

    `define LD(F,D) $readmemh(F,tmp); for(cpk=0;cpk<256;cpk=cpk+1) D[cpk]=tmp[cpk];
    initial begin
        `LD("../ctrl/vectors/dec_s_hat_0.hex",sh[0]) `LD("../ctrl/vectors/dec_s_hat_1.hex",sh[1])
        `LD("../ctrl/vectors/dec_s_hat_2.hex",sh[2])
        `LD("../ctrl/vectors/dec_u_0.hex",uu[0]) `LD("../ctrl/vectors/dec_u_1.hex",uu[1])
        `LD("../ctrl/vectors/dec_u_2.hex",uu[2])
        `LD("../ctrl/vectors/dec_v.hex",vv)
        $readmemh("../ctrl/vectors/dec_expected_msg.hex", exp_msg);

        resetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; total_err=0;
        repeat(8) @(posedge clk); resetn=1; repeat(4) @(posedge clk);

        $display("===== PQC AXI test: Kyber-768 Decrypt =====");
        axi_wr(A_CTRL, (2<<4));                         // op=2
        for (i=0;i<3;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=sh[i][cpk]; load_slot(SL_S+i[4:0]); end
        for (i=0;i<3;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=uu[i][cpk]; load_slot(SL_U+i[4:0]); end
        for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=vv[cpk]; load_slot(SL_V);
        $display("[%0t] loaded s_hat + u + v", $time);
        axi_wr(A_CTRL, (2<<4)|1);                       // START
        $display("[%0t] started KyberDecrypt", $time);

        polls=0; rv=0;
        while(!rv[1]) begin axi_rd(A_STATUS, rv); polls=polls+1;
            if(polls>5000000) begin $display("TIMEOUT"); $finish; end end
        $display("[%0t] DONE status=%08h polls=%0d", $time, rv, polls);

        // đọc m_poly (slot9) + Compress_1 -> 32-byte message
        for (i=0;i<8;i=i+1) rec_msg[i]=32'd0;
        axi_wr(A_MEMADDR, SL_M*256);
        for (bi=0;bi<256;bi=bi+1) begin
            axi_rd(A_MEMRD, rv);
            bit_val = (((rv[22:0]*2) + (Q/2)) / Q) & 1;   // Compress_1(x)=round(2x/q) mod 2
            rec_msg[bi/32] = rec_msg[bi/32] | (bit_val << (bi%32));
        end
        errors=0;
        for (i=0;i<8;i=i+1) if (rec_msg[i] !== exp_msg[i]) begin
            if (errors<8) $display("    MSG word%0d got %08h exp %08h", i, rec_msg[i], exp_msg[i]);
            errors=errors+1;
        end
        if (errors==0) $display("  MESSAGE: PASS (32B message khôi phục đúng)");
        else           $display("  MESSAGE: FAIL (%0d word mismatch)", errors);
        total_err=total_err+errors;

        $display("=====================================");
        if (total_err==0) $display("  PQC AXI KYBER DECRYPT TEST PASSED");
        else              $display("  PQC AXI KYBER DECRYPT TEST FAILED (%0d)", total_err);
        $finish;
    end
    initial begin #(CLK*200000000); $display("HARD TIMEOUT"); $finish; end
endmodule
