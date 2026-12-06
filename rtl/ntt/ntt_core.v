`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:
// Engineer:
//
// Create Date: 11/25/2026 09:27:55
// Design Name:
// Module Name: ntt_core
// Project Name:
// Target Devices:
// Tool Versions:
// Description:
//
// Dependencies:
//
// Revision:
// Revision 0.01 - File Created
// Revision 0.02 - Added INTT, pointwise, basemul operations
// Additional Comments:
//
//////////////////////////////////////////////////////////////////////////////////

module ntt_core (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               mode,        // 0=Kyber, 1=Dilithium
    input  wire [1:0]         op,          // 00=NTT, 01=INTT, 10=PMUL
    input  wire               start,
    output reg                done,
    // cổng nạp/đọc bộ nhớ (chỉ khi IDLE)
    input  wire               ext_we,
    input  wire               ext_sel,     // 0=mem_a, 1=mem_b
    input  wire        [7:0]  ext_addr,
    input  wire signed [31:0] ext_wdata,
    output wire signed [31:0] ext_rdata
);
    // ---- mã lệnh ----
    localparam [1:0] OP_NTT    = 2'b00,
                     OP_INTT   = 2'b01,
                     OP_PMUL   = 2'b10,
                     OP_TOMONT = 2'b11;   // poly_tomont: nhan tat ca mem_a voi TOMONT_CONST

    // ---- bộ nhớ hệ số ----
    reg signed [31:0] mem_a [0:255];       // đa thức chính
    reg signed [31:0] mem_b [0:255];       // đa thức phụ (pointwise/basemul)
    assign ext_rdata = ext_sel ? mem_b[ext_addr] : mem_a[ext_addr];

    // ---- twiddle ROM ----
    reg  [7:0]        rom_addr;
    wire signed [31:0] zeta;
    twiddle_rom u_rom(.clk(clk), .mode(mode), .addr(rom_addr), .zeta(zeta));

    // ---- butterfly tổ hợp ----
    reg  [7:0] j, len, start_blk;
    reg        is_inv;
    wire signed [31:0] a_bf = mem_a[j];
    wire signed [31:0] b_bf = mem_a[j + len];
    wire signed [31:0] a_out, b_out;
    butterfly u_bf(
        .mode(mode), .gs(is_inv),
        .a(a_bf), .b(b_bf), .zeta(zeta),
        .a_out(a_out), .b_out(b_out)
    );

    // ---- mont_mul tổ hợp (f-multiply, pointwise, basemul) ----
    reg  signed [31:0] mm_a, mm_b;
    wire signed [31:0] mm_out;
    mont_mul u_mm(.mode(mode), .a(mm_a), .b(mm_b), .result(mm_out));

    // ---- FSM ----
    localparam [2:0] S_IDLE    = 3'd0,
                     S_WAIT    = 3'd1,
                     S_BUTTER  = 3'd2,
                     S_FMUL    = 3'd3,
                     S_PMUL    = 3'd4,
                     S_BM_LOAD = 3'd5,
                     S_BM      = 3'd6,
                     S_DONE    = 3'd7;
    reg [2:0] state;
    reg [7:0] k;

    // bộ đếm cho f-mul / pointwise
    reg [7:0]  cnt;
    reg        mm_phase;        // 0 = setup (nạp toán hạng đầu), 1 = compute+write

    // thanh ghi basemul
    reg [5:0]  bm_group;        // 0..63
    reg        bm_half;         // 0 = gamma dương, 1 = gamma âm
    reg [2:0]  bm_step;         // 0..4 trong mỗi basemul
    reg signed [31:0] bm_tmp;   // kết quả trung gian

    // hằng số f (hệ số cuối INTT)
    wire signed [31:0] f_const = mode ? 32'sd41978 : 32'sd1441;

    // hằng số poly_tomont: 2^32 mod q  (Kyber=1353, Dilithium=4193792)
    // Dùng cho OP_TOMONT — hiệu chỉnh hệ số Montgomery trước INTT trong Encrypt
    localparam signed [31:0] TOMONT_KYBER = 32'sd1353;      // (1ULL<<32) % 3329
    localparam signed [31:0] TOMONT_DIL   = 32'sd4193792;   // (1ULL<<32) % 8380417
    wire signed [31:0] tomont_const = mode ? TOMONT_DIL : TOMONT_KYBER;

    // Chọn hằng số nhân cho S_FMUL: f_const (INTT) hay tomont_const (TOMONT)
    reg is_tomont;
    wire signed [31:0] fmul_const = is_tomont ? tomont_const : f_const;

    // kiểm tra tầng cuối NTT/INTT
    wire last_stage = is_inv ? (len == 8'd128) :
                               (mode ? (len == 8'd1) : (len == 8'd2));

    // ---- basemul: cộng i16 tổ hợp ----
    wire signed [15:0] bm_add16 = bm_tmp[15:0] + mm_out[15:0];
    wire signed [31:0] bm_add32 = {{16{bm_add16[15]}}, bm_add16};

    // ---- basemul: chỉ số bộ nhớ ----
    wire [7:0] bm_idx0 = {bm_group, bm_half, 1'b0};   // a0 (hoặc a2)
    wire [7:0] bm_idx1 = {bm_group, bm_half, 1'b1};   // a1 (hoặc a3)

    // ============================================================
    //  FSM chính
    // ============================================================
    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;  done     <= 1'b0;  is_inv   <= 1'b0;
            rom_addr  <= 8'd0;    k        <= 8'd0;
            j         <= 8'd0;    len      <= 8'd0;   start_blk <= 8'd0;
            cnt       <= 8'd0;    mm_phase <= 1'b0;   is_tomont <= 1'b0;
            mm_a      <= 32'd0;   mm_b     <= 32'd0;
            bm_group  <= 6'd0;    bm_half  <= 1'b0;
            bm_step   <= 3'd0;    bm_tmp   <= 32'd0;
        end else begin
            case (state)

            // ==============================================================
            //  IDLE — nhận lệnh hoặc ghi bộ nhớ từ bên ngoài
            // ==============================================================
            S_IDLE: begin
                done <= 1'b0;
                if (ext_we) begin
                    if (ext_sel) mem_b[ext_addr] <= ext_wdata;
                    else         mem_a[ext_addr] <= ext_wdata;
                end
                if (start) begin
                    case (op)
                    OP_NTT: begin
                        is_inv    <= 1'b0;
                        len       <= 8'd128;
                        start_blk <= 8'd0;
                        k         <= 8'd1;
                        rom_addr  <= 8'd1;
                        state     <= S_WAIT;
                    end
                    OP_INTT: begin
                        is_inv    <= 1'b1;
                        len       <= mode ? 8'd1 : 8'd2;
                        start_blk <= 8'd0;
                        k         <= mode ? 8'd255 : 8'd127;
                        rom_addr  <= mode ? 8'd255 : 8'd127;
                        state     <= S_WAIT;
                    end
                    OP_PMUL: begin
                        is_inv    <= 1'b0;
                        is_tomont <= 1'b0;
                        if (mode) begin
                            // Dilithium: pointwise c[i] = mont(a[i]*b[i])
                            cnt      <= 8'd0;
                            mm_phase <= 1'b0;
                            state    <= S_PMUL;
                        end else begin
                            // Kyber: basemul
                            bm_group <= 6'd0;
                            bm_half  <= 1'b0;
                            rom_addr <= 8'd64;      // gamma đầu tiên: krom[64]
                            state    <= S_BM_LOAD;
                        end
                    end
                    OP_TOMONT: begin
                        // poly_tomont: mem_a[i] = mont(mem_a[i] * tomont_const)
                        // Hiệu chỉnh hệ số Montgomery trước INTT (Encrypt pipeline)
                        is_inv    <= 1'b0;
                        is_tomont <= 1'b1;
                        cnt       <= 8'd0;
                        mm_phase  <= 1'b0;
                        state     <= S_FMUL;    // tái sử dụng S_FMUL với hằng số khác
                    end
                    endcase
                end
            end

            // ==============================================================
            //  WAIT — 1 chu kỳ chờ ROM xuất zeta, đồng thời dịch con trỏ k
            // ==============================================================
            S_WAIT: begin
                k <= is_inv ? (k - 8'd1) : (k + 8'd1);
                j <= start_blk;
                state <= S_BUTTER;
            end

            // ==============================================================
            //  BUTTER — vòng lặp butterfly (CT cho NTT, GS cho INTT)
            // ==============================================================
            S_BUTTER: begin
                mem_a[j]       <= a_out;
                mem_a[j + len] <= b_out;
                if (j == start_blk + len - 8'd1) begin
                    // --- hết khối hiện tại ---
                    if ({1'b0, start_blk} + {len, 1'b0} < 9'd256) begin
                        // còn khối tiếp trong cùng tầng
                        start_blk <= start_blk + {len[6:0], 1'b0};
                        rom_addr  <= k;
                        state     <= S_WAIT;
                    end else if (last_stage) begin
                        // NTT/INTT xong toàn bộ
                        if (is_inv) begin
                            cnt       <= 8'd0;
                            mm_phase  <= 1'b0;
                            is_tomont <= 1'b0;      // dùng f_const cho INTT
                            state     <= S_FMUL;    // → nhân hệ số f
                        end else begin
                            state <= S_DONE;
                        end
                    end else begin
                        // sang tầng kế
                        len       <= is_inv ? {len[6:0], 1'b0} : {1'b0, len[7:1]};
                        start_blk <= 8'd0;
                        rom_addr  <= k;
                        state     <= S_WAIT;
                    end
                end else begin
                    j <= j + 8'd1;
                end
            end

            // ==============================================================
            //  FMUL — nhân mỗi hệ số với f (1441 Kyber / 41978 Dilithium)
            //  Pipeline: setup 1 chu kỳ, rồi 256 chu kỳ compute+write
            // ==============================================================
            S_FMUL: begin
                if (!mm_phase) begin
                    // phase 0: nạp toán hạng cho hệ số đầu tiên
                    mm_a     <= mem_a[0];
                    mm_b     <= fmul_const;   // f_const (INTT) hoặc tomont_const (TOMONT)
                    mm_phase <= 1'b1;
                end else begin
                    // phase 1: ghi kết quả hệ số [cnt], nạp hệ số kế
                    mem_a[cnt] <= mm_out;
                    if (cnt == 8'd255) begin
                        mm_phase  <= 1'b0;
                        is_tomont <= 1'b0;
                        state     <= S_DONE;
                    end else begin
                        cnt  <= cnt + 8'd1;
                        mm_a <= mem_a[cnt + 8'd1];
                        mm_b <= fmul_const;
                    end
                end
            end

            // ==============================================================
            //  PMUL — Dilithium pointwise: c[i] = mont(a[i]*b[i])
            // ==============================================================
            S_PMUL: begin
                if (!mm_phase) begin
                    mm_a     <= mem_a[0];
                    mm_b     <= mem_b[0];
                    mm_phase <= 1'b1;
                end else begin
                    mem_a[cnt] <= mm_out;
                    if (cnt == 8'd255) begin
                        mm_phase <= 1'b0;
                        state    <= S_DONE;
                    end else begin
                        cnt  <= cnt + 8'd1;
                        mm_a <= mem_a[cnt + 8'd1];
                        mm_b <= mem_b[cnt + 8'd1];
                    end
                end
            end

            // ==============================================================
            //  BM_LOAD — 1 chu kỳ chờ ROM (gamma = krom[64 + group])
            //            đồng thời nạp toán hạng cho basemul bước 0
            // ==============================================================
            S_BM_LOAD: begin
                mm_a    <= mem_a[bm_idx1];      // a1 (hoặc a3)
                mm_b    <= mem_b[bm_idx1];      // b1 (hoặc b3)
                bm_step <= 3'd0;
                state   <= S_BM;
            end

            // ==============================================================
            //  BM — Kyber basemul micro-FSM (5 bước mỗi basemul)
            //
            //  basemul(a0,a1,b0,b1,gamma):
            //    step 0: tmp = mont(a1*b1)
            //    step 1: tmp = mont(tmp * gamma)
            //    step 2: r0  = i16(tmp + mont(a0*b0)),   ghi mem[idx0]
            //    step 3: tmp = mont(a0*b1)
            //    step 4: r1  = i16(tmp + mont(a1*b0)),   ghi mem[idx1]
            //
            //  Mỗi nhóm 2 basemul: half=0 dùng +gamma, half=1 dùng -gamma
            // ==============================================================
            S_BM: begin
                case (bm_step)
                3'd0: begin
                    // mm_out = mont(a1 * b1) — hợp lệ từ toán hạng nạp trước
                    bm_tmp  <= mm_out;
                    mm_a    <= mm_out;
                    mm_b    <= bm_half ? (-zeta) : zeta;    // ±gamma
                    bm_step <= 3'd1;
                end
                3'd1: begin
                    // mm_out = mont(tmp * gamma)
                    bm_tmp  <= mm_out;
                    mm_a    <= mem_a[bm_idx0];              // a0
                    mm_b    <= mem_b[bm_idx0];              // b0
                    bm_step <= 3'd2;
                end
                3'd2: begin
                    // mm_out = mont(a0*b0), ghi r0 = i16(bm_tmp + mm_out)
                    mem_a[bm_idx0] <= bm_add32;
                    mm_a    <= mem_a[bm_idx0];              // a0 cũ (non-blocking)
                    mm_b    <= mem_b[bm_idx1];              // b1
                    bm_step <= 3'd3;
                end
                3'd3: begin
                    // mm_out = mont(a0 * b1)
                    bm_tmp  <= mm_out;
                    mm_a    <= mem_a[bm_idx1];              // a1
                    mm_b    <= mem_b[bm_idx0];              // b0
                    bm_step <= 3'd4;
                end
                3'd4: begin
                    // mm_out = mont(a1*b0), ghi r1 = i16(bm_tmp + mm_out)
                    mem_a[bm_idx1] <= bm_add32;
                    if (!bm_half) begin
                        // chuyển sang nửa 2 (gamma âm), không cần đọc ROM lại
                        bm_half <= 1'b1;
                        bm_step <= 3'd0;
                        mm_a    <= mem_a[{bm_group, 1'b1, 1'b1}];  // a3
                        mm_b    <= mem_b[{bm_group, 1'b1, 1'b1}];  // b3
                    end else begin
                        // xong cả nhóm, chuyển sang nhóm kế hoặc kết thúc
                        if (bm_group == 6'd63) begin
                            state <= S_DONE;
                        end else begin
                            bm_group <= bm_group + 6'd1;
                            bm_half  <= 1'b0;
                            rom_addr <= 8'd65 + {2'b00, bm_group};  // gamma nhóm kế
                            state    <= S_BM_LOAD;
                        end
                    end
                end
                default: state <= S_DONE;
                endcase
            end

            // ==============================================================
            //  DONE
            // ==============================================================
            S_DONE: begin
                done  <= 1'b1;
                state <= S_IDLE;
            end
            endcase
        end
    end
endmodule
