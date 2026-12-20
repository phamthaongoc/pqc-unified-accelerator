`timescale 1ns / 1ps
// ============================================================================
// tb_pqc_kyber_encrypt_axi.v — Kyber-768 Encrypt qua AXI4-Lite (pqc_top, op=1)
//   - CTRL op=1
//   - nạp t_hat[0..2]->slot16..18, msg_poly->slot24 qua MEM
//   - nạp rho (AXI seed addr 0..7) + rseed (addr 8..15) qua SEED
//   - START -> poll done -> đọc u[0..2] (slot20..22) + v (slot23) so golden
// Chạy từ tb/axi.
// ============================================================================
module tb_pqc_kyber_encrypt_axi;
    localparam CLK=10;
    localparam A_CTRL=8'h00, A_STATUS=8'h04, A_SEEDA=8'h08, A_SEEDD=8'h0C,
               A_MEMADDR=8'h10, A_MEMWD=8'h14, A_MEMRD=8'h18;
    localparam [4:0] SL_T=5'd16, SL_MSG=5'd24, SL_U=5'd20, SL_V=5'd23;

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

    reg [22:0] th[0:2][0:255], msg[0:255], gu[0:2][0:255], gv[0:255], tmp[0:255];
    reg [31:0] rho_w[0:7], rseed_w[0:7];
    integer i, cpk, c, polls, errors, total_err; reg [31:0] rv;

    task load_slot(input [4:0] slot); begin
        axi_wr(A_MEMADDR, slot*256);
        for (c=0;c<256;c=c+1) axi_wr(A_MEMWD, {9'd0, tmp[c]});
    end endtask
    task check_slot(input [4:0] slot, input [8*8-1:0] nm); begin
        axi_wr(A_MEMADDR, slot*256); errors=0;
        for (c=0;c<256;c=c+1) begin
            axi_rd(A_MEMRD, rv);
            if (rv[22:0] !== tmp[c]) begin
                if (errors<4) $display("    %0s[%0d] got %06h exp %06h", nm, c, rv[22:0], tmp[c]);
                errors=errors+1;
            end
        end
        if (errors==0) $display("    %0s: PASS (256 match)", nm);
        else           $display("    %0s: FAIL (%0d mismatch)", nm, errors);
        total_err=total_err+errors;
    end endtask

    `define LD(F,D) $readmemh(F,tmp); for(cpk=0;cpk<256;cpk=cpk+1) D[cpk]=tmp[cpk];
    initial begin
        `LD("../ctrl/vectors/enc_t_hat_0.hex",th[0]) `LD("../ctrl/vectors/enc_t_hat_1.hex",th[1])
        `LD("../ctrl/vectors/enc_t_hat_2.hex",th[2])
        `LD("../ctrl/vectors/enc_msg_poly.hex",msg)
        `LD("../ctrl/vectors/enc_expected_u_0.hex",gu[0]) `LD("../ctrl/vectors/enc_expected_u_1.hex",gu[1])
        `LD("../ctrl/vectors/enc_expected_u_2.hex",gu[2])
        `LD("../ctrl/vectors/enc_expected_v.hex",gv)
        $readmemh("../ctrl/vectors/enc_rho.hex",   rho_w);
        $readmemh("../ctrl/vectors/enc_rseed.hex", rseed_w);

        resetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; total_err=0;
        repeat(8) @(posedge clk); resetn=1; repeat(4) @(posedge clk);

        $display("===== PQC AXI test: Kyber-768 Encrypt =====");
        axi_wr(A_CTRL, (1<<4));                         // op=1
        for (i=0;i<3;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=th[i][cpk]; load_slot(SL_T+i[4:0]); end
        for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=msg[cpk]; load_slot(SL_MSG);
        $display("[%0t] loaded t_hat + msg", $time);
        for (i=0;i<8;i=i+1) begin axi_wr(A_SEEDA, i);    axi_wr(A_SEEDD, rho_w[i]);   end
        for (i=0;i<8;i=i+1) begin axi_wr(A_SEEDA, 8+i);  axi_wr(A_SEEDD, rseed_w[i]); end
        $display("[%0t] loaded rho + rseed", $time);
        axi_wr(A_CTRL, (1<<4)|1);                       // START
        $display("[%0t] started KyberEncrypt", $time);

        polls=0; rv=0;
        while(!rv[1]) begin axi_rd(A_STATUS, rv); polls=polls+1;
            if(polls>5000000) begin $display("TIMEOUT"); $finish; end end
        $display("[%0t] DONE status=%08h polls=%0d", $time, rv, polls);

        $display("  check u (ciphertext part1, slot20..22):");
        for (i=0;i<3;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=gu[i][cpk];
            check_slot(SL_U+i[4:0], {"u",8'h30+i[7:0]});
        end
        $display("  check v (ciphertext part2, slot23):");
        for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=gv[cpk]; check_slot(SL_V, "v ");

        $display("=====================================");
        if (total_err==0) $display("  PQC AXI KYBER ENCRYPT TEST PASSED");
        else              $display("  PQC AXI KYBER ENCRYPT TEST FAILED (%0d)", total_err);
        $finish;
    end
    initial begin #(64'd3000000000); $display("HARD TIMEOUT"); $finish; end  // 64-bit: tranh tran 32-bit (3e9 ns)
endmodule
