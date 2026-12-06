`timescale 1ns / 1ps
// =============================================================================
// Polynomial RAM — True Dual-Port BRAM
// =============================================================================
// Stores multiple polynomials, each 256 coefficients × 23 bits.
// True dual-port: both ports can read and write independently.
// Inferred as Block RAM (BRAM) by Xilinx Vivado synthesis.
//
// Address format: {poly_id[POLY_W-1:0], coeff_idx[7:0]}
//
// Parameters:
//   NUM_POLYS — number of polynomial slots (power of 2 recommended)
//               Default 32: enough for Dilithium-2 working set
//               Kyber-768 needs ~20, Dilithium-2 needs ~40 polys
//               but many can be reused across pipeline stages
//
// Target: Zynq UltraScale+ (KV260)
//   32 polys × 256 × 23 bits = 188,416 bits ≈ 6 BRAM36
// =============================================================================

module poly_ram #(
    parameter NUM_POLYS = 32,
    parameter COEFF_W   = 23,
    parameter POLY_W    = $clog2(NUM_POLYS),
    parameter ADDR_W    = POLY_W + 8          // poly_id + coeff_idx
)(
    input  wire               clk,

    // Port A — typically used by compute units (NTT, ALU)
    input  wire               a_en,
    input  wire               a_we,
    input  wire [ADDR_W-1:0]  a_addr,
    input  wire [COEFF_W-1:0] a_wdata,
    output reg  [COEFF_W-1:0] a_rdata,

    // Port B — typically used by I/O, codec, control FSM
    input  wire               b_en,
    input  wire               b_we,
    input  wire [ADDR_W-1:0]  b_addr,
    input  wire [COEFF_W-1:0] b_wdata,
    output reg  [COEFF_W-1:0] b_rdata
);

    // Total memory depth
    localparam DEPTH = NUM_POLYS * 256;

    // Memory array — Vivado infers BRAM from this pattern
    (* ram_style = "block" *)
    reg [COEFF_W-1:0] mem [0:DEPTH-1];

    // Port A: synchronous read-first
    always @(posedge clk) begin
        if (a_en) begin
            a_rdata <= mem[a_addr];
            if (a_we)
                mem[a_addr] <= a_wdata;
        end
    end

    // Port B: synchronous read-first
    always @(posedge clk) begin
        if (b_en) begin
            b_rdata <= mem[b_addr];
            if (b_we)
                mem[b_addr] <= b_wdata;
        end
    end

    // Helper function: build full address from poly_id and coeff_idx
    // (for use in testbenches and control logic)
    function [ADDR_W-1:0] poly_addr;
        input [POLY_W-1:0] poly_id;
        input [7:0]        coeff_idx;
        poly_addr = {poly_id, coeff_idx};
    endfunction

endmodule
