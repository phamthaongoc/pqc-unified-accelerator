#!/usr/bin/env bash
# Run the six UVM/AXI cases on Cadence Xcelium WITH functional coverage.
# Verilator (run.sh) ignores the covergroups (guarded by `ifndef VERILATOR);
# use this script to actually collect and merge functional coverage.
# Flags may need minor tweaks for your Xcelium version.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT/tb/uvm"
mapfile -t RTL < <(find "$ROOT/rtl" -name '*.v' -print | sort)
COV_DIR="${COV_DIR:-$ROOT/tb/uvm/cov_work}"

# Compile + elaborate once (UVM built into Xcelium), coverage instrumented.
xrun -elaborate -64bit -sv -uvm -timescale 1ns/1ps -Wno-fatal \
     -coverage functional -covoverwrite -define PQC_FCOV -covworkdir "$COV_DIR" \
     -define MEM_DIR="\"$ROOT/rtl/ntt/\"" \
     -top pqc_uvm_top \
     axi_if.sv pqc_uvm_pkg.sv pqc_uvm_top.sv "${RTL[@]}"

# Re-run the snapshot once per operation, each into its own cov test.
for op in 0 1 2 3 4 5; do
    echo "[xrun] operation $op"
    xrun -R -covworkdir "$COV_DIR" -covtest "op${op}" \
         +PQC_OP="${op}" +UVM_NO_RELNOTES
done

# Merge the six runs and print a covergroup summary.
echo "[xrun] merging coverage into ${COV_DIR}/merged ..."
imc -batch -execcmd "merge ${COV_DIR}/scope/op* -out ${COV_DIR}/merged -overwrite; load -run ${COV_DIR}/merged; report -summary -metrics covergroup"
echo "[xrun] open the GUI with:  imc -load ${COV_DIR}/merged"
