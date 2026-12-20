# =====================================================================
# synth_ooc.tcl — Out-Of-Context synth + implementation cho lõi tăng tốc PQC
# ---------------------------------------------------------------------
# Lấy LUT / FF / DSP / BRAM + Fmax của lõi mà KHÔNG cần board, KHÔNG cần
# block design / PS. Đây là số liệu "core" để đưa vào báo cáo và so sánh
# với các công trình khác.
#
# Cách chạy (từ thư mục gốc repo DACN):
#   vivado -mode batch -source vivado/scripts/synth_ooc.tcl
#
#   # tùy chọn: đổi top / chu kỳ mục tiêu (ns) / part
#   vivado -mode batch -source vivado/scripts/synth_ooc.tcl -tclargs pqc_top 5.0 xck26-sfvc784-2LV-c
#   vivado -mode batch -source vivado/scripts/synth_ooc.tcl -tclargs pqc_top 4.0
#
# Kết quả:
#   vivado/reports/utilization.rpt   (LUT/FF/DSP/BRAM chi tiết)
#   vivado/reports/timing_summary.rpt(WNS / timing)
#   + một dòng tóm tắt Fmax in ra console.
# =====================================================================

# ---- tham số ----
set ROOT      [file normalize [file join [file dirname [info script]] .. ..]]
set top       "pqc_top"
set period_ns 5.0
set part      "xck26-sfvc784-2LV-c"
if {[info exists argc] && $argc >= 1} { set top       [lindex $argv 0] }
if {[info exists argc] && $argc >= 2} { set period_ns [lindex $argv 1] }
if {[info exists argc] && $argc >= 3} { set part      [lindex $argv 2] }

set rptdir "$ROOT/vivado/reports"
file mkdir $rptdir
set memdir "$ROOT/rtl/ntt/"

puts "============================================================"
puts " OOC synth+impl:  top=$top  part=$part  Ttarget=${period_ns}ns"
puts " ROOT=$ROOT"
puts "============================================================"

# ---- 1) Đọc toàn bộ RTL ----
read_verilog [glob $ROOT/rtl/*/*.v]

# ---- 2) Tổng hợp OOC (không chèn IO buffer, không cần pin vật lý) ----
#     Truyền MEM_DIR cho $readmemh của twiddle_rom (kyber/dilithium zetas .mem).
synth_design -top $top -part $part -mode out_of_context \
    -verilog_define MEM_DIR=\"$memdir\"

# ---- 3) Ràng buộc clock để đo timing (chỉ cần 1 clock trên cổng clk) ----
create_clock -name clk -period $period_ns [get_ports clk]

# ---- 4) Place & Route để lấy số liệu chính xác (post-implementation) ----
opt_design
place_design
route_design

# ---- 5) Xuất báo cáo ----
report_utilization    -file $rptdir/utilization.rpt
report_timing_summary -file $rptdir/timing_summary.rpt

# ---- 6) Tóm tắt nhanh ra console ----
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
if {$wns eq "" || $wns eq "NA"} {
    puts " Khong doc duoc WNS tu get_timing_paths — mo timing_summary.rpt de xem."
} else {
    set fmax [expr {1000.0 / ($period_ns - $wns)}]
    puts "============================================================"
    puts [format " WNS  = %s ns   (Ttarget=%s ns)" $wns $period_ns]
    puts [format " Fmax = %.2f MHz" $fmax]
    puts "============================================================"
}
puts " Tai nguyen chi tiet : $rptdir/utilization.rpt"
puts " Timing chi tiet     : $rptdir/timing_summary.rpt"
puts " (Lay cac dong: CLB LUTs, CLB Registers, DSPs, Block RAM Tile)"
