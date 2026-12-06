`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/25/2026 09:18:41
// Design Name: 
// Module Name: twiddle_rom
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

// MEM_DIR: tiền tố đường dẫn tới file .mem. Sim (iverilog) truyền đường dẫn
// tuyệt đối qua -D MEM_DIR=...; trong Vivado để trống và add .mem vào project.
`ifndef MEM_DIR
  `define MEM_DIR ""
`endif
module twiddle_rom #(
    parameter KFILE = "kyber_zetas.mem",
    parameter DFILE = "dilithium_zetas.mem"
)(
    input  wire               clk,
    input  wire               mode,     // 0=Kyber, 1=Dilithium
    input  wire        [7:0]  addr,     // chỉ số k
    output reg  signed [31:0] zeta
);
    reg signed [31:0] krom [0:127];
    reg signed [31:0] drom [0:255];
    initial begin
        $readmemh({`MEM_DIR, KFILE}, krom);
        $readmemh({`MEM_DIR, DFILE}, drom);
    end
    always @(posedge clk)
        zeta <= mode ? drom[addr] : krom[addr[6:0]];
endmodule
