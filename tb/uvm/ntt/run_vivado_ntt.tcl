# ===========================================================================
# run_vivado_ntt.tcl — block-level UVM cho ntt_core trong Vivado XSim.
# Chay NGOAI GUI:  Vivado Tcl Shell ->  source <file nay>
#   (hoac double-click run_ntt.bat). DUNG chay trong GUI Tcl console (xsim sap).
# ===========================================================================
set here [file dirname [file normalize [info script]]]      ;# tb/uvm/ntt
set root [file normalize [file join $here .. .. ..]]         ;# DACN
cd $here

# twiddle ROM .mem + golden vectors -> cwd (MEM_DIR rong, doc theo cwd)
foreach f {
    rtl/ntt/kyber_zetas.mem rtl/ntt/dilithium_zetas.mem
    vectors/tb/ntt_kyber_in.hex vectors/tb/ntt_kyber_out.hex
    vectors/tb/ntt_dilithium_in.hex vectors/tb/ntt_dilithium_out.hex
} { file copy -force [file join $root $f] $here }

set rtl [glob [file join $root rtl ntt *.v]]
puts "ROOT=$root  (ntt RTL: [llength $rtl] files)"

proc _run {label args} {
    puts "----- $label -----"
    if {[catch {exec -ignorestderr -- {*}$args} out]} { puts $out } else { puts $out }
}

_run xvlog xvlog -sv -L uvm ntt_if.sv ntt_pkg.sv ntt_tb_top.sv {*}$rtl
_run xelab xelab -L uvm -timescale 1ns/1ps -s ntt_sim ntt_tb_top

foreach seq {golden roundtrip} {
    _run "xsim NTT_SEQ=$seq" \
        xsim ntt_sim -R -testplusarg "NTT_SEQ=$seq" -testplusarg UVM_NO_RELNOTES
}
puts "===== run_vivado_ntt.tcl done ====="
