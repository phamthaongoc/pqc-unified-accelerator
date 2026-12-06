// =============================================================================
// Keccak/SHAKE/SHA3 Absorb-Squeeze Controller
// =============================================================================
// Supports: SHAKE-128, SHAKE-256, SHA3-256, SHA3-512
// Uses freecores Keccak-f[1600] round (1 round/cycle, 24 cycles/permutation)
//
// Absorb: 32-bit words, little-endian byte order (FIPS 202)
// Squeeze: 32-bit words, unlimited for SHAKE (XOF), fixed for SHA3
//
// State layout: 50 x 32-bit words
//   st[2*lane]   = high 32 bits of lane (bits 63:32)
//   st[2*lane+1] = low  32 bits of lane (bits 31:0)
//
// FIPS 202 byte-to-state mapping:
//   Input word p  maps to state array index (p ^ 1)
//   This handles the byte-swap between FIPS 202 little-endian lanes
//   and round.v's internal big-endian lane order.
//
// Timing (per permutation): 24 clock cycles
// Timing (per rate block): rate_words + 24 cycles
//   SHAKE-128: 42 + 24 = 66 cycles
//   SHAKE-256: 34 + 24 = 58 cycles
//   SHA3-512:  18 + 24 = 42 cycles
// =============================================================================

