# =====================================================================
# add_all_sources.tcl — add ĐỦ RTL (.v) + bảng twiddle (.mem) vào project
# đang mở, để hết dấu "?" trong Sources → Hierarchy.
#
# Cách chạy (project Vivado đang mở) — gõ trong Tcl Console:
#   source C:/Users/PTNgoc/DACN/vivado/scripts/add_all_sources.tcl
# (nếu repo ở nơi khác, sửa biến ROOT bên dưới)
# =====================================================================
set ROOT "C:/Users/PTNgoc/DACN"

# 1) Toàn bộ .v trong rtl/<nhóm>/  (butterfly, keccak, sampler, codec, ctrl, axi, top...)
set vfiles [glob -nocomplain $ROOT/rtl/*/*.v]
if {[llength $vfiles] == 0} {
    error "Khong tim thay .v nao duoi $ROOT/rtl — kiem tra lai bien ROOT!"
}
add_files -norecurse -fileset sources_1 $vfiles

# 2) Hai file .mem (bảng zeta cho twiddle_rom)
set memfiles [glob -nocomplain $ROOT/rtl/ntt/*.mem]
add_files -norecurse -fileset sources_1 $memfiles

# 3) Để $readmemh tìm thấy .mem dù Vivado chạy sim ở thư mục khác:
#    đặt macro MEM_DIR = đường dẫn tuyệt đối tới rtl/ntt/ (kèm / ở cuối).
#    Set cho cả design (sources_1) lẫn simulation (sim_1).
set defval "MEM_DIR=\"$ROOT/rtl/ntt/\""
set_property verilog_define [list $defval] [get_filesets sources_1]
catch { set_property verilog_define [list $defval] [get_filesets sim_1] }

# 4) Cập nhật thứ tự biên dịch + phân cấp
update_compile_order -fileset sources_1
catch { update_compile_order -fileset sim_1 }

puts "======================================================"
puts "DONE: da add [llength $vfiles] file .v + [llength $memfiles] file .mem"
puts "      MEM_DIR = $ROOT/rtl/ntt/"
puts "      -> Vao Sources, bam Update Hierarchy neu con '?'"
puts "======================================================"
