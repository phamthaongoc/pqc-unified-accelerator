`timescale 1ns / 1ps
// =============================================================================
// tb_dil_sign.v — Dilithium-3 (ML-DSA-65) Sign end-to-end testbench
// Harness: unified_top (datapath) + dil_sign_ctrl (controller)
//   1. Preload s1[0..4]->slot0..4, s2[0..5]->slot5..10, t0[0..5]->slot11..16
//      (normal domain, unsigned) via pram_ext Port A
//   2. Load rho/K/rnd/mu via seed_wr
//   3. start, wait done
//   4. Read z[0..4] (slots 17..21), c_tilde, hint_total; compare to golden
// Golden: gen_dil_sign_vectors.py  (message chon sao cho kappa=0)
// =============================================================================
module tb_dil_sign;
    localparam CLK_PERIOD = 10;
    localparam TIMEOUT    = 60_000_000;
    localparam Q          = 8380417;
    localparam DIL_K      = 6;
    localparam DIL_L      = 5;
    localparam [4:0] SL_S1 = 5'd0;    // 0..4
    localparam [4:0] SL_S2 = 5'd5;    // 5..10
    localparam [4:0] SL_T0 = 5'd11;   // 11..16
    localparam [4:0] SL_Y  = 5'd17;   // 17..21 (z output)

    reg clk, rst_n;
    always #(CLK_PERIOD/2) clk = ~clk;

    // ---- control ----
    reg  start;
    wire busy, done, rejected, sign_valid;
    wire [7:0] hint_total;

    // ---- seed load ----
    reg        seed_wr;
    reg [5:0]  seed_addr;
    reg [31:0] seed_data;

    // ---- c_tilde read ----
    reg  [3:0]  ctilde_raddr;
    wire [31:0] ctilde_rdata;

    // ============ ctrl <-> dut wires ============
    wire [1:0]  w_kec_func;  wire w_kec_start;
    wire [31:0] w_kec_din;   wire w_kec_din_valid, w_kec_din_last;
    wire [1:0]  w_kec_din_num; wire w_kec_dout_next;
    wire        w_kec_din_ready, w_kec_busy;
    wire [31:0] w_kec_dout;   wire w_kec_dout_valid;

    wire [2:0]  w_sample_mode;
    wire        w_sample_start, w_sample_eta_sel;
    wire [31:0] w_sample_din;  wire w_sample_din_valid;
    wire        w_sample_busy, w_sample_done, w_sample_din_next;
    wire [22:0] w_sample_coeff; wire w_sample_coeff_valid;
    wire [7:0]  w_sample_coeff_idx;

    wire        w_ctrl_ram_a_en, w_ctrl_ram_a_we;
    wire [12:0] w_ctrl_ram_a_addr;
    wire [22:0] w_ctrl_ram_a_wdata;
    wire [22:0] w_a_rdata;

    wire        w_ctrl_ram_b_en, w_ctrl_ram_b_we;
    wire [12:0] w_ctrl_ram_b_addr;
    wire [22:0] w_ctrl_ram_b_wdata;
    wire [22:0] w_b_rdata;

    wire        w_brg_start;  wire [1:0] w_brg_cmd;
    wire        w_brg_algo_mode; wire [4:0] w_brg_poly_id;
    wire        w_brg_busy, w_brg_done;

    wire        w_ntt_mode;  wire [1:0] w_ntt_op;
    wire        w_ntt_start, w_ntt_done;

    wire        w_alu_start, w_alu_algo_mode;
    wire [1:0]  w_alu_op;
    wire [4:0]  w_alu_poly_a_id, w_alu_poly_b_id, w_alu_poly_dst_id;
    wire        w_alu_busy, w_alu_done;

    wire        w_round_start; wire [2:0] w_round_mode;
    wire [22:0] w_round_din;   wire w_round_din_valid;
    wire [22:0] w_round_din2;
    wire        w_round_busy, w_round_done, w_round_din_next;
    wire [22:0] w_round_dout;  wire w_round_dout_valid;
    wire        w_round_r0_phase; wire [7:0] w_round_coeff_idx;

    // ---- Port A mux: preload (testbench) vs ctrl (during busy) ----
    reg         tb_a_en, tb_a_we;
    reg  [12:0] tb_a_addr;
    reg  [22:0] tb_a_wdata;
    wire        mux_a_en    = busy ? w_ctrl_ram_a_en    : tb_a_en;
    wire        mux_a_we    = busy ? w_ctrl_ram_a_we    : tb_a_we;
    wire [12:0] mux_a_addr  = busy ? w_ctrl_ram_a_addr  : tb_a_addr;
    wire [22:0] mux_a_wdata = busy ? w_ctrl_ram_a_wdata : tb_a_wdata;
    assign w_a_rdata = pram_a_rdata_raw;
    wire [22:0] pram_a_rdata_raw;

    // ---- Port B mux: ctrl (during busy) vs testbench readback ----
    reg         tb_b_en;
    reg  [12:0] tb_b_addr;
    wire [22:0] pram_b_rdata_raw;
    wire        mux_b_en    = busy ? w_ctrl_ram_b_en    : tb_b_en;
    wire        mux_b_we    = busy ? w_ctrl_ram_b_we    : 1'b0;
    wire [12:0] mux_b_addr  = busy ? w_ctrl_ram_b_addr  : tb_b_addr;
    wire [22:0] mux_b_wdata = busy ? w_ctrl_ram_b_wdata : 23'd0;
    assign w_b_rdata = pram_b_rdata_raw;

    // ================= DUT =================
    unified_top dut (
        .clk(clk), .rst_n(rst_n),
        .pram_ext_a_en(mux_a_en), .pram_ext_a_we(mux_a_we),
        .pram_ext_a_addr(mux_a_addr), .pram_ext_a_wdata(mux_a_wdata),
        .pram_ext_a_rdata(pram_a_rdata_raw),
        .pram_ext_b_en(mux_b_en), .pram_ext_b_we(mux_b_we),
        .pram_ext_b_addr(mux_b_addr), .pram_ext_b_wdata(mux_b_wdata),
        .pram_ext_b_rdata(pram_b_rdata_raw),
        .alu_start(w_alu_start), .alu_algo_mode(w_alu_algo_mode), .alu_op(w_alu_op),
        .alu_poly_a_id(w_alu_poly_a_id), .alu_poly_b_id(w_alu_poly_b_id),
        .alu_poly_dst_id(w_alu_poly_dst_id), .alu_busy(w_alu_busy), .alu_done(w_alu_done),
        .round_start(w_round_start), .round_mode(w_round_mode),
        .round_busy(w_round_busy), .round_done(w_round_done),
        .round_din(w_round_din), .round_din_valid(w_round_din_valid),
        .round_din_next(w_round_din_next), .round_din2(w_round_din2),
        .round_dout(w_round_dout), .round_dout_valid(w_round_dout_valid),
        .round_r0_phase(w_round_r0_phase), .round_coeff_idx(w_round_coeff_idx),
        .brg_start(w_brg_start), .brg_cmd(w_brg_cmd),
        .brg_algo_mode(w_brg_algo_mode), .brg_poly_id(w_brg_poly_id),
        .brg_busy(w_brg_busy), .brg_done(w_brg_done),
        .ntt_mode(w_ntt_mode), .ntt_op(w_ntt_op),
        .ntt_start(w_ntt_start), .ntt_done(w_ntt_done),
        .ext_we(1'b0), .ext_sel(1'b0), .ext_addr(8'd0), .ext_wdata(32'sd0), .ext_rdata(),
        .keccak_func(w_kec_func), .keccak_start(w_kec_start), .keccak_busy(w_kec_busy),
        .keccak_din(w_kec_din), .keccak_din_valid(w_kec_din_valid),
        .keccak_din_ready(w_kec_din_ready), .keccak_din_last(w_kec_din_last),
        .keccak_din_num(w_kec_din_num), .keccak_dout(w_kec_dout),
        .keccak_dout_valid(w_kec_dout_valid), .keccak_dout_next(w_kec_dout_next),
        .sample_mode(w_sample_mode), .sample_start(w_sample_start),
        .sample_eta_sel(w_sample_eta_sel), .sample_busy(w_sample_busy),
        .sample_done(w_sample_done), .sample_din(w_sample_din),
        .sample_din_valid(w_sample_din_valid), .sample_din_next(w_sample_din_next),
        .sample_coeff(w_sample_coeff), .sample_coeff_valid(w_sample_coeff_valid),
        .sample_coeff_idx(w_sample_coeff_idx),
        .codec_mode(2'd0), .codec_start(1'b0), .codec_busy(), .codec_done(),
        .codec_ky_d(4'd0), .codec_ky_decomp(1'b0), .codec_dil_mode(3'd0),
        .codec_dil_decode(1'b0), .codec_bit_width(5'd0), .codec_num_coeffs(9'd0),
        .codec_coeff_in(23'd0), .codec_coeff_in_valid(1'b0), .codec_coeff_in_next(),
        .codec_coeff_out(), .codec_coeff_out_valid(), .codec_coeff_idx(),
        .codec_word_in(32'd0), .codec_word_in_valid(1'b0), .codec_word_in_next(),
        .codec_word_out(), .codec_word_out_valid()
    );

    // ================= Controller =================
    dil_sign_ctrl ctrl (
        .clk(clk), .rst_n(rst_n),
        .start(start), .busy(busy), .done(done), .rejected(rejected),
        .seed_wr(seed_wr), .seed_addr(seed_addr), .seed_data(seed_data),
        .kec_func(w_kec_func), .kec_start(w_kec_start), .kec_din(w_kec_din),
        .kec_din_valid(w_kec_din_valid), .kec_din_last(w_kec_din_last),
        .kec_din_num(w_kec_din_num), .kec_dout_next(w_kec_dout_next),
        .sample_mode(w_sample_mode), .sample_start(w_sample_start),
        .sample_eta_sel(w_sample_eta_sel), .sample_din(w_sample_din),
        .sample_din_valid(w_sample_din_valid),
        .ram_a_en(w_ctrl_ram_a_en), .ram_a_we(w_ctrl_ram_a_we),
        .ram_a_addr(w_ctrl_ram_a_addr), .ram_a_wdata(w_ctrl_ram_a_wdata),
        .ram_b_en(w_ctrl_ram_b_en), .ram_b_we(w_ctrl_ram_b_we),
        .ram_b_addr(w_ctrl_ram_b_addr), .ram_b_wdata(w_ctrl_ram_b_wdata),
        .brg_start(w_brg_start), .brg_cmd(w_brg_cmd),
        .brg_algo_mode(w_brg_algo_mode), .brg_poly_id(w_brg_poly_id),
        .ntt_mode(w_ntt_mode), .ntt_op(w_ntt_op), .ntt_start(w_ntt_start),
        .alu_start(w_alu_start), .alu_algo_mode(w_alu_algo_mode), .alu_op(w_alu_op),
        .alu_poly_a_id(w_alu_poly_a_id), .alu_poly_b_id(w_alu_poly_b_id),
        .alu_poly_dst_id(w_alu_poly_dst_id),
        .round_start(w_round_start), .round_mode(w_round_mode),
        .round_din(w_round_din), .round_din_valid(w_round_din_valid),
        .round_din2(w_round_din2),
        .kec_din_ready(w_kec_din_ready), .kec_busy(w_kec_busy),
        .kec_dout(w_kec_dout), .kec_dout_valid(w_kec_dout_valid),
        .sample_busy_in(w_sample_busy), .sample_done_in(w_sample_done),
        .sample_din_next_in(w_sample_din_next), .sample_coeff_in(w_sample_coeff),
        .sample_coeff_valid_in(w_sample_coeff_valid),
        .sample_coeff_idx_in(w_sample_coeff_idx),
        .brg_busy(w_brg_busy), .brg_done(w_brg_done),
        .ntt_done(w_ntt_done), .alu_busy(w_alu_busy), .alu_done(w_alu_done),
        .round_busy_in(w_round_busy), .round_done_in(w_round_done),
        .round_din_next_in(w_round_din_next), .round_dout_in(w_round_dout),
        .round_dout_valid_in(w_round_dout_valid), .round_r0_phase_in(w_round_r0_phase),
        .round_coeff_idx_in(w_round_coeff_idx),
        .ram_a_rdata(w_a_rdata), .ram_b_rdata(w_b_rdata),
        .ctilde_raddr(ctilde_raddr), .ctilde_rdata(ctilde_rdata),
        .hint_total(hint_total), .sign_valid(sign_valid)
    );

    // ================= Golden vectors =================
    reg [31:0] rho_w [0:7], K_w [0:7], rnd_w [0:7], mu_w [0:15], rhopp_g [0:15];
    reg [22:0] s1_mem [0:4][0:255];
    reg [22:0] s2_mem [0:5][0:255];
    reg [22:0] t0_mem [0:5][0:255];
    reg [22:0] z_exp  [0:4][0:255];
    reg [31:0] ctilde_exp [0:11];
    reg [22:0] expected [0:255];
    reg [22:0] tmpbuf [0:255];
    reg [31:0] tmpbuf32 [0:255];

    integer cycle_cnt, errors, total_errors, i, j, test_num, exp_hint_total;
    reg [22:0] readback;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cycle_cnt <= 0; else cycle_cnt <= cycle_cnt + 1;
    end

    // heartbeat: fires only if simulation time advances
    always @(posedge clk) begin
        if (rst_n && (cycle_cnt % 20000 == 0))
            $display("[hb] cyc=%0d st=%0d cnt_i=%0d cnt_j=%0d kappa=%0d coeff=%0d busy=%b done=%b rej=%b",
                     cycle_cnt, ctrl.state, ctrl.cnt_i, ctrl.cnt_j, ctrl.kappa,
                     ctrl.coeff_cnt, busy, done, rejected);
    end

    // ---- capture SHAKE stream words fed to ExpandMask (Phase1 poly0) ----
    reg [31:0] stream_cap [0:255];
    integer stream_idx;
    reg [22:0] coeff_cap [0:255];   // sampler output indexed by coeff_idx
    integer ncoeff;
    always @(posedge clk) begin
        if (!rst_n) begin stream_idx <= 0; ncoeff <= 0; end
        else begin
            if (ctrl.state==8'd25 && ctrl.cnt_j==0 &&
                 w_sample_din_valid && w_sample_din_next && stream_idx<256) begin
                stream_cap[stream_idx] = w_sample_din;
                stream_idx <= stream_idx + 1;
            end
            if (ctrl.state==8'd25 && ctrl.cnt_j==0 && w_sample_coeff_valid) begin
                coeff_cap[w_sample_coeff_idx] = w_sample_coeff;
                ncoeff <= ncoeff + 1;
            end
            // capture Phase-3 keccak absorb input (mu || w1pack)
            if (ctrl.state>=8'd59 && ctrl.state<=8'd68 &&
                w_kec_din_valid && w_kec_din_ready && hin_idx<300) begin
                hashin_cap[hin_idx] = w_kec_din;
                hin_idx <= hin_idx + 1;
            end
            // raw trace: first ~40 cycles of Phase1 streaming
            if (ctrl.state==8'd25 && ctrl.cnt_j==0 && trace_n<40) begin
                $display("[tr] c=%0d din=%08h dv=%b dnext=%b sqn=%b sqw=%b | sr_bits=%0d cnt=%0d cv=%b cf=%06h ci=%0d",
                    trace_n, w_sample_din, w_sample_din_valid, w_sample_din_next,
                    ctrl.sq_next, ctrl.sq_wait,
                    dut.u_expand_mask.sr_bits, dut.u_expand_mask.cnt,
                    w_sample_coeff_valid, w_sample_coeff, w_sample_coeff_idx);
                trace_n <= trace_n + 1;
            end
        end
    end
    integer trace_n; initial trace_n = 0;
    reg [31:0] hashin_cap [0:299]; integer hin_idx; initial hin_idx = 0;

    // ---- intermediate snapshots via hierarchical peek into poly_ram ----
    reg [22:0] y_snap [0:255], w_snap [0:255], chat_snap [0:255];
    reg got_y, got_w, got_ch;
    integer sk;
    always @(posedge clk) begin
        if (!rst_n) begin got_y<=0; got_w<=0; got_ch<=0; end
        else begin
            if (ctrl.state==8'd27) begin   // y[0]: last (accepted) iteration wins
                for (sk=0;sk<256;sk=sk+1) y_snap[sk] = dut.u_poly_ram.mem[17*256+sk];
            end
            if (ctrl.state==8'd59) begin   // w[0]: last (accepted) iteration wins
                for (sk=0;sk<256;sk=sk+1) w_snap[sk] = dut.u_poly_ram.mem[22*256+sk];
            end
            if (rejected) $display("[REJ] kappa=%0d at cyc=%0d", ctrl.kappa, cycle_cnt);
            if (done && !got_ch) begin               // c_hat in slot 28
                for (sk=0;sk<256;sk=sk+1) chat_snap[sk] = dut.u_poly_ram.mem[28*256+sk];
                got_ch <= 1'b1;
            end
        end
    end

    integer cpk;
    // write a preloaded poly into poly_ram slot via Port A
    task preload_slot;
        input [4:0] slot;
        input integer which;
        input integer idx;
        integer k;
        begin
            for (k = 0; k < 256; k = k + 1) begin
                @(posedge clk);
                tb_a_en   <= 1'b1;
                tb_a_we   <= 1'b1;
                tb_a_addr <= {slot, k[7:0]};
                if (which==0) tb_a_wdata <= s1_mem[idx][k];
                else if (which==1) tb_a_wdata <= s2_mem[idx][k];
                else tb_a_wdata <= t0_mem[idx][k];
            end
            @(posedge clk);
            tb_a_en <= 1'b0; tb_a_we <= 1'b0;
        end
    endtask

    task read_poly_b;
        input [4:0] slot; input [7:0] idx;
        begin
            @(posedge clk);
            tb_b_en   <= 1'b1;
            tb_b_addr <= {slot, idx};
            @(posedge clk); @(posedge clk);
            readback = pram_b_rdata_raw;
            tb_b_en <= 1'b0;
        end
    endtask

    task verify_slot;
        input [4:0] slot;
        integer vi;
        begin
            errors = 0;
            for (vi = 0; vi < 256; vi = vi + 1) begin
                read_poly_b(slot, vi[7:0]);
                if (readback !== expected[vi]) begin
                    if (errors < 10)
                        $display("    MISMATCH [%0d]: got %06h exp %06h",
                                 vi, readback, expected[vi]);
                    errors = errors + 1;
                end
            end
            if (errors == 0) $display("    PASS (256 match)");
            else             $display("    FAIL (%0d mismatches)", errors);
            total_errors = total_errors + errors;
        end
    endtask

    integer w;
    initial begin
        // load golden
        $readmemh("vectors/sign_rho.hex", rho_w);
        $readmemh("vectors/sign_K.hex",   K_w);
        $readmemh("vectors/sign_rnd.hex", rnd_w);
        $readmemh("vectors/sign_mu.hex",  mu_w);
        $readmemh("vectors/sign_ctilde.hex", ctilde_exp);
        `define LD(FN, DST) $readmemh(FN, tmpbuf); for (cpk=0;cpk<256;cpk=cpk+1) DST[cpk]=tmpbuf[cpk];
        `LD("vectors/sign_s1_0.hex", s1_mem[0]) `LD("vectors/sign_s1_1.hex", s1_mem[1])
        `LD("vectors/sign_s1_2.hex", s1_mem[2]) `LD("vectors/sign_s1_3.hex", s1_mem[3])
        `LD("vectors/sign_s1_4.hex", s1_mem[4])
        `LD("vectors/sign_s2_0.hex", s2_mem[0]) `LD("vectors/sign_s2_1.hex", s2_mem[1])
        `LD("vectors/sign_s2_2.hex", s2_mem[2]) `LD("vectors/sign_s2_3.hex", s2_mem[3])
        `LD("vectors/sign_s2_4.hex", s2_mem[4]) `LD("vectors/sign_s2_5.hex", s2_mem[5])
        `LD("vectors/sign_t0_0.hex", t0_mem[0]) `LD("vectors/sign_t0_1.hex", t0_mem[1])
        `LD("vectors/sign_t0_2.hex", t0_mem[2]) `LD("vectors/sign_t0_3.hex", t0_mem[3])
        `LD("vectors/sign_t0_4.hex", t0_mem[4]) `LD("vectors/sign_t0_5.hex", t0_mem[5])
        `LD("vectors/sign_exp_z_0.hex", z_exp[0]) `LD("vectors/sign_exp_z_1.hex", z_exp[1])
        `LD("vectors/sign_exp_z_2.hex", z_exp[2]) `LD("vectors/sign_exp_z_3.hex", z_exp[3])
        `LD("vectors/sign_exp_z_4.hex", z_exp[4])

        clk=0; rst_n=0; start=0; seed_wr=0; seed_addr=0; seed_data=0;
        ctilde_raddr=0; tb_a_en=0; tb_a_we=0; tb_a_addr=0; tb_a_wdata=0;
        tb_b_en=0; tb_b_addr=0; total_errors=0; test_num=0;

        repeat (5) @(posedge clk);
        rst_n = 1;
        repeat (3) @(posedge clk);
        $display("==========================================================");
        $display("  Dilithium-3 Sign end-to-end testbench");
        $display("==========================================================");

        // ---- preload s1,s2,t0 ----
        $display("[%0t] Preloading s1/s2/t0 into poly_ram...", $time);
        for (i=0;i<5;i=i+1) preload_slot(SL_S1 + i[4:0], 0, i);
        for (i=0;i<6;i=i+1) preload_slot(SL_S2 + i[4:0], 1, i);
        for (i=0;i<6;i=i+1) preload_slot(SL_T0 + i[4:0], 2, i);

        // ---- load seed: rho(0..7) K(8..15) rnd(16..23) mu(24..39) ----
        $display("[%0t] Loading rho/K/rnd/mu...", $time);
        for (i=0;i<8;i=i+1)  begin @(posedge clk); seed_wr<=1; seed_addr<=i[5:0];        seed_data<=rho_w[i]; end
        for (i=0;i<8;i=i+1)  begin @(posedge clk); seed_wr<=1; seed_addr<=6'd8 +i[5:0];  seed_data<=K_w[i];   end
        for (i=0;i<8;i=i+1)  begin @(posedge clk); seed_wr<=1; seed_addr<=6'd16+i[5:0];  seed_data<=rnd_w[i]; end
        for (i=0;i<16;i=i+1) begin @(posedge clk); seed_wr<=1; seed_addr<=6'd24+i[5:0];  seed_data<=mu_w[i];  end
        @(posedge clk); seed_wr<=0;
        repeat (2) @(posedge clk);

        // ---- start ----
        $display("[%0t] Starting Sign (expect 1 iteration)...", $time);
        @(posedge clk); start<=1; @(posedge clk); start<=0;

        fork
            begin : wd
                @(posedge done);
                $display("[%0t] Sign DONE in %0d cycles (hint_total=%0d, sign_valid=%b)",
                         $time, cycle_cnt, hint_total, sign_valid);
            end
            begin : to
                repeat (TIMEOUT) @(posedge clk);
                $display("[%0t] TIMEOUT!", $time);
                total_errors = total_errors + 1; disable wd;
            end
        join_any
        disable to;

        if (total_errors>0) begin $display("FAIL (timeout)"); $finish; end
        repeat (5) @(posedge clk);

        // ---- Intermediate localization: y[0] (P1), w[0] (P2), c_hat (P4) ----
        $display("[%0t] INTERMEDIATE CHECKS (localization)", $time);
        // rho'' (SHAKE256(K||rnd||mu)) stored in ctrl.rhoprime[0..15]
        errors=0; $readmemh("vectors/sign_dbg_rhopp.hex", rhopp_g);
        for (i=0;i<16;i=i+1) if (ctrl.rhoprime[i]!==rhopp_g[i]) begin
            if (errors<6) $display("    rhopp[%0d] got %08h exp %08h", i, ctrl.rhoprime[i], rhopp_g[i]);
            errors=errors+1; end
        $display("    rho'' (Phase0 SHAKE256): %s (%0d mismatch)", errors==0?"PASS":"FAIL", errors);
        // stream feeding ExpandMask poly0 vs golden SHAKE256(rhopp||nonce0)
        errors=0; $readmemh("vectors/sign_dbg_stream0.hex", tmpbuf32);
        $display("    (captured %0d stream words)", stream_idx);
        for (i=0;i<160;i=i+1) if (stream_cap[i]!==tmpbuf32[i]) begin
            if (errors<8) $display("    stream[%0d] got %08h exp %08h", i, stream_cap[i], tmpbuf32[i]);
            errors=errors+1; end
        $display("    ExpandMask input stream: %s (%0d/160 mismatch)", errors==0?"PASS":"FAIL", errors);
        // sampler OUTPUT (captured by coeff_idx) vs golden y[0]
        errors=0; $readmemh("vectors/sign_dbg_y_0.hex", expected);
        $display("    (sampler emitted %0d coeffs)", ncoeff);
        for (i=0;i<256;i=i+1) if (coeff_cap[i]!==expected[i]) begin
            if (errors<6) $display("    scoeff[%0d] got %06h exp %06h", i, coeff_cap[i], expected[i]);
            errors=errors+1; end
        $display("    ExpandMask OUTPUT (by idx): %s (%0d mismatch)", errors==0?"PASS":"FAIL", errors);
        errors=0; $readmemh("vectors/sign_dbg_y_0.hex", expected);
        for (i=0;i<256;i=i+1) if (y_snap[i]!==expected[i]) begin
            if (errors<6) $display("    y[0][%0d] got %06h exp %06h", i, y_snap[i], expected[i]);
            errors=errors+1; end
        $display("    y[0] (ExpandMask, slot17): %s (%0d mismatch)", errors==0?"PASS":"FAIL", errors);

        errors=0; $readmemh("vectors/sign_dbg_w_0.hex", expected);
        for (i=0;i<256;i=i+1) if (w_snap[i]!==expected[i]) begin
            if (errors<6) $display("    w[0][%0d] got %06h exp %06h", i, w_snap[i], expected[i]);
            errors=errors+1; end
        $display("    w[0] (A.y, slot22): %s (%0d mismatch)", errors==0?"PASS":"FAIL", errors);

        errors=0; $readmemh("vectors/sign_dbg_chat.hex", expected);
        for (i=0;i<256;i=i+1) if (chat_snap[i]!==expected[i]) begin
            if (errors<6) $display("    chat[%0d] got %06h exp %06h", i, chat_snap[i], expected[i]);
            errors=errors+1; end
        $display("    c_hat (NTT(c), slot28): %s (%0d mismatch)", errors==0?"PASS":"FAIL", errors);
        // Phase-3 hash input (mu||w1pack) — isolates HighBits/w1-pack/mu-absorb
        errors=0; $readmemh("vectors/sign_dbg_hashin.hex", tmpbuf32);
        $display("    (captured %0d Phase3 absorb words, expect 208)", hin_idx);
        for (i=0;i<208;i=i+1) if (hashin_cap[i]!==tmpbuf32[i]) begin
            if (errors<8) $display("    hashin[%0d] got %08h exp %08h", i, hashin_cap[i], tmpbuf32[i]);
            errors=errors+1; end
        $display("    Phase3 hash input (mu||w1): %s (%0d/208 mismatch)", errors==0?"PASS":"FAIL", errors);

        // ---- Phase 0 spot-check: s1_hat[0], s2_hat[0], t0_hat[0] (persist in slots 0/5/11) ----
        $display("[%0t] P0 check s1_hat[0] (slot 0)", $time);
        $readmemh("vectors/sign_s1hat_0.hex", expected); verify_slot(SL_S1 + 5'd0);
        $display("[%0t] P0 check s2_hat[0] (slot 5)", $time);
        $readmemh("vectors/sign_s2hat_0.hex", expected); verify_slot(SL_S2 + 5'd0);
        $display("[%0t] P0 check t0_hat[0] (slot 11)", $time);
        $readmemh("vectors/sign_t0hat_0.hex", expected); verify_slot(SL_T0 + 5'd0);

        // ---- verify z[0..4] ----
        for (j=0;j<5;j=j+1) begin
            test_num = test_num + 1;
            $display("[%0t] Test %0d: verify z[%0d] (slot %0d)", $time, test_num, j, SL_Y+j);
            for (i=0;i<256;i=i+1) expected[i] = z_exp[j][i];
            verify_slot(SL_Y + j[4:0]);
        end

        // ---- verify c_tilde ----
        test_num = test_num + 1;
        $display("[%0t] Test %0d: verify c_tilde (12 words)", $time, test_num);
        errors = 0;
        for (w=0;w<12;w=w+1) begin
            @(posedge clk); ctilde_raddr = w[3:0];
            @(posedge clk); @(posedge clk);
            if (ctilde_rdata !== ctilde_exp[w]) begin
                $display("    CTILDE[%0d] got %08h exp %08h", w, ctilde_rdata, ctilde_exp[w]);
                errors = errors + 1;
            end
        end
        if (errors==0) $display("    PASS (c_tilde 48 bytes match)");
        else           $display("    FAIL (%0d word mismatches)", errors);
        total_errors = total_errors + errors;

        // ---- per-coefficient hint check (slots 22..27) ----
        test_num = test_num + 1;
        $display("[%0t] Test %0d: HINT per-coeff (slots 22..27 vs golden)", $time, test_num);
        exp_hint_total = 0; errors = 0;
        for (j=0;j<6;j=j+1) begin
            $readmemh(j==0?"vectors/sign_exp_h_0.hex":j==1?"vectors/sign_exp_h_1.hex":
                      j==2?"vectors/sign_exp_h_2.hex":j==3?"vectors/sign_exp_h_3.hex":
                      j==4?"vectors/sign_exp_h_4.hex":"vectors/sign_exp_h_5.hex", expected);
            for (i=0;i<256;i=i+1) begin
                exp_hint_total = exp_hint_total + expected[i][0];
                read_poly_b(5'd22 + j[4:0], i[7:0]);
                if (readback[0] !== expected[i][0]) begin
                    if (errors<6) $display("    hint[%0d][%0d] got %0d exp %0d", j, i, readback[0], expected[i][0]);
                    errors=errors+1;
                end
            end
        end
        if (errors==0) $display("    PASS (1536 hint bits match)");
        else           $display("    FAIL (%0d hint-bit mismatches)", errors);
        total_errors = total_errors + errors;

        // ---- check hint_total against golden sum ----
        test_num = test_num + 1;
        $display("[%0t] Test %0d: hint_total = %0d (golden %0d)", $time, test_num, hint_total, exp_hint_total);
        if (hint_total !== exp_hint_total[7:0]) begin
            $display("    FAIL hint_total"); total_errors = total_errors + 1;
        end else $display("    PASS");

        $display("==========================================================");
        if (total_errors==0) $display("  ALL %0d SIGN TESTS PASSED (%0d cycles)", test_num, cycle_cnt);
        else                 $display("  SIGN FAILED with %0d errors", total_errors);
        $display("==========================================================");
        $finish;
    end

    initial begin
        #(CLK_PERIOD * TIMEOUT * 2);
        $display("HARD TIMEOUT"); $finish;
    end
endmodule
