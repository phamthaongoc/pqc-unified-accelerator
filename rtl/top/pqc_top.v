`timescale 1ns / 1ps
// ============================================================================
// pqc_top.v  —  Top tích hợp: AXI4-Lite + unified_top + control FSM (Dilithium)
// ============================================================================
// PS (ARM/PYNQ) điều khiển accelerator qua AXI4-Lite:
//   - nạp input (seed + đa thức) vào poly_ram khi !busy
//   - chọn thao tác (OP_SEL) + START
//   - poll STATUS tới done, đọc accept/sign_valid
//   - đọc output từ poly_ram
//
// Hỗ trợ đủ 6 thao tác qua OP_SEL:
//   0=KyberKeyGen 1=KyberEncrypt 2=KyberDecrypt 3=DilKeyGen 4=DilSign 5=DilVerify
// Tất cả dùng chung datapath (unified_top); mỗi op một FSM, mux theo op_sel.
// Kyber: sample_mode 2-bit zero-pad -> 3-bit; encrypt nạp rho(AXI seed 0..7) +
//   rseed(8..15); decrypt thuần datapath (không seed), input nạp qua MEM.
// ============================================================================
module pqc_top #(
    parameter ADDR_W = 8
)(
    input  wire              clk,
    input  wire              resetn,
    // AXI4-Lite slave
    input  wire [ADDR_W-1:0] s_awaddr,  input wire s_awvalid, output wire s_awready,
    input  wire [31:0]       s_wdata,   input wire [3:0] s_wstrb, input wire s_wvalid, output wire s_wready,
    output wire [1:0]        s_bresp,   output wire s_bvalid, input wire s_bready,
    input  wire [ADDR_W-1:0] s_araddr,  input wire s_arvalid, output wire s_arready,
    output wire [31:0]       s_rdata,   output wire [1:0] s_rresp, output wire s_rvalid, input wire s_rready
);

    // ---------------- AXI slave ----------------
    wire        start_pulse, soft_reset, seed_wr;
    wire [2:0]  op_sel;
    wire [5:0]  seed_addr;
    wire [31:0] seed_data;
    wire        mem_we, mem_rd;
    wire [12:0] mem_addr;
    wire [22:0] mem_wdata;
    wire [22:0] mem_rdata;
    wire        core_busy, core_done, core_accept, core_sign_valid, core_rejected;
    // Declared before u_axi (XSim requires declare-before-use); the two driven
    // nets are assigned lower down, once s4 / sg_* are in scope.
    wire [7:0]  core_hint_total;
    wire [3:0]  ctilde_raddr;        // axi -> sign
    wire [31:0] core_ctilde_rdata;

    axi_lite_pqc #(.ADDR_W(ADDR_W)) u_axi (
        .clk(clk), .resetn(resetn),
        .s_awaddr(s_awaddr), .s_awvalid(s_awvalid), .s_awready(s_awready),
        .s_wdata(s_wdata), .s_wstrb(s_wstrb), .s_wvalid(s_wvalid), .s_wready(s_wready),
        .s_bresp(s_bresp), .s_bvalid(s_bvalid), .s_bready(s_bready),
        .s_araddr(s_araddr), .s_arvalid(s_arvalid), .s_arready(s_arready),
        .s_rdata(s_rdata), .s_rresp(s_rresp), .s_rvalid(s_rvalid), .s_rready(s_rready),
        .start_pulse(start_pulse), .op_sel(op_sel), .soft_reset(soft_reset),
        .seed_wr(seed_wr), .seed_addr(seed_addr), .seed_data(seed_data),
        .mem_we(mem_we), .mem_rd(mem_rd), .mem_addr(mem_addr), .mem_wdata(mem_wdata),
        .mem_rdata(mem_rdata),
        .core_busy(core_busy), .core_done(core_done), .core_accept(core_accept),
        .core_sign_valid(core_sign_valid), .core_rejected(core_rejected),
        .core_hint_total(core_hint_total),
        .ctilde_raddr(ctilde_raddr), .ctilde_rdata(core_ctilde_rdata)
    );
    // core_hint_total / ctilde_raddr / core_ctilde_rdata declared above u_axi;
    // the two muxed nets are driven below (after s4 / sg_* are declared).

    wire rst_n = resetn & ~soft_reset;

    // ================= Datapath feedback (từ unified_top) =================
    wire        kec_din_ready, kec_busy, kec_dout_valid;
    wire [31:0] kec_dout;
    wire        sample_busy, sample_done, sample_din_next, sample_coeff_valid;
    wire [22:0] sample_coeff;
    wire  [7:0] sample_coeff_idx;
    wire        brg_busy, brg_done, ntt_done, alu_busy, alu_done;
    wire        round_busy, round_done, round_din_next, round_dout_valid, round_r0_phase;
    wire [22:0] round_dout;
    wire  [7:0] round_coeff_idx;
    wire [22:0] pram_a_rdata, pram_b_rdata;

    // ================= 3 control FSM Dilithium =================
    // --- KeyGen (op 3) ---
    wire kg_busy, kg_done;
    wire [1:0] kg_kf; wire kg_ks; wire [31:0] kg_kd; wire kg_kdv,kg_kdl; wire [1:0] kg_kdn; wire kg_kon;
    wire [1:0] kg_sm; wire kg_sst,kg_ses; wire [31:0] kg_sdin; wire kg_sdv;
    wire kg_rae,kg_raw; wire [12:0] kg_raa; wire [22:0] kg_rad;
    wire kg_rbe,kg_rbw; wire [12:0] kg_rba; wire [22:0] kg_rbd;
    wire kg_bs; wire [1:0] kg_bc; wire kg_bam; wire [4:0] kg_bpid;
    wire kg_nm; wire [1:0] kg_no; wire kg_ns;
    wire kg_as,kg_aam; wire [1:0] kg_ao; wire [4:0] kg_aa,kg_ab,kg_ad;
    wire kg_rs; wire [2:0] kg_rm; wire [22:0] kg_rd; wire kg_rdv;

    dil_keygen_ctrl u_kg (
        .clk(clk), .rst_n(rst_n), .start(start_pulse & (op_sel==3'd3)), .busy(kg_busy), .done(kg_done),
        .seed_wr(seed_wr & (op_sel==3'd3)), .seed_addr(seed_addr[2:0]), .seed_data(seed_data),
        .kec_func(kg_kf), .kec_start(kg_ks), .kec_din(kg_kd), .kec_din_valid(kg_kdv),
        .kec_din_last(kg_kdl), .kec_din_num(kg_kdn), .kec_dout_next(kg_kon),
        .sample_mode(kg_sm), .sample_start(kg_sst), .sample_eta_sel(kg_ses),
        .sample_din(kg_sdin), .sample_din_valid(kg_sdv),
        .ram_a_en(kg_rae), .ram_a_we(kg_raw), .ram_a_addr(kg_raa), .ram_a_wdata(kg_rad),
        .ram_b_en(kg_rbe), .ram_b_we(kg_rbw), .ram_b_addr(kg_rba), .ram_b_wdata(kg_rbd),
        .brg_start(kg_bs), .brg_cmd(kg_bc), .brg_algo_mode(kg_bam), .brg_poly_id(kg_bpid),
        .ntt_mode(kg_nm), .ntt_op(kg_no), .ntt_start(kg_ns),
        .alu_start(kg_as), .alu_algo_mode(kg_aam), .alu_op(kg_ao),
        .alu_poly_a_id(kg_aa), .alu_poly_b_id(kg_ab), .alu_poly_dst_id(kg_ad),
        .round_start(kg_rs), .round_mode(kg_rm), .round_din(kg_rd), .round_din_valid(kg_rdv),
        .kec_din_ready(kec_din_ready), .kec_busy(kec_busy), .kec_dout(kec_dout), .kec_dout_valid(kec_dout_valid),
        .sample_busy_in(sample_busy), .sample_done_in(sample_done), .sample_din_next_in(sample_din_next),
        .sample_coeff_in(sample_coeff), .sample_coeff_valid_in(sample_coeff_valid), .sample_coeff_idx_in(sample_coeff_idx),
        .brg_busy(brg_busy), .brg_done(brg_done), .ntt_done(ntt_done), .alu_busy(alu_busy), .alu_done(alu_done),
        .round_busy_in(round_busy), .round_done_in(round_done), .round_din_next_in(round_din_next),
        .round_dout_in(round_dout), .round_dout_valid_in(round_dout_valid),
        .round_r0_phase_in(round_r0_phase), .round_coeff_idx_in(round_coeff_idx),
        .ram_b_rdata(pram_b_rdata)
    );

    // --- Sign (op 4) ---
    wire sg_busy, sg_done, sg_rejected, sg_sign_valid; wire [7:0] sg_hint_total;
    wire [1:0] sg_kf; wire sg_ks; wire [31:0] sg_kd; wire sg_kdv,sg_kdl; wire [1:0] sg_kdn; wire sg_kon;
    wire [2:0] sg_sm; wire sg_sst,sg_ses; wire [31:0] sg_sdin; wire sg_sdv;
    wire sg_rae,sg_raw; wire [12:0] sg_raa; wire [22:0] sg_rad;
    wire sg_rbe,sg_rbw; wire [12:0] sg_rba; wire [22:0] sg_rbd;
    wire sg_bs; wire [1:0] sg_bc; wire sg_bam; wire [4:0] sg_bpid;
    wire sg_nm; wire [1:0] sg_no; wire sg_ns;
    wire sg_as,sg_aam; wire [1:0] sg_ao; wire [4:0] sg_aa,sg_ab,sg_ad;
    wire sg_rs; wire [2:0] sg_rm; wire [22:0] sg_rd; wire sg_rdv; wire [22:0] sg_rd2;
    wire [31:0] sg_ctilde_rdata;

    dil_sign_ctrl u_sg (
        .clk(clk), .rst_n(rst_n), .start(start_pulse & (op_sel==3'd4)), .busy(sg_busy), .done(sg_done),
        .rejected(sg_rejected),
        .seed_wr(seed_wr & (op_sel==3'd4)), .seed_addr(seed_addr), .seed_data(seed_data),
        .kec_func(sg_kf), .kec_start(sg_ks), .kec_din(sg_kd), .kec_din_valid(sg_kdv),
        .kec_din_last(sg_kdl), .kec_din_num(sg_kdn), .kec_dout_next(sg_kon),
        .sample_mode(sg_sm), .sample_start(sg_sst), .sample_eta_sel(sg_ses),
        .sample_din(sg_sdin), .sample_din_valid(sg_sdv),
        .ram_a_en(sg_rae), .ram_a_we(sg_raw), .ram_a_addr(sg_raa), .ram_a_wdata(sg_rad),
        .ram_b_en(sg_rbe), .ram_b_we(sg_rbw), .ram_b_addr(sg_rba), .ram_b_wdata(sg_rbd),
        .brg_start(sg_bs), .brg_cmd(sg_bc), .brg_algo_mode(sg_bam), .brg_poly_id(sg_bpid),
        .ntt_mode(sg_nm), .ntt_op(sg_no), .ntt_start(sg_ns),
        .alu_start(sg_as), .alu_algo_mode(sg_aam), .alu_op(sg_ao),
        .alu_poly_a_id(sg_aa), .alu_poly_b_id(sg_ab), .alu_poly_dst_id(sg_ad),
        .round_start(sg_rs), .round_mode(sg_rm), .round_din(sg_rd), .round_din_valid(sg_rdv), .round_din2(sg_rd2),
        .kec_din_ready(kec_din_ready), .kec_busy(kec_busy), .kec_dout(kec_dout), .kec_dout_valid(kec_dout_valid),
        .sample_busy_in(sample_busy), .sample_done_in(sample_done), .sample_din_next_in(sample_din_next),
        .sample_coeff_in(sample_coeff), .sample_coeff_valid_in(sample_coeff_valid), .sample_coeff_idx_in(sample_coeff_idx),
        .brg_busy(brg_busy), .brg_done(brg_done), .ntt_done(ntt_done), .alu_busy(alu_busy), .alu_done(alu_done),
        .round_busy_in(round_busy), .round_done_in(round_done), .round_din_next_in(round_din_next),
        .round_dout_in(round_dout), .round_dout_valid_in(round_dout_valid),
        .round_r0_phase_in(round_r0_phase), .round_coeff_idx_in(round_coeff_idx),
        .ram_a_rdata(pram_a_rdata), .ram_b_rdata(pram_b_rdata),
        .ctilde_raddr(ctilde_raddr), .ctilde_rdata(sg_ctilde_rdata),
        .hint_total(sg_hint_total), .sign_valid(sg_sign_valid)
    );

    // --- Verify (op 5) ---
    wire vf_busy, vf_done, vf_accept;
    wire [1:0] vf_kf; wire vf_ks; wire [31:0] vf_kd; wire vf_kdv,vf_kdl; wire [1:0] vf_kdn; wire vf_kon;
    wire [2:0] vf_sm; wire vf_sst,vf_ses; wire [31:0] vf_sdin; wire vf_sdv;
    wire vf_rae,vf_raw; wire [12:0] vf_raa; wire [22:0] vf_rad;
    wire vf_rbe,vf_rbw; wire [12:0] vf_rba; wire [22:0] vf_rbd;
    wire vf_bs; wire [1:0] vf_bc; wire vf_bam; wire [4:0] vf_bpid;
    wire vf_nm; wire [1:0] vf_no; wire vf_ns;
    wire vf_as,vf_aam; wire [1:0] vf_ao; wire [4:0] vf_aa,vf_ab,vf_ad;

    dil_verify_ctrl u_vf (
        .clk(clk), .rst_n(rst_n), .start(start_pulse & (op_sel==3'd5)), .busy(vf_busy), .done(vf_done),
        .accept(vf_accept),
        .seed_wr(seed_wr & (op_sel==3'd5)), .seed_addr(seed_addr), .seed_data(seed_data),
        .kec_func(vf_kf), .kec_start(vf_ks), .kec_din(vf_kd), .kec_din_valid(vf_kdv),
        .kec_din_last(vf_kdl), .kec_din_num(vf_kdn), .kec_dout_next(vf_kon),
        .sample_mode(vf_sm), .sample_start(vf_sst), .sample_eta_sel(vf_ses),
        .sample_din(vf_sdin), .sample_din_valid(vf_sdv),
        .ram_a_en(vf_rae), .ram_a_we(vf_raw), .ram_a_addr(vf_raa), .ram_a_wdata(vf_rad),
        .ram_b_en(vf_rbe), .ram_b_we(vf_rbw), .ram_b_addr(vf_rba), .ram_b_wdata(vf_rbd),
        .brg_start(vf_bs), .brg_cmd(vf_bc), .brg_algo_mode(vf_bam), .brg_poly_id(vf_bpid),
        .ntt_mode(vf_nm), .ntt_op(vf_no), .ntt_start(vf_ns),
        .alu_start(vf_as), .alu_algo_mode(vf_aam), .alu_op(vf_ao),
        .alu_poly_a_id(vf_aa), .alu_poly_b_id(vf_ab), .alu_poly_dst_id(vf_ad),
        .kec_din_ready(kec_din_ready), .kec_busy(kec_busy), .kec_dout(kec_dout), .kec_dout_valid(kec_dout_valid),
        .sample_busy_in(sample_busy), .sample_done_in(sample_done), .sample_din_next_in(sample_din_next),
        .sample_coeff_in(sample_coeff), .sample_coeff_valid_in(sample_coeff_valid), .sample_coeff_idx_in(sample_coeff_idx),
        .brg_busy(brg_busy), .brg_done(brg_done), .ntt_done(ntt_done), .alu_busy(alu_busy), .alu_done(alu_done),
        .ram_a_rdata(pram_a_rdata), .ram_b_rdata(pram_b_rdata)
    );

    // ================= Kyber FSMs (op 0=KeyGen, 1=Encrypt, 2=Decrypt) =======
    // Dùng chung datapath; sample_mode 2-bit (zero-pad -> 3-bit cho unified_top).
    // --- Kyber KeyGen ---
    wire kyk_busy, kyk_done;
    wire [1:0] kyk_kf; wire kyk_ks; wire [31:0] kyk_kd; wire kyk_kdv,kyk_kdl; wire [1:0] kyk_kdn; wire kyk_kon;
    wire [1:0] kyk_sm; wire kyk_sst,kyk_ses; wire [31:0] kyk_sdin; wire kyk_sdv;
    wire kyk_rae,kyk_raw; wire [12:0] kyk_raa; wire [22:0] kyk_rad;
    wire kyk_bs; wire [1:0] kyk_bc; wire kyk_bam; wire [4:0] kyk_bpid;
    wire kyk_nm; wire [1:0] kyk_no; wire kyk_ns;
    wire kyk_as,kyk_aam; wire [1:0] kyk_ao; wire [4:0] kyk_aa,kyk_ab,kyk_ad;

    kyber_keygen_ctrl u_kyk (
        .clk(clk), .rst_n(rst_n), .start(start_pulse & (op_sel==3'd0)), .busy(kyk_busy), .done(kyk_done),
        .seed_wr(seed_wr & (op_sel==3'd0)), .seed_addr(seed_addr[2:0]), .seed_data(seed_data),
        .kec_func(kyk_kf), .kec_start(kyk_ks), .kec_din(kyk_kd), .kec_din_valid(kyk_kdv),
        .kec_din_last(kyk_kdl), .kec_din_num(kyk_kdn), .kec_dout_next(kyk_kon),
        .sample_mode(kyk_sm), .sample_start(kyk_sst), .sample_eta_sel(kyk_ses),
        .sample_din(kyk_sdin), .sample_din_valid(kyk_sdv),
        .ram_a_en(kyk_rae), .ram_a_we(kyk_raw), .ram_a_addr(kyk_raa), .ram_a_wdata(kyk_rad),
        .brg_start(kyk_bs), .brg_cmd(kyk_bc), .brg_algo_mode(kyk_bam), .brg_poly_id(kyk_bpid),
        .ntt_mode(kyk_nm), .ntt_op(kyk_no), .ntt_start(kyk_ns),
        .alu_start(kyk_as), .alu_algo_mode(kyk_aam), .alu_op(kyk_ao),
        .alu_poly_a_id(kyk_aa), .alu_poly_b_id(kyk_ab), .alu_poly_dst_id(kyk_ad),
        .kec_din_ready(kec_din_ready), .kec_busy(kec_busy), .kec_dout(kec_dout), .kec_dout_valid(kec_dout_valid),
        .sample_busy_in(sample_busy), .sample_done_in(sample_done), .sample_din_next_in(sample_din_next),
        .sample_coeff_in(sample_coeff), .sample_coeff_valid_in(sample_coeff_valid), .sample_coeff_idx_in(sample_coeff_idx),
        .brg_busy(brg_busy), .brg_done(brg_done), .ntt_done(ntt_done), .alu_busy(alu_busy), .alu_done(alu_done)
    );

    // --- Kyber Encrypt ---
    wire kye_busy, kye_done;
    wire [1:0] kye_kf; wire kye_ks; wire [31:0] kye_kd; wire kye_kdv,kye_kdl; wire [1:0] kye_kdn; wire kye_kon;
    wire [1:0] kye_sm; wire kye_sst,kye_ses; wire [31:0] kye_sdin; wire kye_sdv;
    wire kye_rae,kye_raw; wire [12:0] kye_raa; wire [22:0] kye_rad;
    wire kye_bs; wire [1:0] kye_bc; wire kye_bam; wire [4:0] kye_bpid;
    wire kye_nm; wire [1:0] kye_no; wire kye_ns;
    wire kye_as,kye_aam; wire [1:0] kye_ao; wire [4:0] kye_aa,kye_ab,kye_ad;
    // seed AXI -> rho (addr 0..7) + rseed (addr 8..15)
    wire en_rho_wr   = seed_wr & (op_sel==3'd1) & (seed_addr < 6'd8);
    wire en_rseed_wr = seed_wr & (op_sel==3'd1) & (seed_addr >= 6'd8);

    kyber_encrypt_ctrl u_kye (
        .clk(clk), .rst_n(rst_n), .start(start_pulse & (op_sel==3'd1)), .busy(kye_busy), .done(kye_done),
        .rho_wr(en_rho_wr),     .rho_addr(seed_addr[2:0]),   .rho_data(seed_data),
        // rseed ở AXI addr 8..15 -> seed_addr[2:0] = 0..7 (bit3=1 đã lọc ở en_rseed_wr)
        .rseed_wr(en_rseed_wr), .rseed_addr(seed_addr[2:0]), .rseed_data(seed_data),
        .kec_func(kye_kf), .kec_start(kye_ks), .kec_din(kye_kd), .kec_din_valid(kye_kdv),
        .kec_din_last(kye_kdl), .kec_din_num(kye_kdn), .kec_dout_next(kye_kon),
        .sample_mode(kye_sm), .sample_start(kye_sst), .sample_eta_sel(kye_ses),
        .sample_din(kye_sdin), .sample_din_valid(kye_sdv),
        .ram_a_en(kye_rae), .ram_a_we(kye_raw), .ram_a_addr(kye_raa), .ram_a_wdata(kye_rad),
        .brg_start(kye_bs), .brg_cmd(kye_bc), .brg_algo_mode(kye_bam), .brg_poly_id(kye_bpid),
        .ntt_mode(kye_nm), .ntt_op(kye_no), .ntt_start(kye_ns),
        .alu_start(kye_as), .alu_algo_mode(kye_aam), .alu_op(kye_ao),
        .alu_poly_a_id(kye_aa), .alu_poly_b_id(kye_ab), .alu_poly_dst_id(kye_ad),
        .kec_din_ready(kec_din_ready), .kec_busy(kec_busy), .kec_dout(kec_dout), .kec_dout_valid(kec_dout_valid),
        .sample_busy_in(sample_busy), .sample_done_in(sample_done), .sample_din_next_in(sample_din_next),
        .sample_coeff_in(sample_coeff), .sample_coeff_valid_in(sample_coeff_valid), .sample_coeff_idx_in(sample_coeff_idx),
        .brg_busy(brg_busy), .brg_done(brg_done), .ntt_done(ntt_done), .alu_busy(alu_busy), .alu_done(alu_done)
    );

    // --- Kyber Decrypt (chỉ brg/ntt/alu, input nạp sẵn qua MEM) ---
    wire kyd_busy, kyd_done;
    wire kyd_bs; wire [1:0] kyd_bc; wire kyd_bam; wire [4:0] kyd_bpid;
    wire kyd_nm; wire [1:0] kyd_no; wire kyd_ns;
    wire kyd_as,kyd_aam; wire [1:0] kyd_ao; wire [4:0] kyd_aa,kyd_ab,kyd_ad;

    kyber_decrypt_ctrl u_kyd (
        .clk(clk), .rst_n(rst_n), .start(start_pulse & (op_sel==3'd2)), .busy(kyd_busy), .done(kyd_done),
        .brg_start(kyd_bs), .brg_cmd(kyd_bc), .brg_algo_mode(kyd_bam), .brg_poly_id(kyd_bpid),
        .ntt_mode(kyd_nm), .ntt_op(kyd_no), .ntt_start(kyd_ns),
        .alu_start(kyd_as), .alu_algo_mode(kyd_aam), .alu_op(kyd_ao),
        .alu_poly_a_id(kyd_aa), .alu_poly_b_id(kyd_ab), .alu_poly_dst_id(kyd_ad),
        .brg_busy(brg_busy), .brg_done(brg_done), .ntt_done(ntt_done), .alu_busy(alu_busy), .alu_done(alu_done)
    );

    // ================= MUX: chọn FSM theo op_sel (0..5) =================
    wire s0=(op_sel==3'd0), s1=(op_sel==3'd1), s2=(op_sel==3'd2);
    wire s3=(op_sel==3'd3), s4=(op_sel==3'd4), s5=(op_sel==3'd5);
    assign core_busy        = s0?kyk_busy : s1?kye_busy : s2?kyd_busy :
                              s3?kg_busy : s4?sg_busy : s5?vf_busy : 1'b0;
    assign core_done        = s0?kyk_done : s1?kye_done : s2?kyd_done :
                              s3?kg_done : s4?sg_done : s5?vf_done : 1'b0;
    assign core_accept      = s5?vf_accept : 1'b0;
    assign core_sign_valid  = s4?sg_sign_valid : 1'b0;
    assign core_rejected    = s4?sg_rejected : 1'b0;
    assign core_hint_total   = s4 ? sg_hint_total   : 8'd0;
    assign core_ctilde_rdata = s4 ? sg_ctilde_rdata : 32'd0;

    // control -> unified_top (mux 6 nguồn; nhánh không dùng -> 0)
    // Kyber decrypt (s2) không có kec/sample -> 0; mọi Kyber -> round/ram_b = 0.
    wire [1:0]  u_kf  = s0?kyk_kf : s1?kye_kf : s3?kg_kf : s4?sg_kf : vf_kf;
    wire        u_ks  = s0?kyk_ks : s1?kye_ks : s3?kg_ks : s4?sg_ks : s5?vf_ks : 1'b0;
    wire [31:0] u_kd  = s0?kyk_kd : s1?kye_kd : s3?kg_kd : s4?sg_kd : vf_kd;
    wire        u_kdv = s0?kyk_kdv: s1?kye_kdv: s3?kg_kdv: s4?sg_kdv: s5?vf_kdv:1'b0;
    wire        u_kdl = s0?kyk_kdl: s1?kye_kdl: s3?kg_kdl: s4?sg_kdl: vf_kdl;
    wire [1:0]  u_kdn = s0?kyk_kdn: s1?kye_kdn: s3?kg_kdn: s4?sg_kdn: vf_kdn;
    wire        u_kon = s0?kyk_kon: s1?kye_kon: s3?kg_kon: s4?sg_kon: s5?vf_kon:1'b0;
    wire [2:0]  u_sm  = s0?{1'b0,kyk_sm} : s1?{1'b0,kye_sm} : s3?{1'b0,kg_sm} : s4?sg_sm : vf_sm;
    wire        u_sst = s0?kyk_sst: s1?kye_sst: s3?kg_sst: s4?sg_sst: s5?vf_sst:1'b0;
    wire        u_ses = s0?kyk_ses: s1?kye_ses: s3?kg_ses: s4?sg_ses: vf_ses;
    wire        u_bs  = s0?kyk_bs : s1?kye_bs : s2?kyd_bs : s3?kg_bs : s4?sg_bs : s5?vf_bs :1'b0;
    wire [1:0]  u_bc  = s0?kyk_bc : s1?kye_bc : s2?kyd_bc : s3?kg_bc : s4?sg_bc : vf_bc;
    wire        u_bam = s0?kyk_bam: s1?kye_bam: s2?kyd_bam: s3?kg_bam: s4?sg_bam: vf_bam;
    wire [4:0]  u_bpid= s0?kyk_bpid:s1?kye_bpid:s2?kyd_bpid:s3?kg_bpid:s4?sg_bpid:vf_bpid;
    wire        u_nm  = s0?kyk_nm : s1?kye_nm : s2?kyd_nm : s3?kg_nm : s4?sg_nm : vf_nm;
    wire [1:0]  u_no  = s0?kyk_no : s1?kye_no : s2?kyd_no : s3?kg_no : s4?sg_no : vf_no;
    wire        u_ns  = s0?kyk_ns : s1?kye_ns : s2?kyd_ns : s3?kg_ns : s4?sg_ns : s5?vf_ns :1'b0;
    wire        u_as  = s0?kyk_as : s1?kye_as : s2?kyd_as : s3?kg_as : s4?sg_as : s5?vf_as :1'b0;
    wire        u_aam = s0?kyk_aam: s1?kye_aam: s2?kyd_aam: s3?kg_aam: s4?sg_aam: vf_aam;
    wire [1:0]  u_ao  = s0?kyk_ao : s1?kye_ao : s2?kyd_ao : s3?kg_ao : s4?sg_ao : vf_ao;
    wire [4:0]  u_aa  = s0?kyk_aa : s1?kye_aa : s2?kyd_aa : s3?kg_aa : s4?sg_aa : vf_aa;
    wire [4:0]  u_ab  = s0?kyk_ab : s1?kye_ab : s2?kyd_ab : s3?kg_ab : s4?sg_ab : vf_ab;
    wire [4:0]  u_ad  = s0?kyk_ad : s1?kye_ad : s2?kyd_ad : s3?kg_ad : s4?sg_ad : vf_ad;
    wire        u_rs  = s3?kg_rs : s4?sg_rs : 1'b0;         // chỉ Dilithium dùng round
    wire [2:0]  u_rm  = s3?kg_rm : s4?sg_rm : 3'd0;
    wire [22:0] u_rd  = s3?kg_rd : s4?sg_rd : 23'd0;
    wire        u_rdv = s3?kg_rdv: s4?sg_rdv: 1'b0;
    wire [22:0] u_rd2 = s4?sg_rd2: 23'd0;                   // chỉ sign có din2

    // ram_a: Kyber keygen/encrypt ghi port A; decrypt không có cổng ram_a (dùng brg/alu nội bộ).
    // ram_b: không Kyber nào dùng -> 0.
    wire        f_rae = s0?kyk_rae: s1?kye_rae: s3?kg_rae: s4?sg_rae: s5?vf_rae:1'b0;
    wire        f_raw = s0?kyk_raw: s1?kye_raw: s3?kg_raw: s4?sg_raw: s5?vf_raw:1'b0;
    wire [12:0] f_raa = s0?kyk_raa: s1?kye_raa: s3?kg_raa: s4?sg_raa: vf_raa;
    wire [22:0] f_rad = s0?kyk_rad: s1?kye_rad: s3?kg_rad: s4?sg_rad: vf_rad;
    wire        f_rbe = s3?kg_rbe: s4?sg_rbe: s5?vf_rbe:1'b0;
    wire        f_rbw = s3?kg_rbw: s4?sg_rbw: s5?vf_rbw:1'b0;
    wire [12:0] f_rba = s3?kg_rba: s4?sg_rba: vf_rba;
    wire [22:0] f_rbd = s3?kg_rbd: s4?sg_rbd: vf_rbd;

    // ================= Poly RAM access: busy -> FSM ; !busy -> AXI =================
    wire        pa_en   = core_busy ? f_rae : mem_we;
    wire        pa_we   = core_busy ? f_raw : mem_we;
    wire [12:0] pa_addr = core_busy ? f_raa : mem_addr;
    wire [22:0] pa_wd   = core_busy ? f_rad : mem_wdata;
    wire        pb_en   = core_busy ? f_rbe : mem_rd;
    wire        pb_we   = core_busy ? f_rbw : 1'b0;
    wire [12:0] pb_addr = core_busy ? f_rba : mem_addr;
    wire [22:0] pb_wd   = core_busy ? f_rbd : 23'd0;
    assign mem_rdata = pram_b_rdata;   // AXI đọc port B khi !busy

    // ================= Datapath =================
    unified_top u_dp (
        .clk(clk), .rst_n(rst_n),
        .pram_ext_a_en(pa_en), .pram_ext_a_we(pa_we), .pram_ext_a_addr(pa_addr),
        .pram_ext_a_wdata(pa_wd), .pram_ext_a_rdata(pram_a_rdata),
        .pram_ext_b_en(pb_en), .pram_ext_b_we(pb_we), .pram_ext_b_addr(pb_addr),
        .pram_ext_b_wdata(pb_wd), .pram_ext_b_rdata(pram_b_rdata),
        .alu_start(u_as), .alu_algo_mode(u_aam), .alu_op(u_ao),
        .alu_poly_a_id(u_aa), .alu_poly_b_id(u_ab), .alu_poly_dst_id(u_ad),
        .alu_busy(alu_busy), .alu_done(alu_done),
        .round_start(u_rs), .round_mode(u_rm), .round_busy(round_busy), .round_done(round_done),
        .round_din(u_rd), .round_din_valid(u_rdv), .round_din_next(round_din_next),
        .round_din2(u_rd2), .round_dout(round_dout), .round_dout_valid(round_dout_valid),
        .round_r0_phase(round_r0_phase), .round_coeff_idx(round_coeff_idx),
        .brg_start(u_bs), .brg_cmd(u_bc), .brg_algo_mode(u_bam), .brg_poly_id(u_bpid),
        .brg_busy(brg_busy), .brg_done(brg_done),
        .ntt_mode(u_nm), .ntt_op(u_no), .ntt_start(u_ns), .ntt_done(ntt_done),
        .ext_we(1'b0), .ext_sel(1'b0), .ext_addr(8'd0), .ext_wdata(32'sd0), .ext_rdata(),
        .keccak_func(u_kf), .keccak_start(u_ks), .keccak_busy(kec_busy),
        .keccak_din(u_kd), .keccak_din_valid(u_kdv), .keccak_din_ready(kec_din_ready),
        .keccak_din_last(u_kdl), .keccak_din_num(u_kdn),
        .keccak_dout(kec_dout), .keccak_dout_valid(kec_dout_valid), .keccak_dout_next(u_kon),
        .sample_mode(u_sm), .sample_start(u_sst), .sample_eta_sel(u_ses),
        .sample_busy(sample_busy), .sample_done(sample_done),
        .sample_din(s0?kyk_sdin : s1?kye_sdin : s3?kg_sdin : s4?sg_sdin : vf_sdin),
        .sample_din_valid(s0?kyk_sdv : s1?kye_sdv : s3?kg_sdv : s4?sg_sdv : s5?vf_sdv : 1'b0),
        .sample_din_next(sample_din_next),
        .sample_coeff(sample_coeff), .sample_coeff_valid(sample_coeff_valid), .sample_coeff_idx(sample_coeff_idx),
        .codec_mode(2'd0), .codec_start(1'b0), .codec_busy(), .codec_done(),
        .codec_ky_d(4'd0), .codec_ky_decomp(1'b0), .codec_dil_mode(3'd0),
        .codec_dil_decode(1'b0), .codec_bit_width(5'd0), .codec_num_coeffs(9'd0),
        .codec_coeff_in(23'd0), .codec_coeff_in_valid(1'b0), .codec_coeff_in_next(),
        .codec_coeff_out(), .codec_coeff_out_valid(), .codec_coeff_idx(),
        .codec_word_in(32'd0), .codec_word_in_valid(1'b0), .codec_word_in_next(),
        .codec_word_out(), .codec_word_out_valid()
    );

endmodule
