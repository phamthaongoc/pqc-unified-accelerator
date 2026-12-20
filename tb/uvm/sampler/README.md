# Block-level UVM env for `rej_uniform` (Dilithium matrix-A sampler)

Constrained-random, reference-model-checked UVM environment for `rtl/sample/rej_uniform.v`.

- `rej_uniform_if.sv`   — pin-level interface.
- `rej_uniform_pkg.sv`  — item/driver/monitor/agent/scoreboard/coverage/sequences/test.
- `rej_uniform_tb_top.sv` — connects the DUT and starts `ru_test`.

The **driver plays the SHAKE-128 squeeze source** (feeds `din` on `din_next`,
mirroring `tb/sample/tb_rej_uniform.v`). The **scoreboard** predicts the expected
coefficient stream with a byte-exact reference model (`rej_uniform_model`: flatten
words to little-endian bytes, take 3-byte groups, clear bit 23, accept if `< q`)
and checks the DUT output in order, including `coeff_idx`.

Three sequences, selected with `+RU_SEQ`:

| `+RU_SEQ=` | stimulus | purpose |
|------------|----------|---------|
| `file`     | the existing golden vector `tb/sample/vectors/rej_uniform_input.hex` | known-good self-check |
| `rand`     | 320 random SHAKE words | constrained-random (default) |
| `reject`   | candidates forced into `[q, 2^23)` periodically | exercises the reject path |

## Run

Xcelium (full functional coverage):
```sh
bash tb/uvm/sampler/run_xrun.sh
```
Verilator smoke-test (covergroups skipped via `ifndef VERILATOR`):
```sh
UVM_DIR=/path/to/uvm bash tb/uvm/sampler/run_verilator.sh
```

## Coverage (Xcelium)

- `cg_cand` — per candidate: accept/reject × value band (low/mid/high/reject-band).
- `cg_run`  — number of rejects per run (none/few/some/many).

Run `file` + `rand` for the accept-heavy real distribution and `reject` to close
the reject bins, then merge (the script does this with `imc`).

## Running in Vivado (XSim)

XSim ships with UVM built in, so this env runs in Vivado — functional coverage
is left off (XSim covergroup support is limited), but the reference-model
checker and constrained-random stimulus all run:

```sh
bash tb/uvm/sampler/run_vivado.sh      # xvlog -L uvm / xelab -L uvm / xsim
```

GUI (project mode): add the three `.sv` files + `rtl/sample/rej_uniform.v` as
simulation sources, set the simulation top to `rej_uniform_tb_top`, and in
Simulation Settings add `-L uvm` to the xvlog/xelab options and
`-testplusarg RU_SEQ=file` to xsim. Coverage stays off unless you compile with
`+define+PQC_FCOV` on a tool that supports covergroups.
