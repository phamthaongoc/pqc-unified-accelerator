`timescale 1ns / 1ps
// ============================================================================
// pqc_axi_wrapper.v — wrapper AXI4-Lite chuẩn Xilinx cho pqc_top
// ----------------------------------------------------------------------------
// Đổi tên cổng sang chuẩn s_axi_* + thêm thuộc tính X_INTERFACE_INFO để Vivado
// IP Integrator tự nhận diện 1 giao diện AXI4-Lite slave (S_AXI) cùng clock/reset
// liên kết. Nhờ vậy "Run Connection Automation" nối thẳng với PS được.
//
// pqc_top bỏ qua AWPROT/ARPROT (AXI4-Lite yêu cầu có nhưng không dùng) -> tie-off.
// Bản đồ thanh ghi: xem axi_lite_pqc.v (CTRL/STATUS/SEED/MEM/CTILDE).
// ============================================================================
module pqc_axi_wrapper #(
    parameter integer C_S_AXI_ADDR_WIDTH = 8,
    parameter integer C_S_AXI_DATA_WIDTH = 32
)(
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF S_AXI, ASSOCIATED_RESET s_axi_aresetn, FREQ_HZ 100000000" *)
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
    input  wire                             s_axi_aclk,
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
    input  wire                             s_axi_aresetn,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWADDR" *)
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]    s_axi_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWPROT" *)
    input  wire [2:0]                       s_axi_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWVALID" *)
    input  wire                             s_axi_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI AWREADY" *)
    output wire                             s_axi_awready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WDATA" *)
    input  wire [C_S_AXI_DATA_WIDTH-1:0]    s_axi_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WSTRB" *)
    input  wire [C_S_AXI_DATA_WIDTH/8-1:0]  s_axi_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WVALID" *)
    input  wire                             s_axi_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI WREADY" *)
    output wire                             s_axi_wready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BRESP" *)
    output wire [1:0]                       s_axi_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BVALID" *)
    output wire                             s_axi_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI BREADY" *)
    input  wire                             s_axi_bready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARADDR" *)
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]    s_axi_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARPROT" *)
    input  wire [2:0]                       s_axi_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARVALID" *)
    input  wire                             s_axi_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI ARREADY" *)
    output wire                             s_axi_arready,

    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RDATA" *)
    output wire [C_S_AXI_DATA_WIDTH-1:0]    s_axi_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RRESP" *)
    output wire [1:0]                       s_axi_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RVALID" *)
    output wire                             s_axi_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 S_AXI RREADY" *)
    input  wire                             s_axi_rready
);

    // AWPROT/ARPROT không dùng (AXI4-Lite); giữ cổng cho chuẩn giao diện.
    wire _unused_prot = &{1'b0, s_axi_awprot, s_axi_arprot};

    pqc_top #(.ADDR_W(C_S_AXI_ADDR_WIDTH)) u_pqc (
        .clk       (s_axi_aclk),
        .resetn    (s_axi_aresetn),
        .s_awaddr  (s_axi_awaddr),  .s_awvalid(s_axi_awvalid), .s_awready(s_axi_awready),
        .s_wdata   (s_axi_wdata),   .s_wstrb  (s_axi_wstrb),   .s_wvalid (s_axi_wvalid), .s_wready(s_axi_wready),
        .s_bresp   (s_axi_bresp),   .s_bvalid (s_axi_bvalid),  .s_bready (s_axi_bready),
        .s_araddr  (s_axi_araddr),  .s_arvalid(s_axi_arvalid), .s_arready(s_axi_arready),
        .s_rdata   (s_axi_rdata),   .s_rresp  (s_axi_rresp),   .s_rvalid (s_axi_rvalid), .s_rready(s_axi_rready)
    );

endmodule
