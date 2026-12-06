# =====================================================================
# create_bd_project.tcl — GIAI ĐOẠN 3: Block design PS + accelerator -> bitstream
# ---------------------------------------------------------------------
# Ghép Zynq UltraScale+ MPSoC (PS) với pqc_axi_wrapper (accelerator, AXI4-Lite
# slave) qua AXI SmartConnect, rồi (tùy chọn) synth/impl/bitstream + export .xsa.
#
# Cách chạy (từ thư mục gốc repo):
#   # chỉ dựng block design (KV260 mặc định), mở GUI xem/sửa:
#   vivado -mode batch -source vivado/scripts/create_bd_project.tcl
#   # ZCU106:
#   vivado -mode batch -source vivado/scripts/create_bd_project.tcl -tclargs zcu106
#   # dựng BD + chạy tới bitstream + export .xsa (mất nhiều phút):
#   vivado -mode batch -source vivado/scripts/create_bd_project.tcl -tclargs kv260 bit
#
# Mở GUI sau khi tạo:  vivado vivado/pqc_soc/pqc_soc.xpr
#
# Output khi build bit: vivado/pqc_soc/pqc_soc.runs/impl_1/*.bit  và
#                       vivado/pqc_soc/pqc_soc.xsa  (dùng cho PYNQ/Vitis).
# =====================================================================

# ---------- tham số: board + có build bitstream không ----------
set board "kv260"
set do_bit 0
if {$argc >= 1} { set board  [lindex $argv 0] }
if {$argc >= 2 && [string match -nocase "*bit*" [lindex $argv 1]]} { set do_bit 1 }

switch -- $board {
    kv260 {
        set part       "xck26-sfvc784-2LV-c"
        set board_part "xilinx.com:kv260_som:part0:*"
        set ps_preset  "kv260"
    }
    zcu106 {
        set part       "xczu7ev-ffvc1156-2-e"
        set board_part "xilinx.com:zcu106:part0:*"
        set ps_preset  "zcu106"
    }
    default { puts "Board không hợp lệ: $board (kv260 | zcu106)"; exit 1 }
}
puts "== Block design: board=$board part=$part build_bit=$do_bit =="

# ---------- đường dẫn ----------
set repo    [file normalize [file join [file dirname [info script]] .. ..]]
set projdir [file join $repo "vivado" "pqc_soc"]
file delete -force $projdir
create_project pqc_soc $projdir -part $part -force

# thử gán board_part (để có preset PS của SOM); nếu board file chưa cài thì bỏ qua,
# vẫn dựng được PS bằng apply_bd_automation với preset mặc định theo part.
set have_board 0
if {![catch {set bp [get_board_parts -quiet $board_part]}] && $bp ne ""} {
    set_property board_part [lindex $bp 0] [current_project]
    set have_board 1
    puts "board_part = [lindex $bp 0]"
} else {
    puts "CHÚ Ý: chưa cài board file cho $board — dùng preset PS mặc định theo part."
    puts "       (Cài qua Tools > Xilinx Board Store nếu muốn preset I/O chuẩn SOM.)"
}

# ---------- thêm RTL ----------
# Lưu ý: KHÔNG set MEM_DIR -> twiddle_rom dùng "" và Vivado tự tìm file .mem đã add.
set rtl_files [glob -nocomplain \
    [file join $repo rtl * *.v] [file join $repo rtl * *.sv] \
    [file join $repo rtl *.v]   [file join $repo rtl *.sv]]
add_files -norecurse $rtl_files
set mem_files [glob -nocomplain [file join $repo rtl ntt *.mem]]
if {[llength $mem_files] > 0} { add_files -norecurse $mem_files }
update_compile_order -fileset sources_1
puts "Đã thêm [llength $rtl_files] RTL + [llength $mem_files] .mem."

# ---------- tạo block design ----------
set bd "pqc_bd"
create_bd_design $bd

