`timescale 1ns/1ps
// Pin-level interface to the rej_uniform DUT (Dilithium matrix-A sampler).
interface rej_uniform_if(input logic clk);
    logic        rst_n;
    logic        start;
    logic        busy;
    logic        done;
    logic [31:0] din;         // SHAKE squeeze word presented to the DUT
    logic        din_valid;
    logic        din_next;    // DUT pulses when it consumes din
    logic [22:0] coeff;
    logic        coeff_valid;
    logic [7:0]  coeff_idx;
endinterface
