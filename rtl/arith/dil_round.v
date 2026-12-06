`timescale 1ns / 1ps
// =============================================================================
// Dilithium Rounding Operations
// =============================================================================
// Implements coefficient-level rounding functions for ML-DSA:
//
// Modes (3 bits):
//   000 = Power2Round:   (r1, r0) where r1=⌈r/2^D⌉, r0=r-r1·2^D
//   001 = Decompose_32:  (r1, r0) with α = 2·γ2  (γ2 = (q-1)/32)
//   010 = Decompose_88:  (r1, r0) with α = 2·γ2  (γ2 = (q-1)/88)
//   011 = HighBits_32:   r1 only (Decompose_32, discard r0)
//   100 = LowBits_32:    r0 only (Decompose_32, discard r1)
//   101 = MakeHint:      h = (r0 > γ2) or (r0 == γ2 and r1 != 0)
//   110 = UseHint_32:    corrected r1 using hint bit (γ2=(q-1)/32)
//   111 = UseHint_88:    corrected r1 using hint bit (γ2=(q-1)/88)
//
// Processes 256 coefficients with handshake (din/dout valid/next).
// For Power2Round and Decompose, outputs TWO values per input:
//   first dout = r1, second dout = r0 (signaled by r0_phase).
// For MakeHint: din is r0, din2 is r1 (needs second input port).
// For UseHint: din is hint (0 or 1), din2 is r (the coefficient).
//
// Dilithium parameters:
//   q = 8380417, D = 13
//   γ2_32 = (q-1)/32 = 261888   (Dilithium2/3)
//   γ2_88 = (q-1)/88 = 95232    (Dilithium5)
// =============================================================================

module dil_round (
    input  wire        clk,
    input  wire        rst_n,

    // Control
    input  wire        start,
    input  wire [2:0]  mode,
    output wire        busy,
    output reg         done,

    // Coefficient input (primary: r for most modes)
    input  wire [22:0] din,
    input  wire        din_valid,
    output reg         din_next,

    // Second input (for MakeHint: r1; for UseHint: r)
    input  wire [22:0] din2,

    // Coefficient output
    output reg  [22:0] dout,
    output reg         dout_valid,
    output reg         r0_phase,     // 1 when outputting r0 (second of pair)
    output wire  [7:0] coeff_idx
);

    localparam [22:0] Q       = 23'd8380417;
    localparam [12:0] D       = 13;         // Power2Round shift
    localparam [22:0] HALF_D  = 23'd4096;   // 2^(D-1) = 4096
    localparam [22:0] MASK_D  = 23'd8191;   // 2^D - 1

    // γ2 values
    localparam [22:0] GAMMA2_32 = 23'd261888;   // (q-1)/32
    localparam [22:0] GAMMA2_88 = 23'd95232;    // (q-1)/88

    // α = 2·γ2
    localparam [22:0] ALPHA_32  = 23'd523776;   // 2 * 261888
    localparam [22:0] ALPHA_88  = 23'd190464;   // 2 * 95232

    // m = ⌈q/α⌉ for each variant
    // For α=523776: m = 16  (since 16*523776 = 8380416 = q-1)
    // For α=190464: m = 44  (since 44*190464 = 8380416 = q-1)

    // FSM
    localparam S_IDLE  = 2'd0,
               S_RUN   = 2'd1,
               S_PAIR  = 2'd2,    // outputting r0 for two-output modes
               S_DONE  = 2'd3;
    reg [1:0] state;

    assign busy = (state != S_IDLE);

    reg [2:0]  mode_reg;
    reg [8:0]  cnt;
    reg [22:0] gamma2_reg, alpha_reg;
    reg [5:0]  m_reg;             // ⌈q/α⌉

    assign coeff_idx = cnt[7:0];

    // Stored r0 for second output phase
    reg [22:0] saved_r0;

    // --- Combinational logic ---

    // Power2Round (FIPS 204, Algorithm 35):
    //   r0_low = r mod 2^D (low D bits, unsigned)
    //   if r0_low > 2^(D-1): r0 = r0_low - 2^D (negative, store as Q + r0)
    //                         r1 = (r >> D) + 1
    //   else:                 r0 = r0_low
    //                         r1 = r >> D
    wire [12:0] p2r_r0_low = din[12:0];       // low D=13 bits
    wire        p2r_r0_neg = (p2r_r0_low > HALF_D[12:0]);
    wire [22:0] p2r_r1_spec = p2r_r0_neg ? ((din >> D) + 23'd1) : (din >> D);
    // Mod-q representation for negative r0: Q - (2^D - r0_low) = (Q - 2^D) + r0_low
    localparam [22:0] Q_MINUS_2D = Q - 23'd8192;   // 8380417 - 8192 = 8372225
    wire [22:0] p2r_r0_spec = p2r_r0_neg ?
                               (Q_MINUS_2D + {10'd0, p2r_r0_low}) :
                               {10'd0, p2r_r0_low};

    // Decompose: r mod q → (r1, r0) where r = r1·α + r0
    // r0 = r mod α (centered)
    // Step 1: r0 = r mod+ α  (centered mod, range (-α/2, α/2])
    // Step 2: if r - r0 == q-1: r1=0, r0=r0-1; else r1 = (r-r0)/α
    //
    // For hardware, we compute:
    //   r0 = r mod α (unsigned), then center
    //   Challenge: division by α. Since α = 2·γ2, and γ2 divides (q-1):
    //     For α=523776: q-1 = 16·α, so r1 ∈ {0..15}
    //     For α=190464: q-1 = 44·α, so r1 ∈ {0..43}
    //
    // Efficient method (from reference code):
    //   r1 = ⌈r / (128 · α/128)⌉ using multiply+shift
    //   But for FPGA, we can use iterative subtraction or lookup.
    //
    // Simpler direct method using the spec:
    //   r0 = r mod α → subtract α until < α
    //   Then center: if r0 > α/2: r0 -= α
    //
    // For hardware efficiency with small m (16 or 44):
    //   r1 = (r + α/2) / α  (truncated)
    //   r0 = r - r1·α
    //   if r0 == (q-1)/2 + 1: special case
    //
    // We use the reference implementation's approach:
    //   r1 = (r + 127) >> 7  (approximate)
    //   This is a known trick that works for specific α values.

    // For Decompose with α = 2·γ2:
    // Reference approach (from CRYSTALS-Dilithium):
    //   r0 = r mod α (centered)
    //   if r - r0 == q-1 then r1=0, r0-=1
    //   else r1 = (r-r0)/α
    //
    // Hardware-friendly: use multiply-shift for division by α.
    // For α=523776: 1/α ≈ 2^(23+9)/523776 = 2^32/523776 ≈ 8197
    //   r1 = (r * 8197) >> 32  (but needs 46-bit multiply)
    // For α=190464: 1/α ≈ 2^32/190464 ≈ 22546
    //   r1 = (r * 22546) >> 32

    // For now, use iterative subtract (fine for m≤44, runs in 1 cycle combinationally)
    reg [22:0] decomp_r0, decomp_r1;
    reg [22:0] dcmp_tmp;
    reg [5:0]  dcmp_cnt;

    always @(*) begin
        dcmp_tmp = din;
        dcmp_cnt = 6'd0;
        // Iterative: subtract α until remainder < α
        // Max iterations: m (16 or 44)
        if (alpha_reg != 23'd0) begin
            // Unrolled comparison — synthesizable for small m
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            // For α_88 (m=44), need 28 more iterations:
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
            if (dcmp_tmp >= alpha_reg) begin dcmp_tmp = dcmp_tmp - alpha_reg; dcmp_cnt = dcmp_cnt + 6'd1; end
        end
        // dcmp_tmp is r mod α (unsigned), dcmp_cnt is r div α (= r1 candidate)
        // Center r0: if r0 > α/2 → r0 = r0 - α, r1 = r1 + 1
        // But we keep unsigned representation; centering means:
        // if dcmp_tmp > γ2 → subtract α (wraps around, represents negative)
        // For the spec: r0 is in (-α/2, α/2]
        decomp_r0 = dcmp_tmp;
        decomp_r1 = {17'd0, dcmp_cnt};

        // Center r0: if r0 > α/2 (= γ2), then r0 -= α (negative)
        // Store negative r0 in mod-q representation: Q + (r0 - α) = (Q - α) + r0
        if (dcmp_tmp > gamma2_reg) begin
            decomp_r0 = (Q - alpha_reg) + dcmp_tmp;
            decomp_r1 = {17'd0, dcmp_cnt} + 23'd1;
        end

        // Special case: if r - r0 == q-1 → r1=0, r0=r0-1
        // This happens when decomp_r1 == m (overflow to 0)
        if (decomp_r1 == {17'd0, m_reg}) begin
            decomp_r1 = 23'd0;
            decomp_r0 = (decomp_r0 == 23'd0) ? (Q - 23'd1) : (decomp_r0 - 23'd1);
        end
    end

    // UseHint logic
    // hint=0: return r1 unchanged
    // hint=1: if r0>0, return (r1+1) mod m; if r0≤0, return (r1-1) mod m
    // Note: "r0>0" in centered representation = r0 < α/2 and r0 != 0
    //       "r0≤0" = r0 >= α/2 (in unsigned) or r0 == 0
    // We get r0 and r1 from decompose of din2 (the coefficient)
    reg [22:0] usehint_result;
    wire [22:0] dcmp2_r0, dcmp2_r1;
    // For UseHint, we need to decompose din2, not din.
    // We'll compute it in a second decompose path.
    // For simplicity, MakeHint/UseHint use din2 as the coefficient to decompose
    // and din as the hint/second operand.

    // --- FSM ---
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            done       <= 1'b0;
            din_next   <= 1'b0;
            dout       <= 23'd0;
            dout_valid <= 1'b0;
            r0_phase   <= 1'b0;
            cnt        <= 9'd0;
            mode_reg   <= 3'd0;
            gamma2_reg <= 23'd0;
            alpha_reg  <= 23'd0;
            m_reg      <= 6'd0;
            saved_r0   <= 23'd0;
        end else begin
            done       <= 1'b0;
            dout_valid <= 1'b0;
            din_next   <= 1'b0;
            r0_phase   <= 1'b0;

            case (state)
            S_IDLE: begin
                if (start) begin
                    state    <= S_RUN;
                    mode_reg <= mode;
                    cnt      <= 9'd0;
                    // Set gamma2/alpha based on mode
                    case (mode)
                        3'd1, 3'd3, 3'd4, 3'd5, 3'd6: begin  // _32 variants
                            gamma2_reg <= GAMMA2_32;
                            alpha_reg  <= ALPHA_32;
                            m_reg      <= 6'd16;
                        end
                        3'd2, 3'd7: begin  // _88 variants
                            gamma2_reg <= GAMMA2_88;
                            alpha_reg  <= ALPHA_88;
                            m_reg      <= 6'd44;
                        end
                        default: begin  // Power2Round doesn't use gamma2
                            gamma2_reg <= 23'd0;
                            alpha_reg  <= 23'd0;
                            m_reg      <= 6'd0;
                        end
                    endcase
                end
            end

            S_RUN: begin
                if (din_valid && !din_next) begin
                    din_next <= 1'b1;

                    case (mode_reg)
                    3'd0: begin // Power2Round — output r1 now, r0 in PAIR state
                        dout       <= p2r_r1_spec;
                        dout_valid <= 1'b1;
                        saved_r0   <= p2r_r0_spec;
                        state      <= S_PAIR;
                    end

                    3'd1, 3'd2: begin // Decompose — output r1 now, r0 in PAIR
                        dout       <= decomp_r1;
                        dout_valid <= 1'b1;
                        saved_r0   <= decomp_r0;
                        state      <= S_PAIR;
                    end

                    3'd3: begin // HighBits_32 — r1 only
                        dout       <= decomp_r1;
                        dout_valid <= 1'b1;
                        cnt <= cnt + 9'd1;
                        if (cnt + 9'd1 == 9'd256)
                            state <= S_DONE;
                    end

                    3'd4: begin // LowBits_32 — r0 only
                        dout       <= decomp_r0;
                        dout_valid <= 1'b1;
                        cnt <= cnt + 9'd1;
                        if (cnt + 9'd1 == 9'd256)
                            state <= S_DONE;
                    end

                    3'd5: begin // MakeHint: din=r0_in, din2=r1_in
                        // h = 1 iff r0 > γ2 OR (r0 == γ2 AND r1 != 0)
                        // In unsigned centered: "r0 > γ2" means the centered r0 < 0
                        // But the actual spec test on the coefficient before decompose
                        // is simpler: z != v
                        // For now: use direct test
                        dout <= (din > gamma2_reg ||
                                (din == gamma2_reg && din2 != 23'd0)) ?
                                23'd1 : 23'd0;
                        dout_valid <= 1'b1;
                        cnt <= cnt + 9'd1;
                        if (cnt + 9'd1 == 9'd256)
                            state <= S_DONE;
                    end

                    3'd6, 3'd7: begin // UseHint: din=hint (0/1), din2=r
                        // Need to decompose din2 — but our combinational
                        // decompose uses din. For UseHint, the approach is:
                        // if hint==0: output = r1 from decompose(din2)
                        // if hint==1 and r0>0: output = (r1+1) mod m
                        // if hint==1 and r0<=0: output = (r1-1+m) mod m
                        // Since we can't decompose din2 in the same comb block
                        // easily, we'll handle this by swapping: for UseHint
                        // modes, the testbench/control should put the coefficient
                        // on din and the hint on din2. We document this.
                        // So: din=coefficient, din2=hint for UseHint.
                        if (din2[0] == 1'b0) begin
                            dout <= decomp_r1;
                        end else begin
                            // Check if r0 > 0 (centered: r0 is positive if < α/2 and != 0)
                            if (decomp_r0 != 23'd0 && decomp_r0 <= gamma2_reg) begin
                                // r0 > 0 → (r1+1) mod m
                                dout <= (decomp_r1 + 23'd1 == {17'd0, m_reg}) ?
                                        23'd0 : decomp_r1 + 23'd1;
                            end else begin
                                // r0 <= 0 → (r1-1+m) mod m
                                dout <= (decomp_r1 == 23'd0) ?
                                        {17'd0, m_reg} - 23'd1 : decomp_r1 - 23'd1;
                            end
                        end
                        dout_valid <= 1'b1;
                        cnt <= cnt + 9'd1;
                        if (cnt + 9'd1 == 9'd256)
                            state <= S_DONE;
                    end

                    default: begin
                        cnt <= cnt + 9'd1;
                        if (cnt + 9'd1 == 9'd256)
                            state <= S_DONE;
                    end
                    endcase
                end
            end

            // Output r0 (second value of pair)
            S_PAIR: begin
                dout       <= saved_r0;
                dout_valid <= 1'b1;
                r0_phase   <= 1'b1;
                cnt        <= cnt + 9'd1;
                if (cnt + 9'd1 == 9'd256)
                    state <= S_DONE;
                else
                    state <= S_RUN;
            end

            S_DONE: begin
                done  <= 1'b1;
                state <= S_IDLE;
            end

            default: state <= S_IDLE;
            endcase
        end
    end

endmodule
