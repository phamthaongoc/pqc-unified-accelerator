#!/usr/bin/env bash
# =====================================================================
# run_sim.sh — mô phỏng nhanh khối NTT bằng iverilog (không cần Vivado).
#
# Chạy từ gốc repo:
#   bash scripts/run_sim.sh          # chỉ butterfly (nhanh, vài giây)
#   bash scripts/run_sim.sh full     # + ntt_core (RẤT CHẬM trong iverilog, nhiều phút)
#
# Biên dịch với TOÀN BỘ rtl/ntt/ (ntt_core cần mont_mul + twiddle_rom —
# trước đây thiếu mont_mul.v nên lỗi compile; nay đã gộp đủ).
#
# Lưu ý: tính đúng của butterfly + ntt_core còn được chứng minh GIÁN TIẾP, chắc
# hơn, qua cả 6 luồng end-to-end (./sim/run_ctrl.sh và ./sim/run_axi.sh) — các
# luồng đó dùng ntt_core cho NTT/INTT/pointwise và khớp bit-exact golden.
# =====================================================================
set -e
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
VEC="$ROOT/vectors/tb/"
MEM="$ROOT/rtl/ntt/"
NTT_RTL="$(ls "$ROOT"/rtl/ntt/*.v)"

echo "== Test butterfly (CT, Kyber + Dilithium) =="
iverilog -g2012 -D VEC_DIR="\"$VEC\"" -o /tmp/tb_bf \
    -s tb_butterfly tb/ntt/tb_butterfly.v $NTT_RTL
vvp /tmp/tb_bf | tail -2

if [ "${1:-}" = "full" ]; then
    echo "== Test NTT core (256-point) — CẢNH BÁO: rất chậm trong iverilog (nhiều phút) =="
    iverilog -g2012 -D VEC_DIR="\"$VEC\"" -D MEM_DIR="\"$MEM\"" -o /tmp/tb_ntt \
        -s tb_ntt_core tb/ntt/tb_ntt_core.v $NTT_RTL
    vvp /tmp/tb_ntt | tail -2
else
    echo "== (Bỏ qua ntt_core — chạy 'run_sim.sh full' nếu muốn; hoặc dùng run_ctrl.sh/run_axi.sh"
    echo "    vốn đã kiểm ntt_core gián tiếp qua 6 luồng.) =="
fi
echo "== Xong =="
