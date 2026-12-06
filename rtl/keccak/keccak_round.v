// =============================================================================
// Keccak-f[1600] Single Round — Combinational
// =============================================================================
// Adapted from freecores/sha3 by Homer Hsing (Apache 2.0 License)
// Original: https://github.com/freecores/sha3
//
// All five Keccak steps (theta, rho, pi, chi, iota) in one combinational path.
// Input/output: 1600-bit state, 64-bit round constant.
//
// Lane layout: lane A[x][y] occupies state[1599-64*(5y+x) : 1536-64*(5y+x)]
// Bit ordering within lane: bit 63 at high_pos, bit 0 at low_pos
// =============================================================================

`define KR_low_pos(x,y)        `KR_high_pos(x,y) - 63
`define KR_high_pos(x,y)       1599 - 64*(5*y+x)
`define KR_add_1(x)            (x == 4 ? 0 : x + 1)
`define KR_add_2(x)            (x == 3 ? 0 : x == 4 ? 1 : x + 2)
`define KR_sub_1(x)            (x == 0 ? 4 : x - 1)
`define KR_rot_up(in, n)       {in[63-n:0], in[63:63-n+1]}
`define KR_rot_up_1(in)        {in[62:0], in[63]}

module keccak_round (
    input  wire [1599:0] in,
    input  wire [63:0]   round_const,
    output wire [1599:0] out
);

    wire [63:0] a[4:0][4:0];         // Input lanes
    wire [63:0] b[4:0];              // Column parities (theta)
    wire [63:0] c[4:0][4:0];        // After theta
    wire [63:0] d[4:0][4:0];        // After rho
    wire [63:0] e[4:0][4:0];        // After pi
    wire [63:0] f[4:0][4:0];        // After chi
    wire [63:0] g[4:0][4:0];        // After iota

    genvar x, y;

    // Unpack input state into 5x5 lane array
    generate
        for (y = 0; y < 5; y = y + 1) begin : L0
            for (x = 0; x < 5; x = x + 1) begin : L1
                assign a[x][y] = in[`KR_high_pos(x,y) : `KR_low_pos(x,y)];
            end
        end
    endgenerate

    // --- Step 1: theta ---
    // Column parity: b[x] = XOR of all lanes in column x
    generate
        for (x = 0; x < 5; x = x + 1) begin : L2
            assign b[x] = a[x][0] ^ a[x][1] ^ a[x][2] ^ a[x][3] ^ a[x][4];
        end
    endgenerate

    // c[x][y] = a[x][y] XOR b[x-1] XOR rot(b[x+1], 1)
    generate
        for (y = 0; y < 5; y = y + 1) begin : L3
            for (x = 0; x < 5; x = x + 1) begin : L4
                assign c[x][y] = a[x][y] ^ b[`KR_sub_1(x)]
                                           ^ `KR_rot_up_1(b[`KR_add_1(x)]);
            end
        end
    endgenerate

    // --- Step 2: rho (lane rotation) ---
    assign d[0][0] = c[0][0];
    assign d[1][0] = `KR_rot_up_1(c[1][0]);
    assign d[2][0] = `KR_rot_up(c[2][0], 62);
    assign d[3][0] = `KR_rot_up(c[3][0], 28);
    assign d[4][0] = `KR_rot_up(c[4][0], 27);
    assign d[0][1] = `KR_rot_up(c[0][1], 36);
    assign d[1][1] = `KR_rot_up(c[1][1], 44);
    assign d[2][1] = `KR_rot_up(c[2][1], 6);
    assign d[3][1] = `KR_rot_up(c[3][1], 55);
    assign d[4][1] = `KR_rot_up(c[4][1], 20);
    assign d[0][2] = `KR_rot_up(c[0][2], 3);
    assign d[1][2] = `KR_rot_up(c[1][2], 10);
    assign d[2][2] = `KR_rot_up(c[2][2], 43);
    assign d[3][2] = `KR_rot_up(c[3][2], 25);
    assign d[4][2] = `KR_rot_up(c[4][2], 39);
    assign d[0][3] = `KR_rot_up(c[0][3], 41);
    assign d[1][3] = `KR_rot_up(c[1][3], 45);
    assign d[2][3] = `KR_rot_up(c[2][3], 15);
    assign d[3][3] = `KR_rot_up(c[3][3], 21);
    assign d[4][3] = `KR_rot_up(c[4][3], 8);
    assign d[0][4] = `KR_rot_up(c[0][4], 18);
    assign d[1][4] = `KR_rot_up(c[1][4], 2);
    assign d[2][4] = `KR_rot_up(c[2][4], 61);
    assign d[3][4] = `KR_rot_up(c[3][4], 56);
    assign d[4][4] = `KR_rot_up(c[4][4], 14);

    // --- Step 3: pi (lane permutation) ---
    // e[y][2x+3y mod 5] = d[x][y]
    assign e[0][0] = d[0][0];
    assign e[0][2] = d[1][0];
    assign e[0][4] = d[2][0];
    assign e[0][1] = d[3][0];
    assign e[0][3] = d[4][0];
    assign e[1][3] = d[0][1];
    assign e[1][0] = d[1][1];
    assign e[1][2] = d[2][1];
    assign e[1][4] = d[3][1];
    assign e[1][1] = d[4][1];
    assign e[2][1] = d[0][2];
    assign e[2][3] = d[1][2];
    assign e[2][0] = d[2][2];
    assign e[2][2] = d[3][2];
    assign e[2][4] = d[4][2];
    assign e[3][4] = d[0][3];
    assign e[3][1] = d[1][3];
    assign e[3][3] = d[2][3];
    assign e[3][0] = d[3][3];
    assign e[3][2] = d[4][3];
    assign e[4][2] = d[0][4];
    assign e[4][4] = d[1][4];
    assign e[4][1] = d[2][4];
    assign e[4][3] = d[3][4];
    assign e[4][0] = d[4][4];

    // --- Step 4: chi (non-linear mixing) ---
    // f[x][y] = e[x][y] XOR (NOT e[x+1][y] AND e[x+2][y])
    generate
        for (y = 0; y < 5; y = y + 1) begin : L5
            for (x = 0; x < 5; x = x + 1) begin : L6
                assign f[x][y] = e[x][y] ^ ((~e[`KR_add_1(x)][y]) & e[`KR_add_2(x)][y]);
            end
        end
    endgenerate

    // --- Step 5: iota (round constant addition to lane[0][0]) ---
    // Only bits 0,1,3,7,15,31,63 of the round constant are used
    generate
        for (x = 0; x < 64; x = x + 1) begin : L60
            if (x==0 || x==1 || x==3 || x==7 || x==15 || x==31 || x==63)
                assign g[0][0][x] = f[0][0][x] ^ round_const[x];
            else
                assign g[0][0][x] = f[0][0][x];
        end
    endgenerate

    generate
        for (y = 0; y < 5; y = y + 1) begin : L7
            for (x = 0; x < 5; x = x + 1) begin : L8
                if (x != 0 || y != 0)
                    assign g[x][y] = f[x][y];
            end
        end
    endgenerate

    // Pack output state from 5x5 lane array
    generate
        for (y = 0; y < 5; y = y + 1) begin : L99
            for (x = 0; x < 5; x = x + 1) begin : L100
                assign out[`KR_high_pos(x,y) : `KR_low_pos(x,y)] = g[x][y];
            end
        end
    endgenerate

endmodule

`undef KR_low_pos
`undef KR_high_pos
`undef KR_add_1
`undef KR_add_2
`undef KR_sub_1
`undef KR_rot_up
`undef KR_rot_up_1
