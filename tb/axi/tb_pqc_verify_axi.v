`timescale 1ns / 1ps
// ============================================================================
// tb_pqc_verify_axi.v  —  Test pqc_top qua AXI4-Lite (Dilithium Verify e2e)
//   - CTRL op=5 (DilVerify)
//   - nạp z[0..4]->slot0..4, t1d[0..5]->slot5..10, h[0..5]->slot17..22 qua MEM
//   - nạp rho(0..7), mu(8..23), c_tilde(24..35) qua SEED
//   - START, poll STATUS tới done, kiểm accept (bit2)
//   - +TAMPER: hỏng c_tilde[0] -> kỳ vọng accept=0
// Chạy từ tb/axi (đường dẫn vector '../ctrl/vectors/...').
// ============================================================================
module tb_pqc_verify_axi;
    localparam CLK=10;
    localparam A_CTRL=8'h00, A_STATUS=8'h04, A_SEEDA=8'h08, A_SEEDD=8'h0C,
               A_MEMADDR=8'h10, A_MEMWD=8'h14, A_MEMRD=8'h18;

    // slot map (khớp dil_verify_ctrl)
    localparam [4:0] SL_Z=5'd0, SL_T1=5'd5, SL_H=5'd17;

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

    // ---- vectors ----
    reg [22:0] z_mem   [0:4][0:255];
    reg [22:0] t1_mem  [0:5][0:255];
    reg [22:0] h_mem   [0:5][0:255];
    reg [22:0] curbuf  [0:255];       // buffer dung chung cho load_poly

    // nạp 1 đa thức (256 coeff) tu curbuf vao slot qua MEM_ADDR + MEM_WDATA (auto-inc)
    integer c;
    task load_poly(input [4:0] slot);
    begin
        axi_wr(A_MEMADDR, slot*256);
        for (c=0;c<256;c=c+1) axi_wr(A_MEMWD, {9'd0, curbuf[c]});
    end endtask
    reg [31:0] rho_w[0:7], mu_w[0:15], ct_w[0:11];
    reg [31:0] tmpbuf[0:255];
    integer i, cpk, polls; reg [31:0] rv;
    reg tamper;

    `define LD(F,D) $readmemh(F,tmpbuf); for(cpk=0;cpk<256;cpk=cpk+1) D[cpk]=tmpbuf[cpk][22:0];

    initial begin
        tamper = $test$plusargs("TAMPER");

        `LD("../ctrl/vectors/ver_z_0.hex",   z_mem[0])  `LD("../ctrl/vectors/ver_z_1.hex", z_mem[1])
        `LD("../ctrl/vectors/ver_z_2.hex",   z_mem[2])  `LD("../ctrl/vectors/ver_z_3.hex", z_mem[3])
        `LD("../ctrl/vectors/ver_z_4.hex",   z_mem[4])
        `LD("../ctrl/vectors/ver_t1d_0.hex", t1_mem[0]) `LD("../ctrl/vectors/ver_t1d_1.hex", t1_mem[1])
        `LD("../ctrl/vectors/ver_t1d_2.hex", t1_mem[2]) `LD("../ctrl/vectors/ver_t1d_3.hex", t1_mem[3])
        `LD("../ctrl/vectors/ver_t1d_4.hex", t1_mem[4]) `LD("../ctrl/vectors/ver_t1d_5.hex", t1_mem[5])
        `LD("../ctrl/vectors/ver_h_0.hex",   h_mem[0])  `LD("../ctrl/vectors/ver_h_1.hex", h_mem[1])
        `LD("../ctrl/vectors/ver_h_2.hex",   h_mem[2])  `LD("../ctrl/vectors/ver_h_3.hex", h_mem[3])
        `LD("../ctrl/vectors/ver_h_4.hex",   h_mem[4])  `LD("../ctrl/vectors/ver_h_5.hex", h_mem[5])
        $readmemh("../ctrl/vectors/ver_rho.hex",    rho_w);
        $readmemh("../ctrl/vectors/ver_mu.hex",     mu_w);
        $readmemh("../ctrl/vectors/ver_ctilde.hex", ct_w);

        resetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0;
        repeat(8) @(posedge clk);
        resetn=1; repeat(4) @(posedge clk);

        $display("===== PQC AXI test: Dilithium Verify%s =====", tamper?" (TAMPER)":"");
        if (tamper) begin ct_w[0] = ct_w[0] ^ 32'h1;
            $display("** TAMPER: hong c_tilde[0], ky vong accept=0 **"); end

        // 1) chon op=5 truoc khi nap du lieu
        axi_wr(A_CTRL, (5<<4));

        // 2) nap z / t1d / h qua MEM
        for (i=0;i<5;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=z_mem[i][cpk];  load_poly(SL_Z +i[4:0]); end
        for (i=0;i<6;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=t1_mem[i][cpk]; load_poly(SL_T1+i[4:0]); end
        for (i=0;i<6;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=h_mem[i][cpk];  load_poly(SL_H +i[4:0]); end
        $display("[%0t] loaded z/t1d/h", $time);

        // 3) seed: rho(0..7), mu(8..23), c_tilde(24..35)
        for (i=0;i<8;i=i+1)  begin axi_wr(A_SEEDA, i);      axi_wr(A_SEEDD, rho_w[i]); end
        for (i=0;i<16;i=i+1) begin axi_wr(A_SEEDA, 8+i);    axi_wr(A_SEEDD, mu_w[i]);  end
        for (i=0;i<12;i=i+1) begin axi_wr(A_SEEDA, 24+i);   axi_wr(A_SEEDD, ct_w[i]);  end
        $display("[%0t] loaded rho/mu/c_tilde", $time);

        // 4) START op=5
        axi_wr(A_CTRL, (5<<4)|1);
        $display("[%0t] started DilVerify", $time);

        // 5) poll STATUS toi done
        polls=0; rv=0;
        while(!rv[1]) begin axi_rd(A_STATUS, rv); polls=polls+1;
            if(polls>5000000) begin $display("TIMEOUT"); $finish; end end
        $display("[%0t] DONE status=%08h polls=%0d  (done=%b accept=%b)",
                 $time, rv, polls, rv[1], rv[2]);

        // 6) kiem ket qua
        if (!tamper) begin
            if (rv[2]) $display("  VERIFY ACCEPT: PASS (chu ky hop le duoc chap nhan)");
            else       $display("  VERIFY ACCEPT: FAIL (dang le accept=1)");
        end else begin
            if (!rv[2]) $display("  VERIFY REJECT: PASS (chu ky hong bi tu choi)");
            else        $display("  VERIFY REJECT: FAIL (dang le accept=0)");
        end
        $display("=====================================");
        $finish;
    end

    initial begin #(64'd5000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
