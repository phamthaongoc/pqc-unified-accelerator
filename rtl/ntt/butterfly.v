`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 11/25/2026 09:12:03
// Design Name: 
// Module Name: butterfly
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

module butterfly (
    input  wire               mode,       // 0=Kyber, 1=Dilithium
    input  wire               gs,         // 0=Cooley-Tukey (NTT), 1=Gentleman-Sande (INTT)
    input  wire signed [31:0] a,          // r[j]
    input  wire signed [31:0] b,          // r[j+len]
    input  wire signed [31:0] zeta,       // twiddle (miền Montgomery)
    output wire signed [31:0] a_out,      // r[j]     mới
    output wire signed [31:0] b_out       // r[j+len] mới
);
    // ---- hằng số ----
    localparam signed [15:0] KQ    = 16'sd3329;
    localparam signed [15:0] KQINV = -16'sd3327;        // q^-1 mod 2^16
    localparam signed [31:0] DQ    = 32'sd8380417;
    localparam signed [31:0] DQINV = 32'sd58728449;     // q^-1 mod 2^32

    // ---- Chọn toán hạng nhân theo CT/GS ----
    // CT (gs=0): zeta * b          → t, a_out = a+t, b_out = a-t
    // GS (gs=1): zeta * (b - a)    → t, a_out = a+b, b_out = t
    //   (Reference: r[j+len] = fqmul(zeta, r[j+len] - r[j]) → (b - a))
    wire signed [31:0] mul_opA = zeta;
    wire signed [15:0] k_diff  = b[15:0] - a[15:0];     // Kyber: b-a (int16)
    wire signed [31:0] d_diff  = b - a;                  // Dil:   b-a (int32)
    wire signed [31:0] mul_opB = gs ? (mode ? d_diff : {{16{k_diff[15]}}, k_diff})
                                    : b;

    // ---------------- Montgomery reduce — Kyber (int32 -> int16) ----------
    wire signed [31:0] kp    = $signed(mul_opA[15:0]) * $signed(mul_opB[15:0]);
    wire signed [31:0] kmm   = $signed(kp[15:0]) * KQINV;
    wire signed [15:0] kt    = kmm[15:0];
    wire signed [31:0] ktq   = kt * KQ;
    wire signed [31:0] kr    = kp - ktq;
    wire signed [15:0] k_red = kr[31:16];                 // >>> 16

    // -------------- Montgomery reduce — Dilithium (int64 -> int32) --------
    wire signed [63:0] dp    = $signed(mul_opA) * $signed(mul_opB);
    wire signed [63:0] dmm   = $signed(dp[31:0]) * DQINV;
    wire signed [31:0] dt    = dmm[31:0];
    wire signed [63:0] dtq   = $signed(dt) * $signed({{32{DQ[31]}}, DQ});
    wire signed [63:0] dr    = dp - dtq;
    wire signed [31:0] d_red = dr[63:32];                 // >>> 32

    // ---- kết quả Montgomery ----
    wire signed [31:0] t = mode ? d_red : {{16{k_red[15]}}, k_red};

    // ---- CT/GS mux ----
    wire signed [15:0] k_sum_raw  = a[15:0] + b[15:0];
    wire signed [15:0] ka_ct  = a[15:0] + t[15:0];
    wire signed [15:0] kb_ct  = a[15:0] - t[15:0];

    // ---- Barrett reduction on GS Kyber a+b (reference: kyber_barrett_reduce) ----
    // Barrett: v = ((val * 20159) + (1<<25)) >> 26; result = val - v * 3329
    // Prevents int16 overflow accumulation across 7 INTT stages.
    wire signed [31:0] brt_val = {{16{k_sum_raw[15]}}, k_sum_raw};  // sign-extend to 32b
    wire signed [31:0] brt_prod = 32'sd20159 * brt_val;
    wire signed [31:0] brt_bias = brt_prod + 32'sd33554432;         // + 2^25
    wire signed [31:0] brt_t    = brt_bias >>> 26;                  // arithmetic shift
    wire signed [31:0] brt_tq   = brt_t * KQ;
    wire signed [15:0] k_sum    = k_sum_raw - brt_tq[15:0];

    // CT: a_out = a+t, b_out = a-t
    // GS: a_out = a+b (Barrett reduced, Kyber), b_out = t
    assign a_out = gs ? (mode ? (a + b) : {{16{k_sum[15]}}, k_sum})
                      : (mode ? (a + t) : {{16{ka_ct[15]}}, ka_ct});
    assign b_out = gs ? t
                      : (mode ? (a - t) : {{16{kb_ct[15]}}, kb_ct});
endmodule
