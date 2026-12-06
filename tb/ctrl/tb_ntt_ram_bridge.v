`timescale 1ns / 1ps
// =============================================================================
// Testbench — NTT-RAM Bridge
// =============================================================================
// Kiem tra truyen du lieu giua poly_ram va ntt_core:
//   Test 1: LOAD_A — poly_ram -> ntt_core.mem_a (Dilithium q)
//   Test 2: STORE_A — ntt_core.mem_a -> poly_ram (Dilithium q)
//   Test 3: LOAD_B — poly_ram -> ntt_core.mem_b (Kyber q)
//   Test 4: STORE_B — ntt_core.mem_b -> poly_ram (Kyber q)
//   Test 5: Round-trip LOAD_A + NTT + STORE_A — kiem tra du lieu sau NTT
//   Test 6: STORE with negative values — kiem tra chuyen doi signed->unsigned
// =============================================================================

module tb_ntt_ram_bridge;

    // ---- Tham so ----
    localparam CLK_PERIOD = 10;
    localparam Q_DIL = 8380417;
    localparam Q_KYB = 3329;

    // ---- Tin hieu ----
    reg         clk, rst_n;

    // Bridge control
    reg         brg_start;
    reg  [1:0]  brg_cmd;
    reg         brg_algo_mode;
    reg  [4:0]  brg_poly_id;
    wire        brg_busy, brg_done;

    // Bridge <-> poly_ram wires
    wire        brg_ram_en, brg_ram_we;
    wire [12:0] brg_ram_addr;
    wire [22:0] brg_ram_wdata;
    wire [22:0] brg_ram_rdata;

    // Bridge <-> ntt_core wires
    wire                brg_ntt_we, brg_ntt_sel;
    wire         [7:0]  brg_ntt_addr;
    wire signed [31:0]  brg_ntt_wdata;
    wire signed [31:0]  brg_ntt_rdata;

    // poly_ram port A: mux giua bridge va external testbench
    reg         ext_ram_en, ext_ram_we;
    reg  [12:0] ext_ram_addr;
    reg  [22:0] ext_ram_wdata;

    wire        pram_a_en    = brg_busy ? brg_ram_en    : ext_ram_en;
    wire        pram_a_we    = brg_busy ? brg_ram_we    : ext_ram_we;
    wire [12:0] pram_a_addr  = brg_busy ? brg_ram_addr  : ext_ram_addr;
    wire [22:0] pram_a_wdata = brg_busy ? brg_ram_wdata : ext_ram_wdata;
    wire [22:0] pram_a_rdata;

    assign brg_ram_rdata = pram_a_rdata;

    // poly_ram port B: khong su dung
    wire [22:0] pram_b_rdata;

    // ntt_core ports: mux giua bridge va external
    reg                 ext_ntt_we, ext_ntt_sel;
    reg          [7:0]  ext_ntt_addr;
    reg  signed [31:0]  ext_ntt_wdata;

    wire                ntt_we    = brg_busy ? brg_ntt_we    : ext_ntt_we;
    wire                ntt_sel   = brg_busy ? brg_ntt_sel   : ext_ntt_sel;
    wire         [7:0]  ntt_addr  = brg_busy ? brg_ntt_addr  : ext_ntt_addr;
    wire signed [31:0]  ntt_wdata = brg_busy ? brg_ntt_wdata : ext_ntt_wdata;
    wire signed [31:0]  ntt_rdata;

    assign brg_ntt_rdata = ntt_rdata;

    // ntt_core control
    reg         ntt_mode;
    reg  [1:0]  ntt_op;
    reg         ntt_start;
    wire        ntt_done;

    // ---- DUT: ntt_ram_bridge ----
    ntt_ram_bridge u_bridge (
        .clk          (clk),
        .rst_n        (rst_n),
        .start        (brg_start),
        .cmd          (brg_cmd),
        .algo_mode    (brg_algo_mode),
        .poly_id      (brg_poly_id),
        .busy         (brg_busy),
        .done         (brg_done),
        .ram_en       (brg_ram_en),
        .ram_we       (brg_ram_we),
        .ram_addr     (brg_ram_addr),
        .ram_wdata    (brg_ram_wdata),
        .ram_rdata    (brg_ram_rdata),
        .ntt_ext_we   (brg_ntt_we),
        .ntt_ext_sel  (brg_ntt_sel),
        .ntt_ext_addr (brg_ntt_addr),
        .ntt_ext_wdata(brg_ntt_wdata),
        .ntt_ext_rdata(brg_ntt_rdata)
    );

    // ---- DUT: poly_ram ----
    poly_ram #(.NUM_POLYS(32), .COEFF_W(23)) u_pram (
        .clk    (clk),
        .a_en   (pram_a_en),
        .a_we   (pram_a_we),
        .a_addr (pram_a_addr),
        .a_wdata(pram_a_wdata),
        .a_rdata(pram_a_rdata),
        .b_en   (1'b0),
        .b_we   (1'b0),
        .b_addr (13'd0),
        .b_wdata(23'd0),
        .b_rdata(pram_b_rdata)
    );

    // ---- DUT: ntt_core ----
    ntt_core u_ntt (
        .clk     (clk),
        .rst_n   (rst_n),
        .mode    (ntt_mode),
        .op      (ntt_op),
        .start   (ntt_start),
        .done    (ntt_done),
        .ext_we  (ntt_we),
        .ext_sel (ntt_sel),
        .ext_addr(ntt_addr),
        .ext_wdata(ntt_wdata),
        .ext_rdata(ntt_rdata)
    );

    // ---- Clock ----
    initial clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // ---- Ket qua ----
    integer pass_count, fail_count, total_tests;
    integer i, err_count;
    reg [22:0] expected_val;
    reg signed [31:0] ntt_val;

    // ---- Task phu tro ----

    // Reset
    task do_reset;
    begin
        rst_n = 0;
        brg_start = 0; brg_cmd = 0; brg_algo_mode = 0; brg_poly_id = 0;
        ext_ram_en = 0; ext_ram_we = 0; ext_ram_addr = 0; ext_ram_wdata = 0;
        ext_ntt_we = 0; ext_ntt_sel = 0; ext_ntt_addr = 0; ext_ntt_wdata = 0;
        ntt_mode = 0; ntt_op = 0; ntt_start = 0;
        repeat (5) @(posedge clk); #1;
        rst_n = 1;
        repeat (2) @(posedge clk); #1;
    end
    endtask

    // Ghi 1 he so vao poly_ram qua external port
    task write_pram;
        input [4:0]  pid;
        input [7:0]  cidx;
        input [22:0] val;
    begin
        @(posedge clk); #1;
        ext_ram_en    = 1;
        ext_ram_we    = 1;
        ext_ram_addr  = {pid, cidx};
        ext_ram_wdata = val;
        @(posedge clk); #1;
        ext_ram_en = 0;
        ext_ram_we = 0;
    end
    endtask

    // Doc 1 he so tu poly_ram qua external port (can 2 chu ky do BRAM)
    task read_pram;
        input  [4:0]  pid;
        input  [7:0]  cidx;
        output [22:0] val;
    begin
        @(posedge clk); #1;
        ext_ram_en   = 1;
        ext_ram_addr = {pid, cidx};
        @(posedge clk); #1;  // BRAM doc tai posedge nay
        @(posedge clk); #1;  // Du lieu co hieu luc tai day
        val = pram_a_rdata;
        ext_ram_en = 0;
    end
    endtask

    // Doc 1 he so tu ntt_core (to hop, doc tuc thoi)
    task read_ntt;
        input        sel;   // 0=mem_a, 1=mem_b
        input  [7:0] addr;
        output signed [31:0] val;
    begin
        ext_ntt_sel  = sel;
        ext_ntt_addr = addr;
        #1;  // cho to hop on dinh
        val = ntt_rdata;
    end
    endtask

    // Ghi 1 he so vao ntt_core
    task write_ntt;
        input        sel;
        input  [7:0] addr;
        input signed [31:0] val;
    begin
        @(posedge clk); #1;
        ext_ntt_we    = 1;
        ext_ntt_sel   = sel;
        ext_ntt_addr  = addr;
        ext_ntt_wdata = val;
        @(posedge clk); #1;
        ext_ntt_we = 0;
    end
    endtask

    // Bat dau bridge va cho done
    task run_bridge;
        input [1:0] cmd_in;
        input       mode_in;
        input [4:0] pid_in;
    begin
        @(posedge clk); #1;
        brg_cmd       = cmd_in;
        brg_algo_mode = mode_in;
        brg_poly_id   = pid_in;
        brg_start     = 1;
        @(posedge clk); #1;
        brg_start = 0;
        // Cho done
        while (!brg_done) begin
            @(posedge clk); #1;
        end
        @(posedge clk); #1; // 1 chu ky sau done
    end
    endtask

    // ---- Main ----
    initial begin
        pass_count = 0;
        fail_count = 0;
        total_tests = 6;

        $display("=== NTT-RAM Bridge Testbench ===");
        $display("");

        do_reset;

        // =============================================================
        // Test 1: LOAD_A — Dilithium
        // Ghi 256 gia tri vao poly_ram slot 3, LOAD vao ntt_core.mem_a
        // =============================================================
        $display("[Test 1] LOAD_A: poly_ram[3] -> ntt_core.mem_a (Dilithium)");

        // Nap du lieu vao poly_ram slot 3
        for (i = 0; i < 256; i = i + 1) begin
            write_pram(5'd3, i[7:0], (i * 12345 + 7) % Q_DIL);
        end

        // Chay bridge LOAD_A
        run_bridge(2'b00, 1'b1, 5'd3);  // cmd=LOAD_A, mode=Dilithium, poly_id=3

        // Kiem tra ntt_core.mem_a
        err_count = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_ntt(1'b0, i[7:0], ntt_val);
            expected_val = (i * 12345 + 7) % Q_DIL;
            if (ntt_val !== {9'd0, expected_val}) begin
                if (err_count < 5)
                    $display("  MISMATCH idx=%0d: got=%0d, exp=%0d",
                             i, ntt_val, expected_val);
                err_count = err_count + 1;
            end
        end
        if (err_count == 0) begin
            $display("  PASS (256 coefficients verified)");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL (%0d mismatches)", err_count);
            fail_count = fail_count + 1;
        end

        // =============================================================
        // Test 2: STORE_A — Dilithium
        // Ghi gia tri vao ntt_core.mem_a, STORE ra poly_ram slot 5
        // =============================================================
        $display("[Test 2] STORE_A: ntt_core.mem_a -> poly_ram[5] (Dilithium)");

        // Nap du lieu vao ntt_core.mem_a (gia tri duong, trong khoang [0, q-1])
        for (i = 0; i < 256; i = i + 1) begin
            write_ntt(1'b0, i[7:0], (i * 54321 + 13) % Q_DIL);
        end

        // Chay bridge STORE_A
        run_bridge(2'b10, 1'b1, 5'd5);  // cmd=STORE_A, mode=Dilithium, poly_id=5

        // Kiem tra poly_ram slot 5
        err_count = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_pram(5'd5, i[7:0], expected_val);
            if (expected_val !== ((i * 54321 + 13) % Q_DIL)) begin
                if (err_count < 5)
                    $display("  MISMATCH idx=%0d: got=%0d, exp=%0d",
                             i, expected_val, (i * 54321 + 13) % Q_DIL);
                err_count = err_count + 1;
            end
        end
        if (err_count == 0) begin
            $display("  PASS (256 coefficients verified)");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL (%0d mismatches)", err_count);
            fail_count = fail_count + 1;
        end

        // =============================================================
        // Test 3: LOAD_B — Kyber
        // Ghi vao poly_ram slot 7, LOAD vao ntt_core.mem_b
        // =============================================================
        $display("[Test 3] LOAD_B: poly_ram[7] -> ntt_core.mem_b (Kyber)");

        for (i = 0; i < 256; i = i + 1) begin
            write_pram(5'd7, i[7:0], (i * 97 + 11) % Q_KYB);
        end

        run_bridge(2'b01, 1'b0, 5'd7);  // cmd=LOAD_B, mode=Kyber, poly_id=7

        err_count = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_ntt(1'b1, i[7:0], ntt_val);
            expected_val = (i * 97 + 11) % Q_KYB;
            if (ntt_val !== {9'd0, expected_val}) begin
                if (err_count < 5)
                    $display("  MISMATCH idx=%0d: got=%0d, exp=%0d",
                             i, ntt_val, expected_val);
                err_count = err_count + 1;
            end
        end
        if (err_count == 0) begin
            $display("  PASS (256 coefficients verified)");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL (%0d mismatches)", err_count);
            fail_count = fail_count + 1;
        end

        // =============================================================
        // Test 4: STORE_B — Kyber
        // Ghi vao ntt_core.mem_b, STORE ra poly_ram slot 9
        // =============================================================
        $display("[Test 4] STORE_B: ntt_core.mem_b -> poly_ram[9] (Kyber)");

        for (i = 0; i < 256; i = i + 1) begin
            write_ntt(1'b1, i[7:0], (i * 23 + 5) % Q_KYB);
        end

        run_bridge(2'b11, 1'b0, 5'd9);  // cmd=STORE_B, mode=Kyber, poly_id=9

        err_count = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_pram(5'd9, i[7:0], expected_val);
            if (expected_val !== ((i * 23 + 5) % Q_KYB)) begin
                if (err_count < 5)
                    $display("  MISMATCH idx=%0d: got=%0d, exp=%0d",
                             i, expected_val, (i * 23 + 5) % Q_KYB);
                err_count = err_count + 1;
            end
        end
        if (err_count == 0) begin
            $display("  PASS (256 coefficients verified)");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL (%0d mismatches)", err_count);
            fail_count = fail_count + 1;
        end

        // =============================================================
        // Test 5: Round-trip LOAD + STORE (khong qua NTT)
        // Nap da thuc vao poly_ram slot 10, LOAD vao ntt_core.mem_a,
        // STORE ra slot 11, so sanh voi du lieu goc.
        // Kiem tra bridge bao toan du lieu qua chuyen doi 23<->32 bit.
        // =============================================================
        $display("[Test 5] Round-trip: LOAD_A + STORE_A, no NTT (Dilithium)");

        // Nap du lieu goc vao poly_ram slot 10
        for (i = 0; i < 256; i = i + 1) begin
            write_pram(5'd10, i[7:0], (i * 7777 + 3) % Q_DIL);
        end

        // LOAD vao ntt_core.mem_a
        run_bridge(2'b00, 1'b1, 5'd10);

        // STORE tu ntt_core.mem_a ra poly_ram slot 11 (khong chay NTT)
        run_bridge(2'b10, 1'b1, 5'd11);

        // So sanh slot 11 voi du lieu goc
        err_count = 0;
        for (i = 0; i < 256; i = i + 1) begin
            read_pram(5'd11, i[7:0], expected_val);
            if (expected_val !== ((i * 7777 + 3) % Q_DIL)) begin
                if (err_count < 5)
                    $display("  MISMATCH idx=%0d: got=%0d, exp=%0d",
                             i, expected_val, (i * 7777 + 3) % Q_DIL);
                err_count = err_count + 1;
            end
        end
        if (err_count == 0) begin
            $display("  PASS (LOAD+STORE round-trip identity, 256 coefficients)");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL (%0d mismatches)", err_count);
            fail_count = fail_count + 1;
        end

        // =============================================================
        // Test 6: STORE with negative values
        // Ghi gia tri am vao ntt_core, kiem tra bridge chuyen doi dung
        // =============================================================
        $display("[Test 6] STORE with negative signed values (Dilithium)");

        // Ghi mix gia tri am va duong vao ntt_core.mem_a
        // -1 mod q = q-1 = 8380416
        write_ntt(1'b0, 8'd0, -32'sd1);
        // -100 mod q = q-100 = 8380317
        write_ntt(1'b0, 8'd1, -32'sd100);
        // -(q-1) mod q = 1
        write_ntt(1'b0, 8'd2, -(Q_DIL - 1));
        // 0 mod q = 0
        write_ntt(1'b0, 8'd3, 32'sd0);
        // q-1 (gia tri duong lon nhat)
        write_ntt(1'b0, 8'd4, Q_DIL - 1);
        // q (gia tri = q, can tru q -> 0)
        write_ntt(1'b0, 8'd5, Q_DIL);
        // q+1 (can tru q -> 1)
        write_ntt(1'b0, 8'd6, Q_DIL + 1);
        // Gia tri duong nho
        write_ntt(1'b0, 8'd7, 32'sd42);

        // Phan con lai: 0
        for (i = 8; i < 256; i = i + 1) begin
            write_ntt(1'b0, i[7:0], 32'sd0);
        end

        // STORE ra poly_ram slot 12
        run_bridge(2'b10, 1'b1, 5'd12);

        // Kiem tra
        err_count = 0;

        // idx=0: -1 -> q-1 = 8380416
        read_pram(5'd12, 8'd0, expected_val);
        if (expected_val !== 23'd8380416) begin
            $display("  MISMATCH idx=0: got=%0d, exp=8380416", expected_val);
            err_count = err_count + 1;
        end

        // idx=1: -100 -> q-100 = 8380317
        read_pram(5'd12, 8'd1, expected_val);
        if (expected_val !== 23'd8380317) begin
            $display("  MISMATCH idx=1: got=%0d, exp=8380317", expected_val);
            err_count = err_count + 1;
        end

        // idx=2: -(q-1) -> 1
        read_pram(5'd12, 8'd2, expected_val);
        if (expected_val !== 23'd1) begin
            $display("  MISMATCH idx=2: got=%0d, exp=1", expected_val);
            err_count = err_count + 1;
        end

        // idx=3: 0 -> 0
        read_pram(5'd12, 8'd3, expected_val);
        if (expected_val !== 23'd0) begin
            $display("  MISMATCH idx=3: got=%0d, exp=0", expected_val);
            err_count = err_count + 1;
        end

        // idx=4: q-1 -> q-1
        read_pram(5'd12, 8'd4, expected_val);
        if (expected_val !== (Q_DIL - 1)) begin
            $display("  MISMATCH idx=4: got=%0d, exp=%0d", expected_val, Q_DIL - 1);
            err_count = err_count + 1;
        end

        // idx=5: q -> 0
        read_pram(5'd12, 8'd5, expected_val);
        if (expected_val !== 23'd0) begin
            $display("  MISMATCH idx=5: got=%0d, exp=0", expected_val);
            err_count = err_count + 1;
        end

        // idx=6: q+1 -> 1
        read_pram(5'd12, 8'd6, expected_val);
        if (expected_val !== 23'd1) begin
            $display("  MISMATCH idx=6: got=%0d, exp=1", expected_val);
            err_count = err_count + 1;
        end

        // idx=7: 42 -> 42
        read_pram(5'd12, 8'd7, expected_val);
        if (expected_val !== 23'd42) begin
            $display("  MISMATCH idx=7: got=%0d, exp=42", expected_val);
            err_count = err_count + 1;
        end

        if (err_count == 0) begin
            $display("  PASS (8 boundary cases verified)");
            pass_count = pass_count + 1;
        end else begin
            $display("  FAIL (%0d mismatches)", err_count);
            fail_count = fail_count + 1;
        end

        // =============================================================
        // Tong ket
        // =============================================================
        $display("");
        $display("=== KET QUA: %0d/%0d PASS ===", pass_count, total_tests);
        if (fail_count > 0)
            $display("!!! %0d test FAILED !!!", fail_count);
        $display("");
        $finish;
    end

    // Timeout bao ve
    initial begin
        #50_000_000;
        $display("TIMEOUT — simulation qua lau!");
        $finish;
    end

endmodule
