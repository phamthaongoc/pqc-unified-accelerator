`timescale 1ns / 1ps
// =============================================================================
// mont_mul — Montgomery multiplier tổ hợp cho Kyber & Dilithium
// =============================================================================
// Tính:  result = a * b * R^{-1} mod q   (xấp xỉ, trong miền [-q, q))
//
// mode = 0 (Kyber):     R = 2^16,  q = 3329,     QINV = -3327 (mod 2^16)
// mode = 1 (Dilithium): R = 2^32,  q = 8380417,  QINV = 58728449 (mod 2^32)
//
// Với Kyber:
//   product = a * b                              (int32 × int32 → int64, nhưng thực tế ≤ 32-bit vì a,b ∈ int16 range)
//   t = (int16)(product) * QINV  → ép int16
//   result = (product - t * q) >> 16             → int16 range
//
// Với Dilithium:
//   product = a * b                              (int32 × int32 → int64)
//   t = (int32)(product) * QINV  → ép int32
//   result = (product - t * q) >> 32             → int32 range
// =============================================================================

module mont_mul (
    input  wire               mode,       // 0 = Kyber, 1 = Dilithium
    input  wire signed [31:0] a,
    input  wire signed [31:0] b,
    output wire signed [31:0] result
);

    // ---- Kyber constants (q = 3329) ----
    localparam signed [15:0] KY_QINV = -16'sd3327;     // q^-1 mod 2^16
    localparam signed [31:0] KY_Q    =  32'sd3329;

    // ---- Dilithium constants (q = 8380417) ----
    localparam signed [31:0] DIL_QINV = 32'sd58728449;  // q^-1 mod 2^32
    localparam signed [31:0] DIL_Q    = 32'sd8380417;

    // ---- Product a × b ----
    wire signed [63:0] product = $signed(a) * $signed(b);

    // ==== Kyber path ====
    // t = (int16)(product) * QINV → ép int16
    wire signed [15:0] ky_lo   = product[15:0];           // (int16) product
    wire signed [31:0] ky_t32  = ky_lo * KY_QINV;         // 16×16 → 32-bit
    wire signed [15:0] ky_t    = ky_t32[15:0];             // ép int16
    // (product - t*q) >> 16
    wire signed [31:0] ky_tq   = $signed(ky_t) * KY_Q;    // 16×32 → 32-bit ok
    wire signed [31:0] ky_prod = product[31:0];            // int32 phần thấp
    wire signed [31:0] ky_diff = ky_prod - ky_tq;
    wire signed [15:0] ky_res  = ky_diff[31:16];           // arithmetic >> 16 = lấy [31:16] signed

    // ==== Dilithium path ====
    // t = (int32)(product) * QINV → ép int32
    wire signed [31:0] dil_lo  = product[31:0];            // (int32) product
    wire signed [63:0] dil_t64 = dil_lo * DIL_QINV;       // 32×32 → 64-bit
    wire signed [31:0] dil_t   = dil_t64[31:0];            // ép int32
    // (product - t*q) >> 32
    wire signed [63:0] dil_tq  = $signed(dil_t) * $signed(DIL_Q);   // 32×32 → 64-bit
    wire signed [63:0] dil_diff = product - dil_tq;
    wire signed [31:0] dil_res  = dil_diff[63:32];         // arithmetic >> 32

    // ---- mux kết quả ----
    assign result = mode ? dil_res : {{16{ky_res[15]}}, ky_res};

endmodule
