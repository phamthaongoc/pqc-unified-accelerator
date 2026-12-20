# ---------------------------------------------------------------------------
# Run the rej_uniform UVM env in Vivado XSim from the Tcl console / Tcl Shell:
#     source tb/uvm/sampler/run_vivado.tcl
# Uses Vivado's built-in UVM (-L uvm). Functional coverage is OFF by default
# (add  -d PQC_FCOV  to xvlog + xelab to try it). Runs file -> rand -> reject.
# ---------------------------------------------------------------------------
set here [file dirname [file normalize [info script]]]
set root [file normalize [file join $here .. .. ..]]
cd $root
puts "ROOT = $root"

proc _run {label args} {
    puts "----- $label -----"
    if {[catch {exec -ignorestderr -- {*}$args} out]} {
        puts $out
        puts "\[run_vivado\] '$label' returned a nonzero status (see log above)."
    } else {
        puts $out
    }
}

_run xvlog xvlog -sv -L uvm \
    tb/uvm/sampler/rej_uniform_if.sv \
    tb/uvm/sampler/rej_uniform_pkg.sv \
    tb/uvm/sampler/rej_uniform_tb_top.sv \
    rtl/sample/rej_uniform.v

_run xelab xelab -L uvm -timescale 1ns/1ps -s ru_sim rej_uniform_tb_top

foreach mode {file rand reject} {
    _run "xsim RU_SEQ=$mode" \
        xsim ru_sim -R -testplusarg "RU_SEQ=$mode" -testplusarg UVM_NO_RELNOTES
}
puts "===== run_vivado.tcl done ====="
