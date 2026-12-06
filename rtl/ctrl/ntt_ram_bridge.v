`timescale 1ns / 1ps
// =============================================================================
// NTT-RAM Bridge — Data Mover giua poly_ram va ntt_core
// =============================================================================
// Chuyen doi du lieu da thuc giua bo nho dung chung poly_ram (BRAM, 23-bit
// unsigned, do doc dong bo 1 chu ky) va bo nho thanh ghi noi bo cua ntt_core
// (32-bit signed, doc to hop tuc thoi).
//
// Lenh dieu khien (cmd):
//   2'b00 = LOAD_A:  poly_ram[poly_id] -> ntt_core.mem_a
//   2'b01 = LOAD_B:  poly_ram[poly_id] -> ntt_core.mem_b
//   2'b10 = STORE_A: ntt_core.mem_a -> poly_ram[poly_id]
//   2'b11 = STORE_B: ntt_core.mem_b -> poly_ram[poly_id]
//
// Chuyen doi du lieu:
//   LOAD:  23-bit unsigned [0,q-1] -> 32-bit signed (mo rong zero, luon duong)
//   STORE: 32-bit signed -> 23-bit unsigned [0,q-1]
//          Kyber: Barrett reduction (int16 input range [-32768, 32767])
//          Dilithium: single-step add/sub q (input gan [-q, q-1])
//
// Thoi gian thuc hien:
//   LOAD:  ~514 chu ky (2 chu ky/he so do do tre doc BRAM)
//   STORE: ~258 chu ky (1 chu ky/he so, doc ntt_core la to hop)
//
// Rang buoc:
//   - ntt_core PHAI o trang thai IDLE khi bridge hoat dong
//   - Chi 1 trong bridge/ALU duoc chiem poly_ram tai mot thoi diem
//   - Control FSM ben ngoai dam bao dieu nay
//
// Target: Zynq UltraScale+ MPSoC (KV260 / ZCU106)
// =============================================================================

module ntt_ram_bridge (
    input  wire        clk,
    input  wire        rst_n,

    // --- Dieu khien ---
    input  wire        start,       // xung bat dau (1 chu ky)
    input  wire [1:0]  cmd,         // 00=LOAD_A, 01=LOAD_B, 10=STORE_A, 11=STORE_B
    input  wire        algo_mode,   // 0=Kyber (q=3329), 1=Dilithium (q=8380417)
    input  wire [4:0]  poly_id,     // slot da thuc trong poly_ram
    output wire        busy,        // dang truyen du lieu
    output reg         done,        // xung hoan tat (1 chu ky)

    // --- Cong poly_ram (ket noi truc tiep vao 1 port cua poly_ram) ---
    output reg         ram_en,
    output reg         ram_we,
    output reg  [12:0] ram_addr,
    output reg  [22:0] ram_wdata,
    input  wire [22:0] ram_rdata,

    // --- Cong ngoai ntt_core (ext_*) ---
    output reg                 ntt_ext_we,
    output reg                 ntt_ext_sel,    // 0=mem_a, 1=mem_b
    output reg          [7:0]  ntt_ext_addr,
    output reg  signed [31:0]  ntt_ext_wdata,
    input  wire signed [31:0]  ntt_ext_rdata
);

    // =====================================================================
    // Hang so
    // =====================================================================
    localparam signed [31:0] Q_KYBER     = 32'sd3329;
    localparam signed [31:0] Q_DILITHIUM = 32'sd8380417;

    // Ma lenh
    localparam [1:0] CMD_LOAD_A  = 2'b00,
                     CMD_LOAD_B  = 2'b01,
                     CMD_STORE_A = 2'b10,
                     CMD_STORE_B = 2'b11;

    // Trang thai FSM
    localparam [2:0] S_IDLE       = 3'd0,
                     S_LOAD_WAIT  = 3'd1,  // cho BRAM doc (1 chu ky tre)
                     S_LOAD_WRITE = 3'd2,  // ghi vao ntt_core + phat doc tiep
                     S_STORE_INIT = 3'd3,  // thiet lap dia chi ntt_core
                     S_STORE_RUN  = 3'd4,  // doc ntt_core + ghi poly_ram
                     S_DONE       = 3'd5;
    reg [2:0] state;

    assign busy = (state != S_IDLE);

    // =====================================================================
    // Thanh ghi cau hinh (latch khi start)
    // =====================================================================
    reg [1:0]         cmd_reg;
    reg [4:0]         pid_reg;
    reg signed [31:0] q_reg;

    // Bo dem he so: 0..255
    reg [8:0] idx;

    // =====================================================================
    // Chuyen doi du lieu STORE: signed 32-bit -> unsigned 23-bit mod q
    // =====================================================================
    // Kyber:     NTT butterfly va basemul su dung int16, ket qua trong
    //            khoang [-32768, 32767] => can Barrett reduction day du.
    // Dilithium: Sau Montgomery reduction, gia tri nam gan [-q, q-1],
    //            chi can 1 buoc cong/tru q la du.
    // =====================================================================

    wire signed [31:0] store_val = ntt_ext_rdata;

    // ----- Kyber Barrett reduction -----
    // Hang so Barrett: v = ceil(2^26 / 3329) = 20159
    // Cong thuc: t = floor((v * val + 2^25) / 2^26)
    //            reduced = val - t * 3329
    //            Dieu chinh cuoi: neu < 0 cong q, neu >= q tru q
    localparam signed [15:0] KYBER_BRT_V = 16'sd20159;

    wire signed [15:0] k_val   = store_val[15:0];      // int16 tu ntt_core
    wire signed [31:0] k_val32 = k_val;                 // sign-extend 16->32
    wire signed [31:0] k_prod  = KYBER_BRT_V * k_val;   // v * val
    wire signed [31:0] k_bias  = k_prod + 32'sd33554432; // + 2^25
    wire signed [31:0] k_t     = k_bias >>> 26;          // thuong so xap xi
    wire signed [31:0] k_tq    = k_t * Q_KYBER;          // t * q
    wire signed [31:0] k_red   = k_val32 - k_tq;         // val mod q (xap xi)
    // Dieu chinh ve [0, q-1]
    wire signed [31:0] k_final = (k_red < 32'sd0)  ? (k_red + Q_KYBER) :
                                 (k_red >= Q_KYBER) ? (k_red - Q_KYBER) :
                                  k_red;

    // ----- Dilithium full-range reduction (reduce32 + caddq) -----
    // NTT CT butterfly accumulates across 8 stages without intermediate
    // modular reduction, producing outputs in roughly [-8q, 8q].
    // The old single-step add/sub q handled only [-q, 2q-1], causing
    // an error of exactly 2^23-q = 8191 for values in [-(2q-1), -(q+1)].
    //
    // Fix: Barrett-like reduce32 from FIPS 204 reference implementation:
    //   t = (a + 2^22) >> 23          (approximate quotient a/q since q ~ 2^23)
    //   reduced = a - t * q           (result in ~ [-q/2, q/2])
    //   if (reduced < 0) reduced += q (caddq: ensure [0, q-1])
    //   if (reduced >= q) reduced -= q (safety for rounding edge)
    wire signed [31:0] d_rd_bias = store_val + 32'sd4194304;    // + 2^22
    wire signed [31:0] d_rd_t    = d_rd_bias >>> 23;             // approx quotient
    wire signed [31:0] d_rd_tq   = d_rd_t * Q_DILITHIUM;        // t * q
    wire signed [31:0] d_rd_res  = store_val - d_rd_tq;          // in ~ [-q/2, q/2]
    // caddq: conditional add q to make non-negative
    wire signed [31:0] d_step1   = (d_rd_res < 32'sd0) ?
                                    (d_rd_res + Q_DILITHIUM) : d_rd_res;
    // Safety: single conditional subtract for rounding edge case
    wire        [22:0] d_reduced = (d_step1 >= Q_DILITHIUM) ?
                                    (d_step1[22:0] - Q_DILITHIUM[22:0]) :
                                     d_step1[22:0];

    // ----- Chon ket qua theo che do -----
    wire [22:0] store_reduced = (q_reg == Q_KYBER) ?
                                 k_final[22:0] : d_reduced;

    // =====================================================================
    // FSM chinh
    // =====================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            done         <= 1'b0;
            ram_en       <= 1'b0;
            ram_we       <= 1'b0;
            ram_addr     <= 13'd0;
            ram_wdata    <= 23'd0;
            ntt_ext_we   <= 1'b0;
            ntt_ext_sel  <= 1'b0;
            ntt_ext_addr <= 8'd0;
            ntt_ext_wdata<= 32'sd0;
            idx          <= 9'd0;
            cmd_reg      <= 2'b00;
            pid_reg      <= 5'd0;
            q_reg        <= Q_DILITHIUM;
        end else begin
            // Mac dinh: xoa xung don
            done       <= 1'b0;
            ntt_ext_we <= 1'b0;
            ram_we     <= 1'b0;

            case (state)
            // =============================================================
            // IDLE: cho lenh bat dau
            // =============================================================
            S_IDLE: begin
                ram_en <= 1'b0;
                if (start) begin
                    cmd_reg <= cmd;
                    pid_reg <= poly_id;
                    q_reg   <= algo_mode ? Q_DILITHIUM : Q_KYBER;
                    idx     <= 9'd0;

                    if (!cmd[1]) begin
                        // ---- LOAD: doc tu poly_ram, ghi vao ntt_core ----
                        // Phat doc BRAM cho he so dau tien
                        ram_en   <= 1'b1;
                        ram_addr <= {poly_id, 8'd0};
                        state    <= S_LOAD_WAIT;
                    end else begin
                        // ---- STORE: doc tu ntt_core, ghi vao poly_ram ----
                        // Thiet lap dia chi doc ntt_core
                        ntt_ext_sel  <= cmd[0];
                        ntt_ext_addr <= 8'd0;
                        state        <= S_STORE_INIT;
                    end
                end
            end

            // =============================================================
            // LOAD: poly_ram -> ntt_core (2 chu ky moi he so)
            // =============================================================
            // Pipeline: LOAD_WAIT cho du lieu BRAM co hieu luc,
            // LOAD_WRITE doc du lieu + phat doc tiep theo cung luc.
            //
            // Thoi gian: S_IDLE(1) + [S_LOAD_WAIT + S_LOAD_WRITE]*256 + S_DONE(1)
            //          = 514 chu ky

            S_LOAD_WAIT: begin
                // BRAM dang xu ly doc tai posedge nay.
                // Ket qua se co hieu luc o chu ky tiep (sau NBA).
                state <= S_LOAD_WRITE;
            end

            S_LOAD_WRITE: begin
                // ram_rdata bay gio chua he so[idx] tu lan doc truoc do
                // Ghi vao ntt_core: mo rong 23-bit unsigned -> 32-bit signed
                ntt_ext_we    <= 1'b1;
                ntt_ext_sel   <= cmd_reg[0];       // 0=mem_a, 1=mem_b
                ntt_ext_addr  <= idx[7:0];
                ntt_ext_wdata <= {9'd0, ram_rdata}; // zero-extend, luon duong

                if (idx == 9'd255) begin
                    // He so cuoi cung da ghi xong
                    ram_en <= 1'b0;
                    state  <= S_DONE;
                end else begin
                    // Pipeline: phat doc he so tiep theo
                    ram_addr <= {pid_reg, idx[7:0] + 8'd1};
                    ram_en   <= 1'b1;
                    idx      <= idx + 9'd1;
                    state    <= S_LOAD_WAIT;
                end
            end

            // =============================================================
            // STORE: ntt_core -> poly_ram (2 chu ky moi he so)
            // =============================================================
            // ntt_ext_rdata la to hop (doc tu mang thanh ghi), nhung
            // ntt_ext_addr la thanh ghi can 1 chu ky de cap nhat.
            // => S_STORE_INIT cho dia chi co hieu luc, S_STORE_RUN doc+ghi.
            //
            // Thoi gian: S_IDLE(1) + [S_STORE_INIT + S_STORE_RUN]*256 + S_DONE(1)
            //          = 514 chu ky

            S_STORE_INIT: begin
                // ntt_ext_addr da duoc thiet lap (tu IDLE hoac STORE_RUN).
                // Cho 1 chu ky de ntt_ext_rdata phan anh dia chi moi
                // (dia chi la thanh ghi -> rdata to hop cap nhat sau NBA).
                state <= S_STORE_RUN;
            end

            S_STORE_RUN: begin
                // ntt_ext_rdata co hieu luc tai dia chi hien tai
                // Chuyen doi 32-bit signed -> 23-bit unsigned mod q
                ram_en    <= 1'b1;
                ram_we    <= 1'b1;
                ram_addr  <= {pid_reg, idx[7:0]};
                ram_wdata <= store_reduced;

                if (idx == 9'd255) begin
                    // He so cuoi cung
                    state <= S_DONE;
                end else begin
                    // Thiet lap dia chi ntt_core cho he so tiep theo
                    ntt_ext_addr <= idx[7:0] + 8'd1;
                    idx          <= idx + 9'd1;
                    state        <= S_STORE_INIT;
                end
            end

            // =============================================================
            // DONE: xung hoan tat
            // =============================================================
            S_DONE: begin
                ram_en <= 1'b0;
                done   <= 1'b1;
                state  <= S_IDLE;
            end

            default: state <= S_IDLE;
            endcase
        end
    end

endmodule
