# ntt_core UVM + functional coverage (XSim 2025.2). Chay NGOAI GUI:
#   Vivado Tcl Shell ->  source .../ntt/run_vivado_ntt_cov.tcl   (hoac run_ntt_cov.bat)
set here   [file dirname [file normalize [info script]]]       ;# tb/uvm/ntt
set root   [file normalize [file join $here .. .. ..]]
set covdir [file join $here xsim_cov]
set rptdir [file join $here cov_report]
cd $here
foreach f {
    rtl/ntt/kyber_zetas.mem rtl/ntt/dilithium_zetas.mem
    vectors/tb/ntt_kyber_in.hex vectors/tb/ntt_kyber_out.hex
    vectors/tb/ntt_dilithium_in.hex vectors/tb/ntt_dilithium_out.hex
} { file copy -force [file join $root $f] $here }
set rtl [glob [file join $root rtl ntt *.v]]
proc _run {label args} { puts "----- $label -----"; if {[catch {exec -ignorestderr -- {*}$args} o]} {puts $o} else {puts $o} }

_run xvlog xvlog -sv -L uvm -d PQC_FCOV ntt_if.sv ntt_pkg.sv ntt_tb_top.sv {*}$rtl
_run xelab xelab -L uvm -d PQC_FCOV -timescale 1ns/1ps -s ntt_sim ntt_tb_top
_run "xsim NTT_SEQ=all" \
    xsim ntt_sim -R -cov_db_dir $covdir -cov_db_name ntt_all \
        -testplusarg "NTT_SEQ=all" -testplusarg UVM_NO_RELNOTES

puts "----- xcrg (functional coverage) -----"
if {[catch {exec -ignorestderr -- xcrg -dir $covdir -db_name ntt_all \
        -report_dir $rptdir -report_format html} r]} { puts $r }
puts "REPORT: [file join $rptdir dashboard.html]"
