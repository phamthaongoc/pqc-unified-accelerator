# =====================================================================
# clk.xdc — ràng buộc clock để Vivado phân tích timing (đo Fmax)
# ---------------------------------------------------------------------
# Thêm file này vào project (Add Sources -> Add or create constraints)
# rồi Run Implementation. Mở Timing Summary -> đọc WNS.
#
# Fmax = 1000 / (period - WNS)   [period tính bằng ns -> Fmax ra MHz]
#
# Dò Fmax: ép 'period' nhỏ dần (5.0 -> 4.0 -> 3.0 ...) rồi chạy lại,
# tới khi WNS bắt đầu ÂM -> điểm đó là tần số tối đa.
# =====================================================================

create_clock -name clk -period 5.000 [get_ports clk]
