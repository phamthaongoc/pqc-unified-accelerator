#!/usr/bin/env bash
# Run the rej_uniform block-level UVM env on Xcelium WITH functional coverage.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"
COV_DIR="${COV_DIR:-$ROOT/tb/uvm/sampler/cov_work}"
xrun -elaborate -64bit -sv -uvm -timescale 1ns/1ps -Wno-fatal \
     -coverage functional -covoverwrite -define PQC_FCOV -covworkdir "$COV_DIR" \
     -top rej_uniform_tb_top \
     tb/uvm/sampler/rej_uniform_if.sv \
     tb/uvm/sampler/rej_uniform_pkg.sv \
     tb/uvm/sampler/rej_uniform_tb_top.sv \
     rtl/sample/rej_uniform.v
for mode in file rand reject; do
    echo "[RU] +RU_SEQ=$mode"
    xrun -R -covworkdir "$COV_DIR" -covtest "ru_${mode}" \
         +RU_SEQ="$mode" +UVM_NO_RELNOTES
done
echo "[RU] merging coverage -> ${COV_DIR}/merged"
imc -batch -execcmd "merge ${COV_DIR}/scope/ru_* -out ${COV_DIR}/merged -overwrite; load -run ${COV_DIR}/merged; report -summary -metrics covergroup"
echo "[RU] GUI:  imc -load ${COV_DIR}/merged"