# --- Zynq UltraScale+ MPSoC (PS) ---
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e:* zynq_ps]
if {$have_board} {
    apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config \
        {apply_board_preset 1} $ps
} else {
    apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config \
        {apply_board_preset 0} $ps
}
# bật 1 AXI master (HPM0 LPD) + 1 PL clock + reset; tắt thứ không dùng cho gọn
set_property -dict [list \
    CONFIG.PSU__USE__M_AXI_GP0 {1} \
    CONFIG.PSU__USE__M_AXI_GP2 {0} \
    CONFIG.PSU__MAXIGP0__DATA_WIDTH {32} \
    CONFIG.PSU__FPGA_PL0_ENABLE {1} \
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {100} \
] $ps

# --- accelerator wrapper (module reference) ---
set acc [create_bd_cell -type module -reference pqc_axi_wrapper pqc_acc]

# --- AXI SmartConnect (PS master -> accelerator slave) ---
set sc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:* axi_sc]
set_property CONFIG.NUM_SI {1} $sc
set_property CONFIG.NUM_MI {1} $sc

# --- Processor System Reset ---
set rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:* rst_ps]

# ---------- nối clock/reset ----------
set ps_clk  [get_bd_pins $ps/pl_clk0]
set ps_rstn [get_bd_pins $ps/pl_resetn0]

connect_bd_net $ps_clk \
    [get_bd_pins $ps/maxihpm0_lpd_aclk] \
    [get_bd_pins $sc/aclk] \
    [get_bd_pins $rst/slowest_sync_clk] \
    [get_bd_pins $acc/s_axi_aclk]
connect_bd_net $ps_rstn [get_bd_pins $rst/ext_reset_in]
connect_bd_net [get_bd_pins $rst/interconnect_aresetn] [get_bd_pins $sc/aresetn]
connect_bd_net [get_bd_pins $rst/peripheral_aresetn]   [get_bd_pins $acc/s_axi_aresetn]

# ---------- nối AXI ----------
connect_bd_intf_net [get_bd_intf_pins $ps/M_AXI_HPM0_LPD] [get_bd_intf_pins $sc/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins $sc/M00_AXI]        [get_bd_intf_pins $acc/S_AXI]

# ---------- gán địa chỉ ----------
assign_bd_address
# in bản đồ địa chỉ (base của accelerator để driver dùng)
puts "---- Address map ----"
foreach seg [get_bd_addr_segs -of_objects [get_bd_intf_pins $acc/S_AXI]] {
    puts "  $seg : offset=[get_property OFFSET $seg] range=[get_property RANGE $seg]"
}

# ---------- validate + wrapper HDL ----------
regenerate_bd_layout
save_bd_design
validate_bd_design
make_wrapper -files [get_files $projdir/pqc_soc.srcs/sources_1/bd/$bd/$bd.bd] -top
set wrap [glob -nocomplain $projdir/pqc_soc.gen/sources_1/bd/$bd/hdl/${bd}_wrapper.v \
                            $projdir/pqc_soc.srcs/sources_1/bd/$bd/hdl/${bd}_wrapper.v]
if {[llength $wrap] > 0} {
    add_files -norecurse [lindex $wrap 0]
    set_property top ${bd}_wrapper [get_filesets sources_1]
    update_compile_order -fileset sources_1
}
puts "== Block design xong: top = ${bd}_wrapper =="

# ---------- (tùy chọn) synth/impl/bitstream + export ----------
if {$do_bit} {
    puts "== Chạy synth -> impl -> bitstream (mất nhiều phút)... =="
    launch_runs impl_1 -to_step write_bitstream -jobs 8
    wait_on_run impl_1
    set xsa [file join $projdir "pqc_soc.xsa"]
    write_hw_platform -fixed -include_bit -force -file $xsa
    puts "== DONE. XSA: $xsa"
    puts "   .bit: [glob -nocomplain $projdir/pqc_soc.runs/impl_1/*.bit]"
} else {
    puts "== Chỉ dựng block design (chưa build bit). Mở GUI:"
    puts "   vivado $projdir/pqc_soc.xpr"
    puts "   Hoặc build bit: thêm -tclargs $board bit"
}
