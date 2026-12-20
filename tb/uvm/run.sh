#!/usr/bin/env bash
# Run six independent UVM/AXI end-to-end cases. Requires Verilator >= 5.052
# and a checkout of the UVM 2020 reference implementation.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UVM_DIR="${UVM_DIR:?Set UVM_DIR to a UVM 2020 checkout containing src/uvm_pkg.sv}"
VERILATOR="${VERILATOR:-verilator}"
BUILD_DIR="${BUILD_DIR:-/tmp/pqc-uvm-build}"
JOBS="${JOBS:-2}"
mkdir -p "$BUILD_DIR"

cd "$ROOT"
mapfile -t RTL < <(find rtl -name '*.v' -print | sort)
MEM_DEFINE="\"$ROOT/rtl/ntt/\""
"$VERILATOR" --binary --timing -j "$JOBS" -Wno-fatal \
    --top-module pqc_uvm_top --Mdir "$BUILD_DIR" \
    -I"$UVM_DIR/src" -DUVM_NO_DPI \
    -DMEM_DIR="$MEM_DEFINE" \
    "$UVM_DIR/src/uvm_pkg.sv" \
    tb/uvm/axi_if.sv tb/uvm/pqc_uvm_pkg.sv tb/uvm/pqc_uvm_top.sv \
    "${RTL[@]}"

cd "$ROOT/tb/uvm"
for op in 0 1 2 3 4 5; do
    log="$BUILD_DIR/op${op}.log"
    echo "[UVM] operation $op"
    if ! "$BUILD_DIR/Vpqc_uvm_top" +PQC_OP="$op" +UVM_NO_RELNOTES >"$log" 2>&1; then
        tail -60 "$log"
        exit 1
    fi
    if grep -Eq 'UVM_(ERROR|FATAL) *: *[1-9]' "$log"; then
        tail -60 "$log"
        exit 1
    fi
    if grep -q '\$readmem file not found' "$log" || ! grep -q '\[SUMMARY\]' "$log"; then
        tail -60 "$log"
        exit 1
    fi
    grep -E '\[DONE\]|\[SUMMARY\]|UVM_(ERROR|FATAL)' "$log" | tail -5
done
echo "[UVM] PASS: all six AXI operations"
