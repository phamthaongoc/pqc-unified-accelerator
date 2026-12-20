`timescale 1ns/1ps
// Pin-level interface to ntt_core (RAM-based: load/run/read in IDLE).
interface ntt_if(input logic clk);
    logic               rst_n;
    logic               mode;        // 0=Kyber, 1=Dilithium
    logic [1:0]         op;          // 00=NTT, 01=INTT, 10=PMUL, 11=TOMONT
    logic               start;
    logic               done;
    logic               ext_we;
    logic               ext_sel;     // 0=mem_a, 1=mem_b
    logic [7:0]         ext_addr;
    logic signed [31:0] ext_wdata;
    logic signed [31:0] ext_rdata;
endinterface
