# =====================================================================
# create_sim_project.tcl — tạo Vivado RTL/simulation project (GIAI ĐOẠN 2)
#
# Dùng cho vòng lặp thiết kế hằng ngày: viết RTL trong rtl/, testbench trong
# tb/, mô phỏng đối chiếu test vector trong vectors/tb/. CHƯA cần PS/board.
#
# Cách chạy (từ thư mục gốc repo), chọn board kv260 (mặc định) hoặc zcu106:
#     vivado -mode batch -source vivado/scripts/create_sim_project.tcl
#     vivado -mode batch -source vivado/scripts/create_sim_project.tcl -tclargs zcu106
# Mở GUI sau khi tạo:
#     vivado vivado/unified_sim/unified_sim.xpr
#
# Lưu ý: project được tạo trong vivado/unified_sim/ (đã .gitignore phần build).
# Chỉ cần commit file .tcl này, KHÔNG commit cả project.
# =====================================================================

# ---- chọn board / part ----
set board "kv260"
if {$argc >= 1} { set board [lindex $argv 0] }
switch -- $board {
    kv260   { set part "xck26-sfvc784-2LV-c" }
    zcu106  { set part "xczu7ev-ffvc1156-2-e" }
    default { puts "Board không hợp lệ: $board (dùng kv260 | zcu106)"; exit 1 }
}
puts "== Tạo project cho board=$board  part=$part =="

# ---- đường dẫn ----
set repo   [file normalize [file join [file dirname [info script]] .. ..]]
set projdir [file join $repo "vivado" "unified_sim"]
file delete -force $projdir
create_project unified_sim $projdir -part $part -force

# ---- thêm RTL design sources (mọi .v / .sv trong rtl/) ----
set rtl_files [glob -nocomplain [file join $repo rtl * *.v] [file join $repo rtl * *.sv] \
                                [file join $repo rtl *.v] [file join $repo rtl *.sv]]
if {[llength $rtl_files] > 0} {
    add_files -norecurse $rtl_files
    puts "Đã thêm [llength $rtl_files] file RTL."
} else {
    puts "CHÚ Ý: chưa có file RTL nào trong rtl/. Project tạo rỗng — thêm module rồi add_files lại."
}

# ---- thêm testbench (mọi .v / .sv trong tb/) vào sim set ----
set tb_files [glob -nocomplain [file join $repo tb * *.v] [file join $repo tb * *.sv] \
                               [file join $repo tb *.v] [file join $repo tb *.sv]]
if {[llength $tb_files] > 0} {
    add_files -fileset sim_1 -norecurse $tb_files
    puts "Đã thêm [llength $tb_files] file testbench."
}

# ---- thêm file .mem (bảng zeta) để twiddle_rom nạp được ----
set mem_files [glob -nocomplain [file join $repo rtl * *.mem]]
if {[llength $mem_files] > 0} { add_files -norecurse $mem_files }

# ---- macro đường dẫn cho $readmemh (xsim chạy trong thư mục con .sim/...) ----
# VEC_DIR: thư mục test vector (TB).  MEM_DIR: thư mục file .mem (twiddle ROM).
set vecdir [file join $repo vectors tb]
set memdir [file join $repo rtl ntt]
set defs [list "VEC_DIR=\"$vecdir/\"" "MEM_DIR=\"$memdir/\""]
set_property verilog_define $defs [get_filesets sources_1]
set_property verilog_define $defs [get_filesets sim_1]
puts "Macro: VEC_DIR=$vecdir/  MEM_DIR=$memdir/"

# ---- chỉ định top module ----
catch { set_property top unified_top   [get_filesets sources_1] }
catch { set_property top tb_ntt_core   [get_filesets sim_1] }

update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "== Xong. Mở:  vivado $projdir/unified_sim.xpr"
puts "   Flow → Run Simulation → Run Behavioral Simulation (top sim = tb_ntt_core)"
