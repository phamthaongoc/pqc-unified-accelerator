`timescale 1ns / 1ps
// ============================================================================
// tb_dil_verify.v — Dilithium-3 (ML-DSA-65) Verify end-to-end testbench
// Harness: unified_top (datapath) + dil_verify_ctrl
//   preload z[0..4]->0..4, t1d[0..5]->5..10, h[0..5]->17..22
//   load rho(0..7), mu(8..23), c_tilde(24..35) via seed
//   start, wait done; check accept==1 and c_tilde' == golden
// ============================================================================
module tb_dil_verify;
    localparam CLK=10, TIMEOUT=60_000_000;
    localparam [4:0] SL_Z=0, SL_T1=5, SL_W=11, SL_H=17, SL_CHAT=23;

    reg clk=0, rst_n; always #(CLK/2) clk=~clk;
    reg start; wire busy, done, accept;
    reg seed_wr; reg [5:0] seed_addr; reg [31:0] seed_data;

    // ctrl<->dut wires
    wire [1:0] w_kf; wire w_ks; wire [31:0] w_kd; wire w_kdv,w_kdl; wire [1:0] w_kdn; wire w_kon;
    wire w_kdr,w_kb; wire [31:0] w_kdo; wire w_kov;
    wire [2:0] w_sm; wire w_sst,w_ses; wire [31:0] w_sdin; wire w_sdv;
    wire w_sb,w_sd,w_sdn; wire [22:0] w_sc; wire w_scv; wire [7:0] w_sci;
    wire w_cra_en,w_cra_we; wire [12:0] w_cra_a; wire [22:0] w_cra_d;
    wire w_crb_en,w_crb_we; wire [12:0] w_crb_a; wire [22:0] w_crb_d;
    wire w_a_rd, w_b_rd; // placeholder
    wire w_bs,w_bc_s; wire [1:0] w_bc; wire w_bam; wire [4:0] w_bpid; wire w_bb,w_bd;
    wire w_nm; wire [1:0] w_no; wire w_ns,w_nd;
    wire w_as,w_aam; wire [1:0] w_ao; wire [4:0] w_aa,w_ab,w_ad; wire w_ab_busy,w_adone;
    wire [22:0] pram_a_rd, pram_b_rd;

    // Port A mux: preload (tb) vs ctrl
    reg tb_a_en,tb_a_we; reg [12:0] tb_a_addr; reg [22:0] tb_a_wd;
    wire mA_en = busy ? w_cra_en : tb_a_en;
    wire mA_we = busy ? w_cra_we : tb_a_we;
    wire [12:0] mA_a = busy ? w_cra_a : tb_a_addr;
    wire [22:0] mA_d = busy ? w_cra_d : tb_a_wd;
    // Port B mux: ctrl vs tb readback
    reg tb_b_en; reg [12:0] tb_b_addr;
    wire mB_en = busy ? w_crb_en : tb_b_en;
    wire mB_we = busy ? w_crb_we : 1'b0;
    wire [12:0] mB_a = busy ? w_crb_a : tb_b_addr;
    wire [22:0] mB_d = busy ? w_crb_d : 23'd0;

    unified_top dut (
        .clk(clk), .rst_n(rst_n),
        .pram_ext_a_en(mA_en), .pram_ext_a_we(mA_we), .pram_ext_a_addr(mA_a),
        .pram_ext_a_wdata(mA_d), .pram_ext_a_rdata(pram_a_rd),
        .pram_ext_b_en(mB_en), .pram_ext_b_we(mB_we), .pram_ext_b_addr(mB_a),
        .pram_ext_b_wdata(mB_d), .pram_ext_b_rdata(pram_b_rd),
        .alu_start(w_as), .alu_algo_mode(w_aam), .alu_op(w_ao),
        .alu_poly_a_id(w_aa), .alu_poly_b_id(w_ab), .alu_poly_dst_id(w_ad),
        .alu_busy(w_ab_busy), .alu_done(w_adone),
        .round_start(1'b0), .round_mode(3'd0), .round_busy(), .round_done(),
        .round_din(23'd0), .round_din_valid(1'b0), .round_din_next(),
        .round_din2(23'd0), .round_dout(), .round_dout_valid(),
        .round_r0_phase(), .round_coeff_idx(),
        .brg_start(w_bs), .brg_cmd(w_bc), .brg_algo_mode(w_bam), .brg_poly_id(w_bpid),
        .brg_busy(w_bb), .brg_done(w_bd),
        .ntt_mode(w_nm), .ntt_op(w_no), .ntt_start(w_ns), .ntt_done(w_nd),
        .ext_we(1'b0), .ext_sel(1'b0), .ext_addr(8'd0), .ext_wdata(32'sd0), .ext_rdata(),
        .keccak_func(w_kf), .keccak_start(w_ks), .keccak_busy(w_kb),
        .keccak_din(w_kd), .keccak_din_valid(w_kdv), .keccak_din_ready(w_kdr),
        .keccak_din_last(w_kdl), .keccak_din_num(w_kdn),
        .keccak_dout(w_kdo), .keccak_dout_valid(w_kov), .keccak_dout_next(w_kon),
        .sample_mode(w_sm), .sample_start(w_sst), .sample_eta_sel(w_ses),
        .sample_busy(w_sb), .sample_done(w_sd), .sample_din(w_sdin),
        .sample_din_valid(w_sdv), .sample_din_next(w_sdn),
        .sample_coeff(w_sc), .sample_coeff_valid(w_scv), .sample_coeff_idx(w_sci),
        .codec_mode(2'd0), .codec_start(1'b0), .codec_busy(), .codec_done(),
        .codec_ky_d(4'd0), .codec_ky_decomp(1'b0), .codec_dil_mode(3'd0),
        .codec_dil_decode(1'b0), .codec_bit_width(5'd0), .codec_num_coeffs(9'd0),
        .codec_coeff_in(23'd0), .codec_coeff_in_valid(1'b0), .codec_coeff_in_next(),
        .codec_coeff_out(), .codec_coeff_out_valid(), .codec_coeff_idx(),
        .codec_word_in(32'd0), .codec_word_in_valid(1'b0), .codec_word_in_next(),
        .codec_word_out(), .codec_word_out_valid()
    );

    dil_verify_ctrl ctrl (
        .clk(clk), .rst_n(rst_n), .start(start), .busy(busy), .done(done), .accept(accept),
        .seed_wr(seed_wr), .seed_addr(seed_addr), .seed_data(seed_data),
        .kec_func(w_kf), .kec_start(w_ks), .kec_din(w_kd), .kec_din_valid(w_kdv),
        .kec_din_last(w_kdl), .kec_din_num(w_kdn), .kec_dout_next(w_kon),
        .sample_mode(w_sm), .sample_start(w_sst), .sample_eta_sel(w_ses),
        .sample_din(w_sdin), .sample_din_valid(w_sdv),
        .ram_a_en(w_cra_en), .ram_a_we(w_cra_we), .ram_a_addr(w_cra_a), .ram_a_wdata(w_cra_d),
        .ram_b_en(w_crb_en), .ram_b_we(w_crb_we), .ram_b_addr(w_crb_a), .ram_b_wdata(w_crb_d),
        .brg_start(w_bs), .brg_cmd(w_bc), .brg_algo_mode(w_bam), .brg_poly_id(w_bpid),
        .ntt_mode(w_nm), .ntt_op(w_no), .ntt_start(w_ns),
        .alu_start(w_as), .alu_algo_mode(w_aam), .alu_op(w_ao),
        .alu_poly_a_id(w_aa), .alu_poly_b_id(w_ab), .alu_poly_dst_id(w_ad),
        .kec_din_ready(w_kdr), .kec_busy(w_kb), .kec_dout(w_kdo), .kec_dout_valid(w_kov),
        .sample_busy_in(w_sb), .sample_done_in(w_sd), .sample_din_next_in(w_sdn),
        .sample_coeff_in(w_sc), .sample_coeff_valid_in(w_scv), .sample_coeff_idx_in(w_sci),
        .brg_busy(w_bb), .brg_done(w_bd), .ntt_done(w_nd),
        .alu_busy(w_ab_busy), .alu_done(w_adone),
        .ram_a_rdata(pram_a_rd), .ram_b_rdata(pram_b_rd)
    );

    reg [31:0] rho_w[0:7], mu_w[0:15], ct_w[0:11];
    reg [22:0] z_mem[0:4][0:255], t1_mem[0:5][0:255], h_mem[0:5][0:255];
    reg [22:0] expected[0:255], tmpbuf[0:255];
    reg [31:0] ct2_g[0:11];
    integer cycle_cnt, errors, total_errors, i, j, cpk, test_num;
    reg [22:0] readback;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) cycle_cnt<=0; else cycle_cnt<=cycle_cnt+1;
    always @(posedge clk) if (rst_n && cycle_cnt%20000==0)
        $display("[hb] cyc=%0d st=%0d i=%0d j=%0d busy=%b done=%b acc=%b",
                 cycle_cnt, ctrl.state, ctrl.cnt_i, ctrl.cnt_j, busy, done, accept);

    task preload; input [4:0] slot; input integer which; input integer idx;
        integer k; begin
            for (k=0;k<256;k=k+1) begin
                @(posedge clk); tb_a_en<=1; tb_a_we<=1; tb_a_addr<={slot,k[7:0]};
                tb_a_wd <= (which==0)? z_mem[idx][k] : (which==1)? t1_mem[idx][k] : h_mem[idx][k];
            end
            @(posedge clk); tb_a_en<=0; tb_a_we<=0;
        end
    endtask

    task read_b; input [4:0] slot; input [7:0] idx; begin
        @(posedge clk); tb_b_en<=1; tb_b_addr<={slot,idx};
        @(posedge clk); @(posedge clk); readback=pram_b_rd; tb_b_en<=0;
    end endtask

    task vslot; input [4:0] slot; integer vi; begin
        errors=0;
        for (vi=0;vi<256;vi=vi+1) begin
            read_b(slot, vi[7:0]);
            if (readback!==expected[vi]) begin
                if (errors<6) $display("    MISMATCH[%0d] got %06h exp %06h", vi, readback, expected[vi]);
                errors=errors+1;
            end
        end
        if (errors==0) $display("    PASS (256 match)"); else $display("    FAIL (%0d)", errors);
    end endtask

    initial begin
        $readmemh("vectors/ver_rho.hex", rho_w);
        $readmemh("vectors/ver_mu.hex", mu_w);
        $readmemh("vectors/ver_ctilde.hex", ct_w);
        $readmemh("vectors/ver_exp_ctilde2.hex", ct2_g);
        `define LD(F,D) $readmemh(F,tmpbuf); for(cpk=0;cpk<256;cpk=cpk+1) D[cpk]=tmpbuf[cpk];
        `LD("vectors/ver_z_0.hex",z_mem[0]) `LD("vectors/ver_z_1.hex",z_mem[1])
        `LD("vectors/ver_z_2.hex",z_mem[2]) `LD("vectors/ver_z_3.hex",z_mem[3]) `LD("vectors/ver_z_4.hex",z_mem[4])
        `LD("vectors/ver_t1d_0.hex",t1_mem[0]) `LD("vectors/ver_t1d_1.hex",t1_mem[1])
        `LD("vectors/ver_t1d_2.hex",t1_mem[2]) `LD("vectors/ver_t1d_3.hex",t1_mem[3])
        `LD("vectors/ver_t1d_4.hex",t1_mem[4]) `LD("vectors/ver_t1d_5.hex",t1_mem[5])
        `LD("vectors/ver_h_0.hex",h_mem[0]) `LD("vectors/ver_h_1.hex",h_mem[1])
        `LD("vectors/ver_h_2.hex",h_mem[2]) `LD("vectors/ver_h_3.hex",h_mem[3])
        `LD("vectors/ver_h_4.hex",h_mem[4]) `LD("vectors/ver_h_5.hex",h_mem[5])

        if ($test$plusargs("TAMPER")) begin
            ct_w[0] = ct_w[0] ^ 32'h1;   // corrupt input c_tilde -> expect reject
            $display("** TAMPER mode: corrupted c_tilde[0], expect accept=0 **");
        end
        rst_n=0; start=0; seed_wr=0; seed_addr=0; seed_data=0;
        tb_a_en=0; tb_a_we=0; tb_a_addr=0; tb_a_wd=0; tb_b_en=0; tb_b_addr=0;
        total_errors=0; test_num=0;
        repeat(5) @(posedge clk); rst_n=1; repeat(3) @(posedge clk);
        $display("========== Dilithium-3 Verify testbench ==========");

        // preload
        $display("[%0t] preload z/t1d/h...", $time);
        for (i=0;i<5;i=i+1) preload(SL_Z+i[4:0], 0, i);
        for (i=0;i<6;i=i+1) preload(SL_T1+i[4:0], 1, i);
        for (i=0;i<6;i=i+1) preload(SL_H+i[4:0], 2, i);

        // seed: rho(0..7), mu(8..23), c_tilde(24..35)
        $display("[%0t] load rho/mu/c_tilde...", $time);
        for (i=0;i<8;i=i+1)  begin @(posedge clk); seed_wr<=1; seed_addr<=i[5:0];        seed_data<=rho_w[i]; end
        for (i=0;i<16;i=i+1) begin @(posedge clk); seed_wr<=1; seed_addr<=6'd8+i[5:0];   seed_data<=mu_w[i];  end
        for (i=0;i<12;i=i+1) begin @(posedge clk); seed_wr<=1; seed_addr<=6'd24+i[5:0];  seed_data<=ct_w[i];  end
        @(posedge clk); seed_wr<=0; repeat(2) @(posedge clk);

        $display("[%0t] start Verify...", $time);
        @(posedge clk); start<=1; @(posedge clk); start<=0;

        fork
            begin:wd @(posedge done); $display("[%0t] DONE %0d cyc, accept=%b", $time, cycle_cnt, accept); end
            begin:to repeat(TIMEOUT) @(posedge clk); $display("TIMEOUT"); total_errors=total_errors+1; disable wd; end
        join_any
        disable to;
        if (total_errors>0) begin $display("FAIL(timeout)"); $finish; end
        repeat(5) @(posedge clk);

        // c_hat check (slot 23)
        $display("[%0t] intermediate: c_hat (slot 23)", $time);
        $readmemh("vectors/ver_dbg_chat.hex", expected); vslot(SL_CHAT);
        // w1' check (slots 11..16)
        for (j=0;j<6;j=j+1) begin
            $display("[%0t] intermediate: w1'[%0d] (slot %0d)", $time, j, SL_W+j);
            $readmemh(j==0?"vectors/ver_dbg_w1p_0.hex":j==1?"vectors/ver_dbg_w1p_1.hex":
                      j==2?"vectors/ver_dbg_w1p_2.hex":j==3?"vectors/ver_dbg_w1p_3.hex":
                      j==4?"vectors/ver_dbg_w1p_4.hex":"vectors/ver_dbg_w1p_5.hex", expected);
            vslot(SL_W+j[4:0]);
        end

        // c_tilde' compare (ctrl.ctilde2 vs golden) — only meaningful for untampered input
        if (!$test$plusargs("TAMPER")) begin
            test_num=test_num+1;
            $display("[%0t] Test %0d: c_tilde' (12 words)", $time, test_num);
            errors=0;
            for (i=0;i<12;i=i+1) if (ctrl.ctilde2[i]!==ct2_g[i]) begin
                $display("    CT2[%0d] got %08h exp %08h", i, ctrl.ctilde2[i], ct2_g[i]); errors=errors+1; end
            if (errors==0) $display("    PASS"); else $display("    FAIL(%0d)", errors);
            total_errors=total_errors+errors;
        end

        // accept (expect 0 under TAMPER, else 1)
        test_num=test_num+1;
        if ($test$plusargs("TAMPER")) begin
            $display("[%0t] Test %0d: accept=%b (expect 0, tampered)", $time, test_num, accept);
            if (accept!==1'b0) begin $display("    FAIL (should reject!)"); total_errors=total_errors+1; end else $display("    PASS (correctly rejected)");
        end else begin
            $display("[%0t] Test %0d: accept=%b (expect 1)", $time, test_num, accept);
            if (accept!==1'b1) begin $display("    FAIL"); total_errors=total_errors+1; end else $display("    PASS");
        end

        $display("==========================================================");
        if (total_errors==0) $display("  ALL VERIFY TESTS PASSED (%0d cyc)", cycle_cnt);
        else                 $display("  VERIFY FAILED: %0d errors", total_errors);
        $finish;
    end
    initial begin #(CLK*TIMEOUT*2); $display("HARD TIMEOUT"); $finish; end
endmodule
