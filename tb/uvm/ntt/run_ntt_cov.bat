@echo off
setlocal
call "C:\AMDDesignTools\2025.2\Vivado\settings64.bat"
cd /d "C:\Users\PTNgoc\DACN\tb\uvm\ntt"
vivado -mode batch -source "C:\Users\PTNgoc\DACN\tb\uvm\ntt\run_vivado_ntt_cov.tcl" -nojournal -nolog > run_ntt_cov.log 2>&1
echo ==== COVERAGE (ntt) ====
findstr /C:"REPORT:" /C:"xcrg" /C:"UVM_ERROR" run_ntt_cov.log
echo Mo file: C:\Users\PTNgoc\DACN\tb\uvm\ntt\cov_report\dashboard.html
pause
