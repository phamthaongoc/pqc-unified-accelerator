// =============================================================================
// Keccak Round Constant Generator
// =============================================================================
// Adapted from freecores/sha3 by Homer Hsing (Apache 2.0 License)
//
// Input:  24-bit one-hot round index (bit k = round k)
// Output: 64-bit round constant
//
// Round constants RC[0..23] only have non-zero bits at positions
// 2^j - 1 for j=0..6, i.e. bits {0, 1, 3, 7, 15, 31, 63}.
// Each output bit is the OR of the round indices where that bit is 1.
// =============================================================================

module keccak_rconst (
    input  wire [23:0] i,
    output reg  [63:0] rc
);

    always @(*) begin
        rc = 64'd0;
        rc[0]  = i[0]  | i[4]  | i[5]  | i[6]  | i[7]  | i[10]
               | i[12] | i[13] | i[14] | i[15] | i[20] | i[22];
        rc[1]  = i[1]  | i[2]  | i[4]  | i[8]  | i[11] | i[12]
               | i[13] | i[15] | i[16] | i[18] | i[19];
        rc[3]  = i[2]  | i[4]  | i[7]  | i[8]  | i[9]  | i[10]
               | i[11] | i[12] | i[13] | i[14] | i[18] | i[19]
               | i[23];
        rc[7]  = i[1]  | i[2]  | i[4]  | i[6]  | i[8]  | i[9]
               | i[12] | i[13] | i[14] | i[17] | i[20] | i[21];
        rc[15] = i[1]  | i[2]  | i[3]  | i[4]  | i[6]  | i[7]
               | i[10] | i[12] | i[14] | i[15] | i[16] | i[18]
               | i[20] | i[21] | i[23];
        rc[31] = i[3]  | i[5]  | i[6]  | i[10] | i[11] | i[12]
               | i[19] | i[20] | i[22] | i[23];
        rc[63] = i[2]  | i[3]  | i[6]  | i[7]  | i[13] | i[14]
               | i[15] | i[16] | i[17] | i[19] | i[20] | i[21]
               | i[23];
    end

endmodule
