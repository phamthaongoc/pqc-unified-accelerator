# ===========================================================================
# run_vivado_e2e.tcl — 6 thao tac END-TO-END qua AXI trong Vivado XSim.
# Chay TOT NHAT ngoai GUI:  vivado -mode batch -source <file nay>
#   (hoac double-click run_e2e.bat). Chay trong GUI Tcl console cung duoc
#   nhung xsim de sap do xung dot engine.
# Moi thao tac duoc co lap trong xsim.dir rieng (xoa truoc moi lan).
# ===========================================================================
set here [file dirname [file normalize [info script]]]      ;# tb/axi
set root [file normalize [file join $here .. ..]]            ;# DACN
cd $here                                                     ;# ../ctrl/vectors + .mem resolve

file copy -force [file join $root rtl ntt kyber_zetas.mem]     $here
file copy -force [file join $root rtl ntt dilithium_zetas.mem] $here

proc findv {dir} {
    set r {}
    foreach f [glob -nocomplain -directory $dir *] {
        if {[file isdirectory $f]} { set r [concat $r [findv $f]] } \
        elseif {[string match *.v $f]} { lappend r $f }
    }
    return $r
}
set rtl [findv [file join $root rtl]]
puts "ROOT=$root   (RTL files: [llength $rtl])"

set tests {
    {tb_pqc_kyber_keygen_axi  "1. Kyber KeyGen"}
    {tb_pqc_kyber_encrypt_axi "2. Kyber Encrypt"}
    {tb_pqc_kyber_decrypt_axi "3. Kyber Decrypt"}
    {tb_pqc_axi               "4. Dilithium KeyGen"}
    {tb_pqc_sign_axi          "5. Dilithium Sign"}
    {tb_pqc_verify_axi        "6. Dilithium Verify"}
}

set summary {}
foreach t $tests {
    set top  [lindex $t 0]
    set name [lindex $t 1]
    puts "\n======== $name ($top) ========"
    catch {file delete -force [file join $here xsim.dir]}
    catch {file delete -force [file join $here .Xil]}
    if {[catch {exec -ignorestderr -- xvlog {*}$rtl [file join $here $top.v]} out]} {
        puts $out; lappend summary "$name: COMPILE FAIL"; continue }
    if {[catch {exec -ignorestderr -- xelab -timescale 1ns/1ps -s ${top}_sim $top} out]} {
        puts $out; lappend summary "$name: ELAB FAIL"; continue }
    set log ""
    catch {exec -ignorestderr -- xsim ${top}_sim -R} log
    puts $log
    if {[regexp -nocase {pass} $log] && ![regexp -nocase {fail|timeout|access_violation|segmentation} $log]} {
        lappend summary "$name: PASS"
    } elseif {[regexp -nocase {access_violation|segmentation} $log]} {
        lappend summary "$name: XSIM CRASH"
    } else {
        lappend summary "$name: CHECK LOG"
    }
}

puts "\n================ TONG KET 6 THAO TAC ================"
foreach s $summary { puts "  $s" }
puts "===================================================="
