`timescale 1ns / 1ps
// ============================================================================
// tb_pqc_kyber_keygen_axi.v  —  Kyber-768 KeyGen qua AXI4-Lite (pqc_top, op=0)
//   - CTRL op=0 -> nạp seed(8w) qua SEED -> START -> poll done
//   - đọc t_hat[0..2] (slot15..17) + s_hat[0..2] (slot9..11) qua MEM, so golden
// Chạy từ tb/axi (vector '../ctrl/vectors/...').
// ============================================================================
module tb_pqc_kyber_keygen_axi;
    localparam CLK=10;
    localparam A_CTRL=8'h00, A_STATUS=8'h04, A_SEEDA=8'h08, A_SEEDD=8'h0C,
               A_MEMADDR=8'h10, A_MEMWD=8'h14, A_MEMRD=8'h18;
    localparam [4:0] SL_S=5'd9, SL_T=5'd15;   // s_hat 9..11, t_hat 15..17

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

    reg [31:0] seed_w[0:7];
    reg [22:0] gt[0:2][0:255], gs[0:2][0:255], tmp[0:255];
    integer i, cpk, c, polls, errors, total_err; reg [31:0] rv;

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
        $readmemh("../ctrl/vectors/seed.hex", seed_w);
        `LD("../ctrl/vectors/expected_t_hat_0.hex",gt[0]) `LD("../ctrl/vectors/expected_t_hat_1.hex",gt[1])
        `LD("../ctrl/vectors/expected_t_hat_2.hex",gt[2])
        `LD("../ctrl/vectors/expected_s_hat_0.hex",gs[0]) `LD("../ctrl/vectors/expected_s_hat_1.hex",gs[1])
        `LD("../ctrl/vectors/expected_s_hat_2.hex",gs[2])

        resetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; total_err=0;
        repeat(8) @(posedge clk); resetn=1; repeat(4) @(posedge clk);

        $display("===== PQC AXI test: Kyber-768 KeyGen =====");
        axi_wr(A_CTRL, (0<<4));                       // op=0
        for (i=0;i<8;i=i+1) begin axi_wr(A_SEEDA, i); axi_wr(A_SEEDD, seed_w[i]); end
        $display("[%0t] seed loaded", $time);
        axi_wr(A_CTRL, (0<<4)|1);                     // START
        $display("[%0t] started KyberKeyGen", $time);

        polls=0; rv=0;
        while(!rv[1]) begin axi_rd(A_STATUS, rv); polls=polls+1;
            if(polls>5000000) begin $display("TIMEOUT"); $finish; end end
        $display("[%0t] DONE status=%08h polls=%0d", $time, rv, polls);

        $display("  check t_hat (public key, slot15..17):");
        for (i=0;i<3;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=gt[i][cpk];
            check_slot(SL_T+i[4:0], {"t",8'h30+i[7:0]});
        end
        $display("  check s_hat (secret key, slot9..11):");
        for (i=0;i<3;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) tmp[cpk]=gs[i][cpk];
            check_slot(SL_S+i[4:0], {"s",8'h30+i[7:0]});
        end

        $display("=====================================");
        if (total_err==0) $display("  PQC AXI KYBER KEYGEN TEST PASSED");
        else              $display("  PQC AXI KYBER KEYGEN TEST FAILED (%0d)", total_err);
        $finish;
    end
    initial begin #(CLK*200000000); $display("HARD TIMEOUT"); $finish; end
endmodule
