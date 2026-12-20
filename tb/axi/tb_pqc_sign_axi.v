`timescale 1ns / 1ps
// ============================================================================
// tb_pqc_sign_axi.v  —  Test pqc_top qua AXI4-Lite (Dilithium Sign e2e)
//   - CTRL op=4 (DilSign)
//   - nạp s1[0..4]->slot0..4, s2[0..5]->slot5..10, t0[0..5]->slot11..16 qua MEM
//   - nạp rho(0..7), K(8..15), rnd(16..23), mu(24..39) qua SEED
//   - START, poll STATUS tới done, kiểm sign_valid + rejected
//   - đọc z[0..4] (slot17..21) qua MEM so khớp golden
//   - đọc c_tilde[0..11] qua CTILDE_ADDR/DATA so khớp golden
//   - đọc hint_total (STATUS[15:8])
// Message golden chọn sao cho kappa=0 (1 vòng, không reject).
// Chạy từ tb/axi (đường dẫn vector '../ctrl/vectors/...').
// ============================================================================
module tb_pqc_sign_axi;
    localparam CLK=10;
    localparam A_CTRL=8'h00, A_STATUS=8'h04, A_SEEDA=8'h08, A_SEEDD=8'h0C,
               A_MEMADDR=8'h10, A_MEMWD=8'h14, A_MEMRD=8'h18,
               A_CTADDR=8'h1C, A_CTDATA=8'h20;

    // slot map (khớp dil_sign_ctrl)
    localparam [4:0] SL_S1=5'd0, SL_S2=5'd5, SL_T0=5'd11, SL_Z=5'd17;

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
    reg [22:0] s1_mem[0:4][0:255], s2_mem[0:5][0:255], t0_mem[0:5][0:255];
    reg [22:0] z_exp [0:4][0:255];
    reg [31:0] rho_w[0:7], K_w[0:7], rnd_w[0:7], mu_w[0:15], ct_exp[0:11];
    reg [22:0] curbuf[0:255];
    reg [31:0] tmp[0:255];
    integer i, cpk, c, polls, errors, total_err; reg [31:0] rv;

    // nạp 1 đa thức từ curbuf vào slot qua MEM (auto-inc)
    task load_poly(input [4:0] slot);
    begin
        axi_wr(A_MEMADDR, slot*256);
        for (c=0;c<256;c=c+1) axi_wr(A_MEMWD, {9'd0, curbuf[c]});
    end endtask

    // đọc + so khớp 1 đa thức ở slot với golden trong curbuf
    task check_poly(input [4:0] slot, input [8*8-1:0] nm);
    begin
        axi_wr(A_MEMADDR, slot*256);
        errors=0;
        for (c=0;c<256;c=c+1) begin
            axi_rd(A_MEMRD, rv);
            if (rv[22:0] !== curbuf[c]) begin
                if (errors<6) $display("    %0s[%0d] got %06h exp %06h", nm, c, rv[22:0], curbuf[c]);
                errors=errors+1;
            end
        end
        if (errors==0) $display("    %0s: PASS (256 match)", nm);
        else           $display("    %0s: FAIL (%0d mismatch)", nm, errors);
        total_err=total_err+errors;
    end endtask

    `define LD(F,D) $readmemh(F,tmp); for(cpk=0;cpk<256;cpk=cpk+1) D[cpk]=tmp[cpk][22:0];

    initial begin
        `LD("../ctrl/vectors/sign_s1_0.hex",s1_mem[0]) `LD("../ctrl/vectors/sign_s1_1.hex",s1_mem[1])
        `LD("../ctrl/vectors/sign_s1_2.hex",s1_mem[2]) `LD("../ctrl/vectors/sign_s1_3.hex",s1_mem[3])
        `LD("../ctrl/vectors/sign_s1_4.hex",s1_mem[4])
        `LD("../ctrl/vectors/sign_s2_0.hex",s2_mem[0]) `LD("../ctrl/vectors/sign_s2_1.hex",s2_mem[1])
        `LD("../ctrl/vectors/sign_s2_2.hex",s2_mem[2]) `LD("../ctrl/vectors/sign_s2_3.hex",s2_mem[3])
        `LD("../ctrl/vectors/sign_s2_4.hex",s2_mem[4]) `LD("../ctrl/vectors/sign_s2_5.hex",s2_mem[5])
        `LD("../ctrl/vectors/sign_t0_0.hex",t0_mem[0]) `LD("../ctrl/vectors/sign_t0_1.hex",t0_mem[1])
        `LD("../ctrl/vectors/sign_t0_2.hex",t0_mem[2]) `LD("../ctrl/vectors/sign_t0_3.hex",t0_mem[3])
        `LD("../ctrl/vectors/sign_t0_4.hex",t0_mem[4]) `LD("../ctrl/vectors/sign_t0_5.hex",t0_mem[5])
        `LD("../ctrl/vectors/sign_exp_z_0.hex",z_exp[0]) `LD("../ctrl/vectors/sign_exp_z_1.hex",z_exp[1])
        `LD("../ctrl/vectors/sign_exp_z_2.hex",z_exp[2]) `LD("../ctrl/vectors/sign_exp_z_3.hex",z_exp[3])
        `LD("../ctrl/vectors/sign_exp_z_4.hex",z_exp[4])
        $readmemh("../ctrl/vectors/sign_rho.hex",   rho_w);
        $readmemh("../ctrl/vectors/sign_K.hex",     K_w);
        $readmemh("../ctrl/vectors/sign_rnd.hex",   rnd_w);
        $readmemh("../ctrl/vectors/sign_mu.hex",    mu_w);
        $readmemh("../ctrl/vectors/sign_ctilde.hex",ct_exp);

        resetn=0; awaddr=0; awvalid=0; wdata=0; wstrb=0; wvalid=0; bready=0;
        araddr=0; arvalid=0; rready=0; total_err=0;
        repeat(8) @(posedge clk); resetn=1; repeat(4) @(posedge clk);

        $display("===== PQC AXI test: Dilithium Sign =====");

        // 1) chon op=4 truoc khi nap
        axi_wr(A_CTRL, (4<<4));

        // 2) nap s1/s2/t0 qua MEM
        for (i=0;i<5;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=s1_mem[i][cpk]; load_poly(SL_S1+i[4:0]); end
        for (i=0;i<6;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=s2_mem[i][cpk]; load_poly(SL_S2+i[4:0]); end
        for (i=0;i<6;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=t0_mem[i][cpk]; load_poly(SL_T0+i[4:0]); end
        $display("[%0t] loaded s1/s2/t0", $time);

        // 3) seed: rho(0..7) K(8..15) rnd(16..23) mu(24..39)
        for (i=0;i<8;i=i+1)  begin axi_wr(A_SEEDA, i);     axi_wr(A_SEEDD, rho_w[i]); end
        for (i=0;i<8;i=i+1)  begin axi_wr(A_SEEDA, 8+i);   axi_wr(A_SEEDD, K_w[i]);   end
        for (i=0;i<8;i=i+1)  begin axi_wr(A_SEEDA, 16+i);  axi_wr(A_SEEDD, rnd_w[i]); end
        for (i=0;i<16;i=i+1) begin axi_wr(A_SEEDA, 24+i);  axi_wr(A_SEEDD, mu_w[i]);  end
        $display("[%0t] loaded rho/K/rnd/mu", $time);

        // 4) START op=4
        axi_wr(A_CTRL, (4<<4)|1);
        $display("[%0t] started DilSign", $time);

        // 5) poll STATUS toi done
        polls=0; rv=0;
        while(!rv[1]) begin axi_rd(A_STATUS, rv); polls=polls+1;
            if(polls>10000000) begin $display("TIMEOUT"); $finish; end end
        $display("[%0t] DONE status=%08h polls=%0d  (done=%b sign_valid=%b rejected=%b hint_total=%0d)",
                 $time, rv, polls, rv[1], rv[3], rv[4], rv[15:8]);

        if (!rv[3]) begin $display("  SIGN: FAIL (sign_valid=0)"); total_err=total_err+1; end
        else           $display("  sign_valid=1 OK");

        // 6) doc z[0..4] qua MEM so khop golden
        $display("[%0t] check z[0..4] via AXI MEM:", $time);
        for (i=0;i<5;i=i+1) begin
            for (cpk=0;cpk<256;cpk=cpk+1) curbuf[cpk]=z_exp[i][cpk];
            check_poly(SL_Z+i[4:0], {"z",8'h30+i[7:0]});
        end

        // 7) doc c_tilde[0..11] qua CTILDE_ADDR/DATA
        $display("[%0t] check c_tilde via AXI:", $time);
        errors=0;
        for (i=0;i<12;i=i+1) begin
            axi_wr(A_CTADDR, i);
            axi_rd(A_CTDATA, rv);
            if (rv !== ct_exp[i]) begin
                if (errors<12) $display("    c_tilde[%0d] got %08h exp %08h", i, rv, ct_exp[i]);
                errors=errors+1;
            end
        end
        if (errors==0) $display("    c_tilde: PASS (12 match)");
        else           $display("    c_tilde: FAIL (%0d mismatch)", errors);
        total_err=total_err+errors;

        $display("=====================================");
        if (total_err==0) $display("  PQC AXI SIGN TEST PASSED");
        else              $display("  PQC AXI SIGN TEST FAILED (%0d)", total_err);
        $finish;
    end

    initial begin #(64'd10000000000); $display("HARD TIMEOUT"); $finish; end
endmodule
