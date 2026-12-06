#!/usr/bin/env bash
# Build + run AXI integration tests for pqc_top.
# Phai chay tu goc repo (dacn/). Xu ly MEM_DIR (twiddle ROM) va thu muc vector.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MEM="$ROOT/rtl/ntt/"
TB="${1:-tb/axi/tb_pqc_axi.v}"           # mac dinh: keygen; truyen tb khac de chay Sign/Verify
TOP="$(basename "$TB" .v)"
OUT="/tmp/${TOP}"

echo "[build] $TOP  (MEM_DIR=$MEM)"
iverilog -g2012 -D MEM_DIR="\"$MEM\"" -o "$OUT" -s "$TOP" \
    "$ROOT/$TB" $(find "$ROOT/rtl" -name '*.v')

# $readmemh trong tb dung duong dan tuong doi '../ctrl/vectors/...' => chay tu tb/axi
echo "[run]   $TOP  (cwd=$(dirname "$ROOT/$TB"))"
cd "$(dirname "$ROOT/$TB")"
vvp "$OUT"
