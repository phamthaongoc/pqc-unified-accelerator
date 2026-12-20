@echo off
setlocal
call "C:\AMDDesignTools\2025.2\Vivado\settings64.bat"
cd /d "C:\Users\PTNgoc\DACN\tb\uvm\ntt"
echo Dang chay UVM NTT (golden + round-trip)... log: run_ntt.log
echo.
vivado -mode batch -source "C:\Users\PTNgoc\DACN\tb\uvm\ntt\run_vivado_ntt.tcl" -nojournal -nolog > run_ntt.log 2>&1
echo.
echo ================ KET QUA (NTT) ================
findstr /C:"NTT_SB" /C:"NTT_RT" /C:"UVM_ERROR" /C:"UVM_FATAL" /C:"GOLDEN" run_ntt.log
echo ==============================================
echo (Log day du: run_ntt.log)
pause
