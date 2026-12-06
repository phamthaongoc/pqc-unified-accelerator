#!/usr/bin/env bash
# =====================================================================
# run_ctrl.sh — biên dịch + chạy TẤT CẢ testbench ctrl lẻ (iverilog),
# tự truyền đúng macro đường dẫn vector + MEM_DIR (twiddle ROM).
#
# Chạy (từ gốc repo):   ./sim/run_ctrl.sh
#   hoặc 1 test:        ./sim/run_ctrl.sh dil_sign
# Cần: iverilog trong PATH; vector trong tb/ctrl/vectors/.
# =====================================================================
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MEM="$ROOT/rtl/ntt/"
RTL=$(find "$ROOT/rtl" -name '*.v')
ONLY="${1:-all}"
pass=0; fail=0; results=""

# helper: build -D NAME="vectors/file.hex" (chuỗi có dấu nháy cho $readmemh)
d() { printf -- '-D%s="%s" ' "$1" "$2"; }

run() {  # $1=top  $2=plusargs  $3...=defs
    local top="$1"; shift
    local plus="$1"; shift
    local defs="$*"
    local out="/tmp/ctrl_$top"
    echo "──────── $top ────────"
    # shellcheck disable=SC2086
    if ! iverilog -g2012 -D MEM_DIR="\"$MEM\"" $defs -o "$out" -s "$top" \
            "$ROOT/tb/ctrl/$top.v" $RTL 2>/tmp/cerr_$top; then
        echo "  COMPILE FAIL"; head -3 /tmp/cerr_$top; fail=$((fail+1))
        results="$results\n  $top: COMPILE FAIL"; return
    fi
    # chạy từ tb/ctrl để 'vectors/...' (trong các tb dùng đường dẫn tương đối) resolve đúng
    local log; log=$( cd "$ROOT/tb/ctrl" && timeout 300 vvp "$out" $plus 2>&1 )
    echo "$log" | grep -iE "ALL .*TEST|TEST PASSED|FAILED|TIMEOUT|accept|reject|message recovered" | tail -4
    # Verdict theo dòng tổng kết — KHÔNG bắt chữ "mismatch" (các tb in "0 mismatch" cả khi PASS).
    if echo "$log" | grep -qiE "TIMEOUT|did not complete"; then
        fail=$((fail+1)); results="$results\n  $top: FAIL (timeout)"
    elif echo "$log" | grep -qiE "ALL .*PASS|TEST PASSED"; then
        if echo "$log" | grep -qiE "FAILED"; then
            fail=$((fail+1)); results="$results\n  $top: FAIL"
        else
            pass=$((pass+1)); results="$results\n  $top: PASS"
        fi
    elif echo "$log" | grep -qiE "FAILED|MISMATCH \["; then
        fail=$((fail+1)); results="$results\n  $top: FAIL"
    else
        fail=$((fail+1)); results="$results\n  $top: NO VERDICT (xem log)"
    fi
}

# ---------- Kyber KeyGen ----------
if [ "$ONLY" = all ] || [ "$ONLY" = kyber_keygen ]; then
  run tb_kyber_keygen "" \
    "$(d VEC_DIR vectors/seed.hex)$(d T0_DIR vectors/expected_t_hat_0.hex)$(d T1_DIR vectors/expected_t_hat_1.hex)$(d T2_DIR vectors/expected_t_hat_2.hex)$(d A00_DIR vectors/expected_a00.hex)$(d SH0_DIR vectors/expected_s_hat_0.hex)"
fi
# ---------- Kyber Encrypt ----------
if [ "$ONLY" = all ] || [ "$ONLY" = kyber_encrypt ]; then
  run tb_kyber_encrypt "" \
    "$(d RHO_DIR vectors/enc_rho.hex)$(d RSEED_DIR vectors/enc_rseed.hex)$(d T0_DIR vectors/enc_t_hat_0.hex)$(d T1_DIR vectors/enc_t_hat_1.hex)$(d T2_DIR vectors/enc_t_hat_2.hex)$(d MSG_DIR vectors/enc_msg_poly.hex)$(d EXPECT_U0_DIR vectors/enc_expected_u_0.hex)$(d EXPECT_U1_DIR vectors/enc_expected_u_1.hex)$(d EXPECT_U2_DIR vectors/enc_expected_u_2.hex)$(d EXPECT_V_DIR vectors/enc_expected_v.hex)"
fi
# ---------- Kyber Decrypt ----------
if [ "$ONLY" = all ] || [ "$ONLY" = kyber_decrypt ]; then
  run tb_kyber_decrypt "" \
    "$(d S0_DIR vectors/dec_s_hat_0.hex)$(d S1_DIR vectors/dec_s_hat_1.hex)$(d S2_DIR vectors/dec_s_hat_2.hex)$(d U0_DIR vectors/dec_u_0.hex)$(d U1_DIR vectors/dec_u_1.hex)$(d U2_DIR vectors/dec_u_2.hex)$(d V_DIR vectors/dec_v.hex)$(d W_DIR vectors/dec_w.hex)$(d M_DIR vectors/dec_m_poly.hex)$(d MSG_DIR vectors/dec_expected_msg.hex)"
fi
# ---------- Dilithium KeyGen ----------
if [ "$ONLY" = all ] || [ "$ONLY" = dil_keygen ]; then
  run tb_dil_keygen "" \
    "$(d VEC_SEED vectors/dil_seed.hex)$(d VEC_T1_0 vectors/dil_expected_t1_0.hex)$(d VEC_T1_1 vectors/dil_expected_t1_1.hex)$(d VEC_T1_2 vectors/dil_expected_t1_2.hex)$(d VEC_T1_3 vectors/dil_expected_t1_3.hex)$(d VEC_T1_4 vectors/dil_expected_t1_4.hex)$(d VEC_T1_5 vectors/dil_expected_t1_5.hex)$(d VEC_T0_0 vectors/dil_expected_t0_0.hex)$(d VEC_T0_1 vectors/dil_expected_t0_1.hex)$(d VEC_T0_2 vectors/dil_expected_t0_2.hex)$(d VEC_T0_3 vectors/dil_expected_t0_3.hex)$(d VEC_T0_4 vectors/dil_expected_t0_4.hex)$(d VEC_T0_5 vectors/dil_expected_t0_5.hex)$(d VEC_S1_0 vectors/dil_expected_s1_0.hex)$(d VEC_S2_0 vectors/dil_expected_s2_0.hex)$(d VEC_S1H_0 vectors/dil_expected_s1_hat_0.hex)$(d VEC_A00 vectors/dil_expected_a00.hex)"
fi
# ---------- Dilithium Sign (đường dẫn vectors/ hardcode trong tb) ----------
if [ "$ONLY" = all ] || [ "$ONLY" = dil_sign ]; then
  run tb_dil_sign ""
fi
# ---------- Dilithium Verify ----------
if [ "$ONLY" = all ] || [ "$ONLY" = dil_verify ]; then
  run tb_dil_verify ""
fi

echo; echo "════════ TỔNG KẾT ctrl ════════"
echo -e "PASS=$pass  FAIL=$fail$results"
[ "$fail" -eq 0 ]
