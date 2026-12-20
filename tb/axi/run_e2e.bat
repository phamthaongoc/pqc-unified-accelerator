@echo off
setlocal
call "C:\AMDDesignTools\2025.2\Vivado\settings64.bat"
cd /d "C:\Users\PTNgoc\DACN\tb\axi"
echo Dang chay 6 thao tac end-to-end (co the mat 1-2 phut)...
echo Log day du: C:\Users\PTNgoc\DACN\tb\axi\run_e2e.log
echo.
vivado -mode batch -source "C:\Users\PTNgoc\DACN\tb\axi\run_vivado_e2e.tcl" -nojournal -nolog > run_e2e.log 2>&1
echo.
echo ================ TONG KET 6 THAO TAC ================
findstr /R "^  [1-6]\. " run_e2e.log
echo ====================================================
echo.
echo (Log day du o run_e2e.log)
pause
