`timescale 1ns / 1ps
// Testbench for poly_ram — write 4 polynomials, read back and verify
// Note: #1 after @(posedge clk) avoids race between TB blocking assignments
// and RAM always block (standard testbench practice).
module tb_poly_ram;
    parameter NUM_POLYS = 32;
    parameter COEFF_W   = 23;
    parameter POLY_W    = 5;
    parameter ADDR_W    = POLY_W + 8;

    reg              clk;
    reg              a_en, a_we;
    reg  [ADDR_W-1:0] a_addr;
    reg  [COEFF_W-1:0] a_wdata;
    wire [COEFF_W-1:0] a_rdata;
    reg              b_en, b_we;
    reg  [ADDR_W-1:0] b_addr;
    reg  [COEFF_W-1:0] b_wdata;
    wire [COEFF_W-1:0] b_rdata;

    poly_ram #(.NUM_POLYS(NUM_POLYS)) uut (
        .clk(clk),
        .a_en(a_en), .a_we(a_we), .a_addr(a_addr),
        .a_wdata(a_wdata), .a_rdata(a_rdata),
        .b_en(b_en), .b_we(b_we), .b_addr(b_addr),
        .b_wdata(b_wdata), .b_rdata(b_rdata)
    );

    always #5 clk = ~clk;

    reg [COEFF_W-1:0] poly0 [0:255];
    reg [COEFF_W-1:0] poly1 [0:255];
    reg [COEFF_W-1:0] poly2 [0:255];
    reg [COEFF_W-1:0] poly3 [0:255];
    integer i, errors, pass_cnt, fail_cnt;

    initial begin
        $readmemh("tb/arith/vectors/ram_poly0.hex", poly0);
        $readmemh("tb/arith/vectors/ram_poly1.hex", poly1);
        $readmemh("tb/arith/vectors/ram_poly2.hex", poly2);
        $readmemh("tb/arith/vectors/ram_poly3.hex", poly3);
    end

    initial begin
        clk = 0;
        a_en = 0; a_we = 0; a_addr = 0; a_wdata = 0;
        b_en = 0; b_we = 0; b_addr = 0; b_wdata = 0;
        pass_cnt = 0; fail_cnt = 0;

        #20;

        $display("=== Poly RAM Tests ===");

        // ---- Test 1: Write via port A, read back via port A ----
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            a_en = 1; a_we = 1;
            a_addr = {5'd0, i[7:0]};
            a_wdata = poly0[i];
        end
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            a_en = 1; a_we = 1;
            a_addr = {5'd1, i[7:0]};
            a_wdata = poly1[i];
        end
        @(posedge clk); #1; a_we = 0; a_en = 0;

        // Read back poly 0 via port A
        errors = 0;
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            a_en = 1; a_we = 0;
            a_addr = {5'd0, i[7:0]};
            @(posedge clk); #1;
            if (a_rdata !== poly0[i]) begin
                if (errors < 5) $display("  MISMATCH port A: poly0[%0d] got %h exp %h", i, a_rdata, poly0[i]);
                errors = errors + 1;
            end
        end
        a_en = 0;
        if (errors == 0) begin
            $display("  PASS  Write portA + Read portA (poly0)");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  FAIL  Write portA + Read portA: %0d errors", errors);
            fail_cnt = fail_cnt + 1;
        end

        // ---- Test 2: Write via port B, read back via port B ----
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            b_en = 1; b_we = 1;
            b_addr = {5'd2, i[7:0]};
            b_wdata = poly2[i];
        end
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            b_en = 1; b_we = 1;
            b_addr = {5'd3, i[7:0]};
            b_wdata = poly3[i];
        end
        @(posedge clk); #1; b_we = 0; b_en = 0;

        errors = 0;
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            b_en = 1; b_we = 0;
            b_addr = {5'd2, i[7:0]};
            @(posedge clk); #1;
            if (b_rdata !== poly2[i]) begin
                if (errors < 5) $display("  MISMATCH port B: poly2[%0d] got %h exp %h", i, b_rdata, poly2[i]);
                errors = errors + 1;
            end
        end
        b_en = 0;
        if (errors == 0) begin
            $display("  PASS  Write portB + Read portB (poly2)");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  FAIL  Write portB + Read portB: %0d errors", errors);
            fail_cnt = fail_cnt + 1;
        end

        // ---- Test 3: Dual-port simultaneous read ----
        errors = 0;
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            a_en = 1; a_addr = {5'd0, i[7:0]};
            b_en = 1; b_addr = {5'd2, i[7:0]};
            @(posedge clk); #1;
            if (a_rdata !== poly0[i] || b_rdata !== poly2[i]) begin
                errors = errors + 1;
            end
        end
        a_en = 0; b_en = 0;
        if (errors == 0) begin
            $display("  PASS  Dual-port simultaneous read");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  FAIL  Dual-port simultaneous read: %0d errors", errors);
            fail_cnt = fail_cnt + 1;
        end

        // ---- Test 4: Cross-port read (write A, read B on poly1) ----
        errors = 0;
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk); #1;
            b_en = 1; b_addr = {5'd1, i[7:0]};
            @(posedge clk); #1;
            if (b_rdata !== poly1[i]) begin
                if (errors < 5) $display("  MISMATCH cross: poly1[%0d] got %h exp %h", i, b_rdata, poly1[i]);
                errors = errors + 1;
            end
        end
        b_en = 0;
        if (errors == 0) begin
            $display("  PASS  Cross-port read (writeA readB, poly1)");
            pass_cnt = pass_cnt + 1;
        end else begin
            $display("  FAIL  Cross-port read: %0d errors", errors);
            fail_cnt = fail_cnt + 1;
        end

        $display("--------------------------------------");
        $display("Total: %0d PASS, %0d FAIL", pass_cnt, fail_cnt);
        if (fail_cnt == 0) $display("*** ALL TESTS PASSED ***");
        $finish;
    end
endmodule
