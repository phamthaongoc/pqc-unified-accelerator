# rej_uniform UVM + functional coverage (XSim 2025.2). Chay NGOAI GUI:
#   Vivado Tcl Shell ->  source .../sampler/run_vivado_cov.tcl   (hoac run_cov.bat)
set here   [file dirname [file normalize [info script]]]
set root   [file normalize [file join $here .. .. ..]]
set covdir [file join $root tb uvm sampler xsim_cov]
set rptdir [file join $root tb uvm sampler cov_report]
cd $root
proc _run {label args} { puts "----- $label -----"; if {[catch {exec -ignorestderr -- {*}$args} o]} {puts $o} else {puts $o} }

_run xvlog xvlog -sv -L uvm -d PQC_FCOV \
    tb/uvm/sampler/rej_uniform_if.sv tb/uvm/sampler/rej_uniform_pkg.sv \
    tb/uvm/sampler/rej_uniform_tb_top.sv rtl/sample/rej_uniform.v
_run xelab xelab -L uvm -d PQC_FCOV -timescale 1ns/1ps -s ru_sim rej_uniform_tb_top

foreach mode {file rand reject rejheavy} {
    _run "xsim RU_SEQ=$mode" \
        xsim ru_sim -R -cov_db_dir $covdir -cov_db_name ru_$mode \
            -testplusarg "RU_SEQ=$mode" -testplusarg UVM_NO_RELNOTES
}

# gop 3 DB -> 1 report HTML (xcrg: -dir/-db_name tung cap, -merge_dir, -report_dir)
puts "----- xcrg (merged functional coverage) -----"
if {[catch {exec -ignorestderr -- xcrg \
        -dir $covdir -db_name ru_file \
        -dir $covdir -db_name ru_rand \
        -dir $covdir -db_name ru_reject \
        -dir $covdir -db_name ru_rejheavy \
        -merge_dir [file join $covdir merged] -merge_db_name ru_merged \
        -report_dir $rptdir -report_format html} r]} { puts $r }
puts "REPORT: [file join $rptdir dashboard.html]"
