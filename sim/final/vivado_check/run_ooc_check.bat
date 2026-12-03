@echo off
rem ---------------------------------------------------------------------------
rem run_ooc_check.bat -- Vivado synthesis of hdl\rung9 + simulation of the
rem SYNTHESISED netlist with the board testbench (sim\final\tb_teranova_core.vhd).
rem No licence needed (xczu3eg). Results in sim\final\vivado_check\out\.
rem The C results (c_<case>.hex) are compared with the bit-exact model by
rem sim\final\compare_ooc.py.
rem ---------------------------------------------------------------------------
setlocal
set VIV=C:\Xilinx\2025.1.1\Vivado\bin
cd /d "%~dp0"
set ROOT=%~dp0..\..\..
if not exist out mkdir out
call "%VIV%\vivado.bat" -mode batch -nojournal -log out\ooc_synth.log -source ooc_synth.tcl
if errorlevel 1 goto fail
if not exist out\teranova_core_funcsim.vhd goto fail
if exist out\xsim rmdir /s /q out\xsim
mkdir out\xsim
cd out\xsim
call "%VIV%\xvhdl.bat" -work xil_defaultlib ..\teranova_core_funcsim.vhd > xvhdl_netlist.log 2>&1
if errorlevel 1 goto fail
call "%VIV%\xvhdl.bat" --2008 -work xil_defaultlib "%ROOT%\sim\axi_rd_mem_model.vhd" "%ROOT%\sim\axi_mem_model128.vhd" "%ROOT%\sim\final\tb_teranova_core.vhd" > xvhdl_tb.log 2>&1
if errorlevel 1 goto fail
call :case hello    20  0 1
call :case random   20  0 2
call :case saturate 100 3 2
call :case random   200 0 1
echo.
echo POST-SYNTHESIS SIMULATION DONE - results in %CD%
goto :eof

:case
echo === case %1 L=%2 stall=%3 runs=%4
copy /y "..\..\data\a_b_%1.hex" a_b.hex > nul
call "%VIV%\xelab.bat" -debug off -relax -L unisim -L xil_defaultlib xil_defaultlib.tb_teranova_core -s tb_%1_%2_%3_%4 -generic_top "B_LATENCY=%2" -generic_top "W_STALL_N=%3" -generic_top "RUNS=%4" > xelab_%1_%2_%3_%4.log 2>&1
if errorlevel 1 (echo xelab FAILED for %1 & exit /b 1)
call "%VIV%\xsim.bat" tb_%1_%2_%3_%4 -R > xsim_%1_%2_%3_%4.log 2>&1
copy /y c_out.hex c_%1_%2_%3_%4.hex > nul
findstr /c:"blocks_written=" /c:"run2 blocks_total=" /c:"PERF address_errors" /c:"PERF overflow" xsim_%1_%2_%3_%4.log
exit /b 0

:fail
echo.
echo FAILED - see the logs in sim\final\vivado_check\out
exit /b 1
