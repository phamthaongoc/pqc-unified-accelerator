`timescale 1ns / 1ps
// Testbench for poly_alu — ADD, SUB, COPY, NEG for Kyber and Dilithium
module tb_poly_alu;
    reg         clk, rst_n;
    reg         start, algo_mode;
    reg  [1:0]  op;
    reg  [4:0]  poly_a_id, poly_b_id, poly_dst_id;
    wire        busy, done;

    // RAM port A wires (from ALU)
    wire        alu_a_en, alu_a_we;
    wire [12:0] alu_a_addr;
    wire [22:0] alu_a_wdata;
    wire [22:0] alu_a_rdata;

    // RAM port B wires (from ALU)
    wire        alu_b_en, alu_b_we;
    wire [12:0] alu_b_addr;
    wire [22:0] alu_b_wdata;
    wire [22:0] alu_b_rdata;

    // Muxed RAM port A: ALU or testbench
    reg         tb_a_en, tb_a_we;
    reg  [12:0] tb_a_addr;
    reg  [22:0] tb_a_wdata;

    wire        mux_a_en   = busy ? alu_a_en   : tb_a_en;
    wire        mux_a_we   = busy ? alu_a_we   : tb_a_we;
    wire [12:0] mux_a_addr = busy ? alu_a_addr : tb_a_addr;
    wire [22:0] mux_a_wdata= busy ? alu_a_wdata: tb_a_wdata;

    // Muxed RAM port B: ALU or testbench
    reg         tb_b_en;
    reg  [12:0] tb_b_addr;

    wire        mux_b_en   = busy ? alu_b_en   : tb_b_en;
    wire        mux_b_we   = busy ? alu_b_we   : 1'b0;
    wire [12:0] mux_b_addr = busy ? alu_b_addr : tb_b_addr;
    wire [22:0] mux_b_wdata= busy ? alu_b_wdata: 23'd0;

    // Instantiate poly_ram
    poly_ram #(.NUM_POLYS(32)) u_ram (
        .clk(clk),
        .a_en(mux_a_en), .a_we(mux_a_we), .a_addr(mux_a_addr),
        .a_wdata(mux_a_wdata), .a_rdata(alu_a_rdata),
        .b_en(mux_b_en), .b_we(mux_b_we), .b_addr(mux_b_addr),
        .b_wdata(mux_b_wdata), .b_rdata(alu_b_rdata)
    );

    // Instantiate poly_alu
    poly_alu uut (
        .clk(clk), .rst_n(rst_n),
        .start(start), .algo_mode(algo_mode), .op(op),
        .poly_a_id(poly_a_id), .poly_b_id(poly_b_id), .poly_dst_id(poly_dst_id),
        .busy(busy), .done(done),
        .ram_a_en(alu_a_en), .ram_a_we(alu_a_we),
        .ram_a_addr(alu_a_addr), .ram_a_wdata(alu_a_wdata),
        .ram_a_rdata(alu_a_rdata),
        .ram_b_en(alu_b_en), .ram_b_we(alu_b_we),
        .ram_b_addr(alu_b_addr), .ram_b_wdata(alu_b_wdata),
        .ram_b_rdata(alu_b_rdata)
    );

    always #5 clk = ~clk;

    // Test data storage
    reg [22:0] vec_a [0:255];
    reg [22:0] vec_b [0:255];
    reg [22:0] vec_exp [0:255];

    integer i, errors, pass_cnt, fail_cnt;

    // Task: load poly into RAM slot via port A
    // Note: #1 after @(posedge clk) avoids race with RAM always block
    task load_poly;
        input [4:0] slot;
        input integer use_b; // 0=use vec_a, 1=use vec_b
        integer j;
        begin
            for (j = 0; j < 256; j = j + 1) begin
                @(posedge clk); #1;
                tb_a_en = 1; tb_a_we = 1;
                tb_a_addr = {slot, j[7:0]};
                tb_a_wdata = use_b ? vec_b[j] : vec_a[j];
            end
            @(posedge clk); #1;
            tb_a_en = 0; tb_a_we = 0;
        end
    endtask

    // Task: read poly from RAM and compare to expected
    task check_result;
        input [4:0] slot;
        input [8*20-1:0] label;
        integer j;
        reg [22:0] got;
        begin
            errors = 0;
            for (j = 0; j < 256; j = j + 1) begin
                @(posedge clk); #1;
                tb_b_en = 1;
                tb_b_addr = {slot, j[7:0]};
                @(posedge clk); #1;
                got = alu_b_rdata;
                if (got !== vec_exp[j]) begin
                    if (errors < 5)
                        $display("  MISMATCH %0s [%0d]: got %h exp %h", label, j, got, vec_exp[j]);
                    errors = errors + 1;
                end
            end
            tb_b_en = 0;
            if (errors == 0) begin
                $display("  PASS  %0s", label);
                pass_cnt = pass_cnt + 1;
            end else begin
                $display("  FAIL  %0s: %0d errors", label, errors);
                fail_cnt = fail_cnt + 1;
            end
        end
    endtask

    // Task: run ALU operation
    task run_alu;
        input        mode;
        input [1:0]  operation;
        input [4:0]  pa, pb, pd;
        begin
            @(posedge clk); #1;
            algo_mode = mode;
            op = operation;
            poly_a_id = pa;
            poly_b_id = pb;
            poly_dst_id = pd;
            start = 1;
            @(posedge clk); #1;
            start = 0;
            wait(done);
            @(posedge clk); #1;
        end
    endtask

    initial begin
        clk = 0; rst_n = 0; start = 0;
        algo_mode = 0; op = 0;
        poly_a_id = 0; poly_b_id = 0; poly_dst_id = 0;
        tb_a_en = 0; tb_a_we = 0; tb_a_addr = 0; tb_a_wdata = 0;
        tb_b_en = 0; tb_b_addr = 0;
        pass_cnt = 0; fail_cnt = 0;

        #20 rst_n = 1;
        #10;

        $display("=== Poly ALU Tests ===");

        // ---- Kyber tests ----
        $readmemh("tb/arith/vectors/alu_ky_a.hex", vec_a);
        $readmemh("tb/arith/vectors/alu_ky_b.hex", vec_b);

        // Load A into slot 0, B into slot 1
        load_poly(5'd0, 0);
        load_poly(5'd1, 1);

        // ADD → slot 2
        $readmemh("tb/arith/vectors/alu_ky_add.hex", vec_exp);
        run_alu(0, 2'b00, 5'd0, 5'd1, 5'd2);
        check_result(5'd2, "Kyber ADD");

        // SUB → slot 3
        $readmemh("tb/arith/vectors/alu_ky_sub.hex", vec_exp);
        run_alu(0, 2'b01, 5'd0, 5'd1, 5'd3);
        check_result(5'd3, "Kyber SUB");

        // COPY → slot 4
        $readmemh("tb/arith/vectors/alu_ky_copy.hex", vec_exp);
        run_alu(0, 2'b10, 5'd0, 5'd1, 5'd4);
        check_result(5'd4, "Kyber COPY");

        // NEG → slot 5
        $readmemh("tb/arith/vectors/alu_ky_neg.hex", vec_exp);
        run_alu(0, 2'b11, 5'd0, 5'd1, 5'd5);
        check_result(5'd5, "Kyber NEG");

        // ---- Dilithium tests ----
        $readmemh("tb/arith/vectors/alu_dil_a.hex", vec_a);
        $readmemh("tb/arith/vectors/alu_dil_b.hex", vec_b);

        load_poly(5'd8, 0);
        load_poly(5'd9, 1);

        // ADD
        $readmemh("tb/arith/vectors/alu_dil_add.hex", vec_exp);
        run_alu(1, 2'b00, 5'd8, 5'd9, 5'd10);
        check_result(5'd10, "Dilithium ADD");

        // SUB
        $readmemh("tb/arith/vectors/alu_dil_sub.hex", vec_exp);
        run_alu(1, 2'b01, 5'd8, 5'd9, 5'd11);
        check_result(5'd11, "Dilithium SUB");

        // COPY
        $readmemh("tb/arith/vectors/alu_dil_copy.hex", vec_exp);
        run_alu(1, 2'b10, 5'd8, 5'd9, 5'd12);
        check_result(5'd12, "Dilithium COPY");

        // NEG
        $readmemh("tb/arith/vectors/alu_dil_neg.hex", vec_exp);
        run_alu(1, 2'b11, 5'd8, 5'd9, 5'd13);
        check_result(5'd13, "Dilithium NEG");

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", pass_cnt, fail_cnt);
        if (fail_cnt == 0) $display("*** ALL TESTS PASSED ***");
        $finish;
    end

    // Timeout
    initial begin
        #5000000;
        $display("TIMEOUT");
        $finish;
    end
endmodule
