`timescale 1ns / 1ps
// ============================================================================
// axi_lite_pqc.v  —  AXI4-Lite slave front-end cho Unified PQC Accelerator
// ============================================================================
// Cho phép PS (ARM) trên KV260 điều khiển accelerator qua bản đồ thanh ghi.
//
//   Offset  Ten        R/W  Mô tả
//   0x00    CTRL       W    bit0=START(pulse), [6:4]=OP_SEL, bit8=SOFT_RESET(pulse)
//   0x04    STATUS     R    bit0=busy, bit1=done, bit2=accept, bit3=sign_valid, bit4=rejected
//   0x08    SEED_ADDR  W    [5:0] địa chỉ nạp seed cho FSM
//   0x0C    SEED_DATA  W    ghi -> phát seed_wr (seed_addr, seed_data) tới FSM
//   0x10    MEM_ADDR   W    [12:0] = {slot[4:0], idx[7:0]} địa chỉ poly_ram
//   0x14    MEM_WDATA  W    ghi -> viết poly_ram[MEM_ADDR] (23-bit), MEM_ADDR tự tăng
//   0x18    MEM_RDATA  R    đọc -> poly_ram[MEM_ADDR] (23-bit), MEM_ADDR tự tăng
//   0x1C    CTILDE_ADDR W   [3:0] chỉ số word c_tilde cần đọc (chỉ DilSign)
//   0x20    CTILDE_DATA R   -> c_tilde[CTILDE_ADDR] (32-bit, chữ ký Dilithium)
//   STATUS[15:8] = hint_total (tổng số hint, chốt khi done; chỉ DilSign)
//
//   OP_SEL: 0=KyKeyGen 1=KyEnc 2=KyDec 3=DilKeyGen 4=DilSign 5=DilVerify
// ============================================================================
module axi_lite_pqc #(
    parameter ADDR_W = 8
)(
    input  wire                 clk,
    input  wire                 resetn,

    input  wire [ADDR_W-1:0]    s_awaddr,
    input  wire                 s_awvalid,
    output reg                  s_awready,
    input  wire [31:0]          s_wdata,
    input  wire [3:0]           s_wstrb,
    input  wire                 s_wvalid,
    output reg                  s_wready,
    output reg  [1:0]           s_bresp,
    output reg                  s_bvalid,
    input  wire                 s_bready,
    input  wire [ADDR_W-1:0]    s_araddr,
    input  wire                 s_arvalid,
    output reg                  s_arready,
    output reg  [31:0]          s_rdata,
    output reg  [1:0]           s_rresp,
    output reg                  s_rvalid,
    input  wire                 s_rready,

    // ---- cổng tới lõi PQC ----
    output reg                  start_pulse,
    output reg  [2:0]           op_sel,
    output reg                  soft_reset,
    output reg                  seed_wr,
    output reg  [5:0]           seed_addr,
    output reg  [31:0]          seed_data,
    output reg                  mem_we,
    output reg                  mem_rd,
    output reg  [12:0]          mem_addr,
    output reg  [22:0]          mem_wdata,
    input  wire [22:0]          mem_rdata,

    input  wire                 core_busy,
    input  wire                 core_done,
    input  wire                 core_accept,
    input  wire                 core_sign_valid,
    input  wire                 core_rejected,
    input  wire [7:0]           core_hint_total,

    // ---- đọc c_tilde (chữ ký Dilithium Sign) ----
    output reg  [3:0]           ctilde_raddr,
    input  wire [31:0]          ctilde_rdata
);

    localparam A_CTRL=6'h00, A_STATUS=6'h04, A_SEEDA=6'h08, A_SEEDD=6'h0C,
               A_MEMADDR=6'h10, A_MEMWD=6'h14, A_MEMRD=6'h18,
               A_CTADDR=6'h1C, A_CTDATA=6'h20;

    // ---- status latches ----
    reg done_l, accept_l, sign_valid_l, rejected_l;
    reg [7:0] hint_total_l;
    always @(posedge clk or negedge resetn) begin
        if (!resetn) begin
            done_l<=0; accept_l<=0; sign_valid_l<=0; rejected_l<=0; hint_total_l<=0;
        end else begin
            if (start_pulse) begin done_l<=0; accept_l<=0; sign_valid_l<=0; rejected_l<=0; hint_total_l<=0; end
            if (core_done) begin done_l<=1; accept_l<=core_accept; sign_valid_l<=core_sign_valid;
                                 hint_total_l<=core_hint_total; end
            if (core_rejected) rejected_l<=1;
        end
    end
    wire [31:0] status_reg = {16'd0, hint_total_l, 3'd0,
                              rejected_l, sign_valid_l, accept_l, done_l, core_busy};

    // ---- mem_addr: một khối driver duy nhất ----
    reg        maddr_set;   reg [12:0] maddr_setv;   // từ write FSM (A_MEMADDR)
    reg        maddr_inc_w;                          // từ write FSM (A_MEMWD)
    reg        maddr_inc_r;                          // từ read  FSM (MEM_RDATA xong)
    always @(posedge clk or negedge resetn) begin
        if (!resetn) mem_addr<=13'd0;
        else if (maddr_set) mem_addr<=maddr_setv;
        else if (maddr_inc_w || maddr_inc_r) mem_addr<=mem_addr+13'd1;
    end

    // =====================================================================
    // WRITE channel
    // =====================================================================
    localparam W_IDLE=2'd0, W_EXEC=2'd1, W_RESP=2'd2;
    reg [1:0]  wstate;
    reg [5:0]  waddr_q;
    reg [31:0] wdata_q;

    always @(posedge clk or negedge resetn) begin
        if (!resetn) begin
            wstate<=W_IDLE; s_awready<=0; s_wready<=0; s_bvalid<=0; s_bresp<=0;
            start_pulse<=0; op_sel<=0; soft_reset<=0;
            seed_wr<=0; seed_addr<=0; seed_data<=0;
            mem_we<=0; mem_wdata<=0; maddr_set<=0; maddr_setv<=0; maddr_inc_w<=0;
            ctilde_raddr<=0;
        end else begin
            start_pulse<=0; soft_reset<=0; seed_wr<=0; mem_we<=0;
            maddr_set<=0; maddr_inc_w<=0; s_awready<=0; s_wready<=0;
            case (wstate)
            W_IDLE: begin
                if (s_awvalid && s_wvalid) begin
                    s_awready<=1; s_wready<=1;
                    waddr_q<=s_awaddr[5:0]; wdata_q<=s_wdata;
                    wstate<=W_EXEC;
                end
            end
            W_EXEC: begin
                case (waddr_q)
                A_CTRL: begin
                    op_sel<=wdata_q[6:4];
                    if (wdata_q[0]) start_pulse<=1;
                    if (wdata_q[8]) soft_reset<=1;
                end
                A_SEEDA: seed_addr<=wdata_q[5:0];
                A_SEEDD: begin seed_data<=wdata_q; seed_wr<=1; end
                A_MEMADDR: begin maddr_set<=1; maddr_setv<=wdata_q[12:0]; end
                A_MEMWD: begin mem_wdata<=wdata_q[22:0]; mem_we<=1; maddr_inc_w<=1; end
                A_CTADDR: ctilde_raddr<=wdata_q[3:0];
                default: ;
                endcase
                s_bvalid<=1; s_bresp<=2'b00;
                wstate<=W_RESP;
            end
            W_RESP: if (s_bvalid && s_bready) begin s_bvalid<=0; wstate<=W_IDLE; end
            endcase
        end
    end

    // =====================================================================
    // READ channel (MEM_RDATA chờ độ trễ BRAM)
    // =====================================================================
    localparam R_IDLE=2'd0, R_MEMWAIT=2'd1, R_RESP=2'd2;
    reg [1:0] rstate;
    reg [2:0] rwait;

    always @(posedge clk or negedge resetn) begin
        if (!resetn) begin
            rstate<=R_IDLE; s_arready<=0; s_rvalid<=0; s_rresp<=0; s_rdata<=0;
            mem_rd<=0; rwait<=0; maddr_inc_r<=0;
        end else begin
            s_arready<=0; mem_rd<=0; maddr_inc_r<=0;
            case (rstate)
            R_IDLE: begin
                if (s_arvalid) begin
                    s_arready<=1;
                    if (s_araddr[5:0]==A_MEMRD) begin
                        mem_rd<=1; rwait<=3'd3; rstate<=R_MEMWAIT;
                    end else begin
                        case (s_araddr[5:0])
                        A_STATUS:  s_rdata<=status_reg;
                        A_MEMADDR: s_rdata<={19'd0, mem_addr};
                        A_SEEDA:   s_rdata<={26'd0, seed_addr};
                        A_CTDATA:  s_rdata<=ctilde_rdata;
                        default:   s_rdata<=32'hDEAD0000;
                        endcase
                        s_rvalid<=1; s_rresp<=2'b00; rstate<=R_RESP;
                    end
                end
            end
            R_MEMWAIT: begin
                if (rwait!=0) rwait<=rwait-1;
                else begin
                    s_rdata<={9'd0, mem_rdata};
                    maddr_inc_r<=1;
                    s_rvalid<=1; s_rresp<=2'b00; rstate<=R_RESP;
                end
            end
            R_RESP: if (s_rvalid && s_rready) begin s_rvalid<=0; rstate<=R_IDLE; end
            endcase
        end
    end

endmodule
