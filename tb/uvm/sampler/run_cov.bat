@echo off
setlocal
call "C:\AMDDesignTools\2025.2\Vivado\settings64.bat"
cd /d "C:\Users\PTNgoc\DACN\tb\uvm\sampler"
vivado -mode batch -source "C:\Users\PTNgoc\DACN\tb\uvm\sampler\run_vivado_cov.tcl" -nojournal -nolog > run_cov.log 2>&1
echo ==== COVERAGE (sampler) ====
findstr /C:"REPORT:" /C:"xcrg" /C:"UVM_ERROR" run_cov.log
echo Mo file: C:\Users\PTNgoc\DACN\tb\uvm\sampler\cov_report\dashboard.html
pause