module keccak_top (
    input  wire        clk,
    input  wire        rst_n,

    // Control
    input  wire [1:0]  func_sel,  // 00=SHAKE128, 01=SHAKE256, 10=SHA3-256, 11=SHA3-512
    input  wire        start,     // Pulse: begin new hash (clears state)
    output wire        busy,

    // Absorb interface (FIPS 202 byte order: little-endian within 32-bit words)
    input  wire [31:0] din,
    input  wire        din_valid,
    output wire        din_ready,
    input  wire        din_last,  // This is the last input word
    input  wire [1:0]  din_num,   // Valid bytes in last word: 0=4, 1=1, 2=2, 3=3

    // Squeeze interface
    output wire [31:0] dout,
    output wire        dout_valid,
    input  wire        dout_next  // Advance to next output word
);

    // =========================================================================
    // Function encoding
    // =========================================================================
    localparam SHAKE128 = 2'd0;
    localparam SHAKE256 = 2'd1;
    localparam SHA3_256 = 2'd2;
    localparam SHA3_512 = 2'd3;

    // =========================================================================
    // FSM states
    // =========================================================================
    localparam [2:0] S_IDLE    = 3'd0,
                     S_ABSORB  = 3'd1,
                     S_PAD     = 3'd2,
                     S_PERMUTE = 3'd3,
                     S_SQUEEZE = 3'd4;

    // Post-permutation destination
    localparam [1:0] AP_ABSORB  = 2'd0,  // Continue absorbing (rate block full)
                     AP_PAD     = 2'd1,  // Padding in new block
                     AP_SQUEEZE = 2'd2,  // Start squeezing (after final perm)
                     AP_SQ_NEXT = 2'd3;  // Continue squeeze (next block)

    // =========================================================================
    // Registers
    // =========================================================================
    reg [2:0]  fsm;
    reg [1:0]  func_r;             // Latched function select
    reg [5:0]  word_cnt;           // Word counter for absorb/squeeze
    reg [23:0] rc_shift;           // One-hot round counter (shift register)
    reg        pad_phase;          // 0: domain sep, 1: end byte
    reg [1:0]  after_perm;         // Where to go after permutation
    reg        need_pad_new_block; // Pad goes in a fresh block

    // State as 50 x 32-bit words
    reg [31:0] st [0:49];

    // Latched padding info (from din_last moment)
    reg [5:0]  pad_wc;             // word_cnt at din_last
    reg [1:0]  pad_dn;             // din_num at din_last

    // =========================================================================
    // Function-dependent parameters
    // =========================================================================
    // Rate in 32-bit words
    wire [5:0] rate_words = (func_r == SHAKE128) ? 6'd42 :
                            (func_r == SHA3_512) ? 6'd18 : 6'd34;

    // Domain separator byte
    wire [7:0] domain_sep = func_r[1] ? 8'h06 : 8'h1F;

    // Output length for SHA3 (in 32-bit words)
    wire [4:0] hash_words = (func_r == SHA3_256) ? 5'd8 : 5'd16;

    // Is this a SHAKE (XOF) function?
    wire is_shake = ~func_r[1];

    // =========================================================================
    // Flatten state for round function
    // =========================================================================
    wire [1599:0] state_flat;
    genvar gi;
    generate
        for (gi = 0; gi < 50; gi = gi + 1) begin : GEN_FLAT
            assign state_flat[1599 - 32*gi -: 32] = st[gi];
        end
    endgenerate

    // =========================================================================
    // Keccak round instantiation
    // =========================================================================
    wire [63:0]   rc;
    wire [1599:0] round_out;

    keccak_rconst u_rconst (
        .i  (rc_shift),
        .rc (rc)
    );

    keccak_round u_round (
        .in          (state_flat),
        .round_const (rc),
        .out         (round_out)
    );

    // =========================================================================
    // Output / handshake signals
    // =========================================================================
    assign busy      = (fsm != S_IDLE);
    assign din_ready = (fsm == S_ABSORB);
    assign dout       = st[word_cnt ^ 6'd1];  // FIPS 202 byte-swap mapping
    assign dout_valid = (fsm == S_SQUEEZE);

    // =========================================================================
    // Padding calculations
    // =========================================================================
    // Byte position where domain separator goes
    wire [2:0] valid_bytes = (pad_dn == 2'd0) ? 3'd4 : {1'b0, pad_dn};
    wire [7:0] pad_byte_pos = need_pad_new_block ? 8'd0
                              : {pad_wc, 2'b00} + {5'd0, valid_bytes};

    wire [5:0] ds_word = pad_byte_pos[7:2];   // Which 32-bit word
    wire [1:0] ds_byte = pad_byte_pos[1:0];   // Which byte within word

    // End byte (0x80) always at byte 3 of last rate word (since rate % 4 == 0)
    wire [5:0] end_word = rate_words - 6'd1;

    // Build XOR data for domain separator
    reg [31:0] ds_xor;
    always @(*) begin
        case (ds_byte)
            2'd0: ds_xor = {24'd0, domain_sep};
            2'd1: ds_xor = {16'd0, domain_sep, 8'd0};
            2'd2: ds_xor = {8'd0,  domain_sep, 16'd0};
            2'd3: ds_xor = {domain_sep, 24'd0};
        endcase
    end

    // End marker: 0x80 at byte 3
    wire [31:0] end_xor = 32'h80_00_00_00;

    // State array indices (apply byte-swap mapping)
    wire [5:0] ds_st_idx  = ds_word  ^ 6'd1;
    wire [5:0] end_st_idx = end_word ^ 6'd1;

    // =========================================================================
    // Last-word mask
    // =========================================================================
    reg [31:0] din_masked;
    always @(*) begin
        case (din_num)
            2'd0: din_masked = din;                     // 4 valid bytes
            2'd1: din_masked = {24'd0, din[7:0]};       // 1 valid byte
            2'd2: din_masked = {16'd0, din[15:0]};      // 2 valid bytes
            2'd3: din_masked = {8'd0,  din[23:0]};      // 3 valid bytes
        endcase
    end

    // =========================================================================
    // Main FSM
    // =========================================================================
    integer j;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fsm       <= S_IDLE;
            func_r    <= 2'd0;
            word_cnt  <= 6'd0;
            rc_shift  <= 24'd0;
            pad_phase <= 1'b0;
            after_perm <= AP_ABSORB;
            need_pad_new_block <= 1'b0;
            pad_wc    <= 6'd0;
            pad_dn    <= 2'd0;
            for (j = 0; j < 50; j = j + 1) st[j] <= 32'd0;

        end else if (start) begin
            // Hard reset: begin new hash regardless of current state
            fsm       <= S_ABSORB;
            func_r    <= func_sel;
            word_cnt  <= 6'd0;
            rc_shift  <= 24'd0;
            pad_phase <= 1'b0;
            after_perm <= AP_ABSORB;
            need_pad_new_block <= 1'b0;
            pad_wc    <= 6'd0;
            pad_dn    <= 2'd0;
            for (j = 0; j < 50; j = j + 1) st[j] <= 32'd0;

        end else begin
            case (fsm)

            // -----------------------------------------------------------------
            S_IDLE: begin
                // Wait for start (handled above)
            end

            // -----------------------------------------------------------------
            S_ABSORB: begin
                if (din_valid) begin
                    if (din_last) begin
                        // Absorb last (possibly partial) word
                        st[word_cnt ^ 6'd1] <= st[word_cnt ^ 6'd1] ^ din_masked;

                        // Latch pad info
                        pad_wc <= word_cnt;
                        pad_dn <= din_num;

                        // Check if message fills rate block exactly
                        if (din_num == 2'd0 && word_cnt == rate_words - 6'd1) begin
                            // Full rate block consumed → permute, then pad in new block
                            need_pad_new_block <= 1'b1;
                            after_perm <= AP_PAD;
                            rc_shift   <= 24'd1;
                            fsm        <= S_PERMUTE;
                        end else begin
                            // Normal case: pad in current block
                            need_pad_new_block <= 1'b0;
                            pad_phase <= 1'b0;
                            fsm       <= S_PAD;
                        end
                    end else begin
                        // Absorb full word
                        st[word_cnt ^ 6'd1] <= st[word_cnt ^ 6'd1] ^ din;

                        if (word_cnt == rate_words - 6'd1) begin
                            // Rate block full → permute, then continue absorbing
                            word_cnt   <= 6'd0;
                            after_perm <= AP_ABSORB;
                            rc_shift   <= 24'd1;
                            fsm        <= S_PERMUTE;
                        end else begin
                            word_cnt <= word_cnt + 6'd1;
                        end
                    end
                end
            end

            // -----------------------------------------------------------------
            S_PAD: begin
                if (!pad_phase) begin
                    // Phase 0: XOR domain separator byte
                    st[ds_st_idx] <= st[ds_st_idx] ^ ds_xor;
                    pad_phase <= 1'b1;
                end else begin
                    // Phase 1: XOR 0x80 at last byte of rate block
                    st[end_st_idx] <= st[end_st_idx] ^ end_xor;
                    // Now trigger final permutation
                    after_perm <= AP_SQUEEZE;
                    rc_shift   <= 24'd1;
                    fsm        <= S_PERMUTE;
                end
            end

            // -----------------------------------------------------------------
            S_PERMUTE: begin
                // Apply one Keccak round per cycle
                for (j = 0; j < 50; j = j + 1) begin
                    st[j] <= round_out[1599 - 32*j -: 32];
                end

                if (rc_shift[23]) begin
                    // Round 24 done — go to next phase
                    rc_shift <= 24'd0;
                    case (after_perm)
                        AP_ABSORB: begin
                            // Continue absorbing next rate block
                            word_cnt <= 6'd0;
                            fsm      <= S_ABSORB;
                        end
                        AP_PAD: begin
                            // Padding in new (empty) block
                            need_pad_new_block <= 1'b1;
                            pad_phase <= 1'b0;
                            fsm       <= S_PAD;
                        end
                        AP_SQUEEZE: begin
                            // Start squeezing output
                            word_cnt <= 6'd0;
                            fsm      <= S_SQUEEZE;
                        end
                        AP_SQ_NEXT: begin
                            // Continue squeeze with fresh permutation output
                            word_cnt <= 6'd0;
                            fsm      <= S_SQUEEZE;
                        end
                    endcase
                end else begin
                    rc_shift <= {rc_shift[22:0], 1'b0};
                end
            end

            // -----------------------------------------------------------------
            S_SQUEEZE: begin
                if (dout_next) begin
                    if (is_shake) begin
                        // SHAKE (XOF): squeeze unlimited output
                        if (word_cnt == rate_words - 6'd1) begin
                            // Rate block exhausted → permute for more
                            word_cnt   <= 6'd0;
                            after_perm <= AP_SQ_NEXT;
                            rc_shift   <= 24'd1;
                            fsm        <= S_PERMUTE;
                        end else begin
                            word_cnt <= word_cnt + 6'd1;
                        end
                    end else begin
                        // SHA3: fixed-length output
                        if (word_cnt == {1'b0, hash_words} - 6'd1) begin
                            // All hash words output → done
                            fsm <= S_IDLE;
                        end else begin
                            word_cnt <= word_cnt + 6'd1;
                        end
                    end
                end
            end

            default: fsm <= S_IDLE;

            endcase
        end
    end

endmodule
