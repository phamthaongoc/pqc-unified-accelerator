# Block-level UVM for `ntt_core` (Kyber/Dilithium NTT)

- `ntt_if.sv` — pin-level interface (external RAM port of ntt_core).
- `ntt_pkg.sv` — item / driver / agent / scoreboard / sequences / test / coverage.
- `ntt_tb_top.sv` — connects the DUT and starts `ntt_test`.

Two check styles, selected with `+NTT_SEQ=golden|roundtrip|all` (default all):

| `+NTT_SEQ=` | what | check |
|-------------|------|-------|
| `golden`    | forward NTT on `vectors/tb/ntt_*_{in,out}.hex` (both modes, 4 vecs each) | read-back == golden (mod q) — absolute |
| `roundtrip` | random P -> NTT -> INTT -> R (both modes) | R = c*P (mod q), via cross-multiply R[i]*P[k]==R[k]*P[i] — no Montgomery constant / reference model needed |

The driver plays ntt_core's external RAM port (load mem_a, pulse start, wait
done, read back). The round-trip check proves INTT inverts NTT up to one scalar,
without needing a software NTT model; golden proves forward NTT absolutely.

## Run (outside the GUI)

Vivado Tcl Shell (Start menu):
```
source C:/Users/PTNgoc/DACN/tb/uvm/ntt/run_vivado_ntt.tcl
```
or double-click `run_ntt.bat`. Do NOT `source` it in the Vivado GUI Tcl console
(xsim crashes there). Coverage (mode x op) is off unless compiled with
`+define+PQC_FCOV` on a covergroup-capable simulator.

Note: PMUL/basemul is not covered here (NTT + INTT only); it can be added later
with a pointwise reference.
