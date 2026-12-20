#!/usr/bin/env bash
# Run the rej_uniform UVM env in Vivado XSim (uses Vivado's built-in UVM).
# Functional coverage is OFF (XSim covergroup support is limited); the
# reference-model checker and constrained-random stimulus all run.
# Needs Vivado on PATH so that xvlog/xelab/xsim are callable.
# If you hit a UVM DPI error, add  -d UVM_NO_DPI  to the xvlog line.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"
xvlog -sv -L uvm \
    tb/uvm/sampler/rej_uniform_if.sv \
    tb/uvm/sampler/rej_uniform_pkg.sv \
    tb/uvm/sampler/rej_uniform_tb_top.sv \
    rtl/sample/rej_uniform.v
xelab -L uvm -timescale 1ns/1ps -s ru_sim rej_uniform_tb_top
for mode in file rand reject; do
    echo "===== +RU_SEQ=$mode ====="
    xsim ru_sim -R -testplusarg "RU_SEQ=$mode" -testplusarg UVM_NO_RELNOTES
done
