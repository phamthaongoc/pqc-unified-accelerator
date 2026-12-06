`timescale 1ns / 1ps
// =============================================================================
// Polynomial ALU — Add / Subtract / Copy / Neg mod q
// =============================================================================
// Element-wise operations on polynomials stored in poly_ram.
//
// Operations:
//   00 = ADD:  dst[i] = (a[i] + b[i]) mod q
//   01 = SUB:  dst[i] = (a[i] - b[i] + q) mod q
//   10 = COPY: dst[i] = a[i]
//   11 = NEG:  dst[i] = (q - a[i]) mod q
//
// Shared for Kyber (q=3329) and Dilithium (q=8380417).
//
// RAM access: 3 phases per coefficient:
//   Phase 0 (READ):  Port A reads src_a[i], Port B reads src_b[i]
//   Phase 1 (WAIT):  Read data settles (synchronous BRAM 1-cycle latency)
//   Phase 2 (WRITE): Compute result from rdata, Port A writes to dst[i]
// 768 cycles for 256 coefficients.
// =============================================================================

module poly_alu (
    input  wire        clk,
    input  wire        rst_n,

    // Control
    input  wire        start,
    input  wire        algo_mode,     // 0=Kyber (q=3329), 1=Dilithium (q=8380417)
    input  wire [1:0]  op,            // 00=ADD, 01=SUB, 10=COPY, 11=NEG
    input  wire [4:0]  poly_a_id,     // source A poly slot
    input  wire [4:0]  poly_b_id,     // source B poly slot (ADD/SUB)
    input  wire [4:0]  poly_dst_id,   // destination poly slot
    output wire        busy,
    output reg         done,

    // poly_ram Port A interface (read src_a / write result)
    output reg         ram_a_en,
    output reg         ram_a_we,
    output reg  [12:0] ram_a_addr,
    output reg  [22:0] ram_a_wdata,
    input  wire [22:0] ram_a_rdata,

    // poly_ram Port B interface (read src_b, read-only)
    output reg         ram_b_en,
    output wire        ram_b_we,
    output reg  [12:0] ram_b_addr,
    output wire [22:0] ram_b_wdata,
    input  wire [22:0] ram_b_rdata
);

    assign ram_b_we    = 1'b0;
    assign ram_b_wdata = 23'd0;

    localparam [22:0] Q_KYBER     = 23'd3329;
    localparam [22:0] Q_DILITHIUM = 23'd8380417;

    // FSM states
    localparam S_IDLE  = 3'd0,
               S_READ  = 3'd1,  // Issue read addresses
               S_WAIT  = 3'd2,  // Wait for BRAM read latency
               S_WRITE = 3'd3,  // Compute result, write to dst
               S_DONE  = 3'd4;
    reg [2:0] state;

    assign busy = (state != S_IDLE);

    // Latched config
    reg [1:0]  op_reg;
    reg [4:0]  pa_reg, pb_reg, pd_reg;
    reg [22:0] q_reg;

    // Coefficient index
    reg [8:0] idx;

    // Combinational result from BRAM read data (valid in S_WRITE)
    wire [23:0] add_raw = {1'b0, ram_a_rdata} + {1'b0, ram_b_rdata};
    wire [23:0] sub_raw = {1'b0, ram_a_rdata} + {1'b0, q_reg}
                         - {1'b0, ram_b_rdata};

    reg [22:0] result_comb;
    always @(*) begin
        case (op_reg)
            2'b00:   result_comb = (add_raw >= {1'b0, q_reg}) ?
                                    add_raw[22:0] - q_reg : add_raw[22:0];
            2'b01:   result_comb = (sub_raw >= {1'b0, q_reg}) ?
                                    sub_raw[22:0] - q_reg : sub_raw[22:0];
            2'b10:   result_comb = ram_a_rdata;
            2'b11:   result_comb = (ram_a_rdata == 23'd0) ? 23'd0
                                   : q_reg - ram_a_rdata;
            default: result_comb = 23'd0;
        endcase
    end

    // FSM
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_IDLE;
            done       <= 1'b0;
            ram_a_en   <= 1'b0;
            ram_a_we   <= 1'b0;
            ram_a_addr <= 13'd0;
            ram_a_wdata<= 23'd0;
            ram_b_en   <= 1'b0;
            ram_b_addr <= 13'd0;
            idx        <= 9'd0;
            op_reg     <= 2'b0;
            pa_reg     <= 5'd0;
            pb_reg     <= 5'd0;
            pd_reg     <= 5'd0;
            q_reg      <= 23'd0;
        end else begin
            done     <= 1'b0;
            ram_a_we <= 1'b0;

            case (state)
            S_IDLE: begin
                ram_a_en <= 1'b0;
                ram_b_en <= 1'b0;
                if (start) begin
                    op_reg <= op;
                    pa_reg <= poly_a_id;
                    pb_reg <= poly_b_id;
                    pd_reg <= poly_dst_id;
                    q_reg  <= algo_mode ? Q_DILITHIUM : Q_KYBER;
                    idx    <= 9'd0;
                    // Issue first read
                    ram_a_en   <= 1'b1;
                    ram_a_addr <= {poly_a_id, 8'd0};
                    ram_b_en   <= 1'b1;
                    ram_b_addr <= {poly_b_id, 8'd0};
                    state  <= S_READ;
                end
            end

            S_READ: begin
                // Read addresses were set in previous cycle.
                // BRAM registers the read — data appears after this posedge.
                // Just wait one cycle.
                state <= S_WAIT;
            end

            S_WAIT: begin
                // Now ram_a_rdata and ram_b_rdata have valid data
                // from the addresses set 2 cycles ago.
                // Compute result and issue write.
                ram_a_en    <= 1'b1;
                ram_a_we    <= 1'b1;
                ram_a_addr  <= {pd_reg, idx[7:0]};
                ram_a_wdata <= result_comb;
                ram_b_en    <= 1'b0;
                state       <= S_WRITE;
            end

            S_WRITE: begin
                // Write was issued in previous cycle (committed now by RAM).
                idx <= idx + 9'd1;

                if (idx == 9'd255) begin
                    // All 256 coefficients processed
                    ram_a_en <= 1'b0;
                    ram_b_en <= 1'b0;
                    state    <= S_DONE;
                end else begin
                    // Issue read for next coefficient
                    ram_a_en   <= 1'b1;
                    ram_a_we   <= 1'b0;
                    ram_a_addr <= {pa_reg, idx[7:0] + 8'd1};
                    ram_b_en   <= 1'b1;
                    ram_b_addr <= {pb_reg, idx[7:0] + 8'd1};
                    state      <= S_READ;
                end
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
