#!/usr/bin/env bash
# Smoke-test the rej_uniform block-level UVM env on Verilator (no covergroups).
# Runs the known-good golden vector, then constrained-random, then reject-biased.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
UVM_DIR="${UVM_DIR:?Set UVM_DIR to a UVM 2020 checkout containing src/uvm_pkg.sv}"
VERILATOR="${VERILATOR:-verilator}"
BUILD_DIR="${BUILD_DIR:-/tmp/ru-uvm-build}"
JOBS="${JOBS:-2}"
mkdir -p "$BUILD_DIR"
cd "$ROOT"
"$VERILATOR" --binary --timing -j "$JOBS" -Wno-fatal \
    --top-module rej_uniform_tb_top --Mdir "$BUILD_DIR" \
    -I"$UVM_DIR/src" -DUVM_NO_DPI \
    "$UVM_DIR/src/uvm_pkg.sv" \
    tb/uvm/sampler/rej_uniform_if.sv \
    tb/uvm/sampler/rej_uniform_pkg.sv \
    tb/uvm/sampler/rej_uniform_tb_top.sv \
    rtl/sample/rej_uniform.v
for mode in file rand reject; do
    echo "[RU] +RU_SEQ=$mode"
    "$BUILD_DIR/Vrej_uniform_tb_top" +RU_SEQ="$mode" +UVM_NO_RELNOTES \
        | grep -E 'RU_SB|RU_MISMATCH|RU_COUNT|UVM_(ERROR|FATAL)' | tail -4
done
echo "[RU] done"
