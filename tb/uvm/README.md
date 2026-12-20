# UVM integration tests for `pqc_top`

This is one AXI4-Lite UVM environment with six independent end-to-end cases.
`pqc_uvm_top.sv` connects the Verilog DUT to the SystemVerilog interface.
`pqc_uvm_pkg.sv` contains the AXI sequencer, driver, monitor, scoreboard and
plan-driven sequence. `plans/op0.plan` through `op5.plan` reuse the existing
golden vectors under `tb/ctrl/vectors`.

Operation mapping: 0 Kyber KeyGen, 1 Kyber Encrypt, 2 Kyber Decrypt,
3 Dilithium KeyGen, 4 Dilithium Sign, 5 Dilithium Verify.

Run from WSL/Linux with Verilator 5.052 or newer and UVM 2020:

```sh
UVM_DIR=/path/to/uvm VERILATOR=/path/to/verilator bash tb/uvm/run.sh
```

The script compiles once, starts each operation from a fresh reset, and fails
on a nonzero process exit, missing ROM or UVM errors. Set `JOBS` to control
parallel C++ compilation (default 2). Logs are in `BUILD_DIR` (default
`/tmp/pqc-uvm-build`). The plan paths assume the executable runs in `tb/uvm`.

Checks cover the six AXI operation results already represented by golden
vectors. Dilithium KeyGen checks all six `t1` and `t0` polynomials; the old
AXI test checks only `t1[0]`. Decrypt checks the recovered 32-byte message.
Verify checks acceptance of the known valid signature. These cases do not
establish internal state coverage or board-level behavior.

## Functional coverage (added)

`pqc_uvm_pkg.sv` now contains a `pqc_coverage` component (a UVM subscriber on
the monitor's read and write analysis ports) with these covergroups:

- `cg_op`     — which of the six operations ran (0..5).
- `cg_ctrl`   — engine select and start bit written to `CTRL`, crossed.
- `cg_read` / `cg_write` — which control registers were read / written, plus
  RRESP/BRESP okay-vs-error.
- `cg_status` — whether the done bit (`STATUS[1]`) was observed.

The whole coverage path is wrapped in `` `ifdef PQC_FCOV `` and is OFF by default,
so Vivado XSim and Verilator compile and run the checker unchanged. Enable it
only on a simulator with covergroup support (e.g. Xcelium) by adding
`+define+PQC_FCOV`:

```sh
bash tb/uvm/run_xrun.sh      # compiles once, runs op0..op5, merges with imc
```

Coverage here measures the control/interface stimulus space, not internal
datapath state. Per-module coverage (NTT, sampler, codec, Keccak) still needs
dedicated block-level environments.
