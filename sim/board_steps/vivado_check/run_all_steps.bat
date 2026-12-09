@echo off
rem ===========================================================================
rem run_all_steps.bat -- Vivado synthesis of every board step + simulation of
rem the SYNTHESISED netlist with the board-step testbench (tb_board_step.vhd).
rem No licence needed: the licence-free xczu7ev has the same synthesis engine
rem and DSP48E2 / LUTRAM fabric as the ZCU102's xczu9eg, and enough DSPs for
rem the 64-bit steps. This catches synthesis mistakes like the 'integer / 5'
rem one Badr found in partitioner v6 before anything goes to the board.
rem
rem   sim\board_steps\vivado_check\run_all_steps.bat          steps 4 5 6 7 8 9
rem   sim\board_steps\vivado_check\run_all_steps.bat 5 7      only these steps
rem
rem The files of each step come from its git tag (step-4 .. step-9) through
rem "git show": the files you have checked out are not touched.
rem Results:
rem   sim\board_steps\vivado_check\out\SUMMARY.txt   one line per step: PASS/FAIL
rem   sim\board_steps\vivado_check\out\step-N\       logs, reports, c_*.hex
rem The 64-bit steps make large netlists: start it and let it run (an hour or more).
rem Another Vivado folder:  set TN_VIVADO=D:\Xilinx\2025.1.1\Vivado\bin
rem Another part:           set TN_PART=xczu5ev-sfvc784-1-e
rem ===========================================================================
setlocal
set "HERE=%~dp0"
set "VIV=C:\Xilinx\2025.1.1\Vivado\bin"
if not "%TN_VIVADO%"=="" set "VIV=%TN_VIVADO%"
set "PART=xczu7ev-ffvc1156-2-e"
if not "%TN_PART%"=="" set "PART=%TN_PART%"
cd /d "%HERE%"
for %%I in ("%HERE%..\..\..") do set "ROOT=%%~fI"
set "STEPS=%*"
if "%STEPS%"=="" set "STEPS=4 5 6 7 8 9"
if not exist "%VIV%\vivado.bat" (echo Vivado not found in %VIV% - set TN_VIVADO & exit /b 1)
where python >nul 2>&1 || (echo python not found on the PATH & exit /b 1)
if not exist out mkdir out
python "%HERE%make_data.py" || exit /b 1
for %%S in (%STEPS%) do call :step %%S
python "%HERE%compare_post_synth.py" "%HERE%out"
exit /b %errorlevel%

rem ---------------------------------------------------------------------------
:step
set "S=%1"
set "D=%HERE%out\step-%S%"
echo.
echo ================ step %S% ================
if exist "%D%" rmdir /s /q "%D%"
mkdir "%D%\src"
for %%F in (teranova_core tn_partitioner tn_m2p tn_matmul tn_acc tn_writer STEP) do call :get %%F
if not exist "%D%\src\teranova_core.vhd" (echo tag step-%S% not found & exit /b 0)
for %%F in ("%D%\src\teranova_core.vhd") do if %%~zF==0 (echo tag step-%S% not found - git fetch the bundle first & exit /b 0)
echo synthesis for %PART% ...
call "%VIV%\vivado.bat" -mode batch -nojournal -log "%D%\ooc_synth.log" -source "%HERE%ooc_synth.tcl" -tclargs "%D%\src" "%D%" %PART% > "%D%\vivado_stdout.txt" 2>&1
if not exist "%D%\teranova_core_funcsim.vhd" (echo synthesis FAILED for step %S% - see %D%\ooc_synth.log & exit /b 0)
set "VB=8"
if %S% GEQ 9 set "VB=2"
mkdir "%D%\xsim"
pushd "%D%\xsim"
echo compile the netlist ...
call "%VIV%\xvhdl.bat" -work xil_defaultlib ..\teranova_core_funcsim.vhd > xvhdl_netlist.log 2>&1
if errorlevel 1 (echo xvhdl of the netlist FAILED & popd & exit /b 0)
call "%VIV%\xvhdl.bat" --2008 -work xil_defaultlib "%ROOT%\sim\axi_rd_mem_model.vhd" "%ROOT%\sim\board_steps\axi_wr_mem_model.vhd" "%ROOT%\sim\board_steps\tb_board_step.vhd" > xvhdl_tb.log 2>&1
if errorlevel 1 (echo xvhdl of the testbench FAILED & popd & exit /b 0)
call :case hello 20 0 1
call :case hello 20 0 2
if "%VB%"=="2" (call :case saturate 100 2 2) else (call :case random 100 3 1)
popd
exit /b 0

rem ---------------------------------------------------------------------------
:get
if "%1"=="STEP" (
  git -C "%ROOT%" show step-%S%:hdl/core/STEP > "%D%\src\STEP" 2>nul
) else (
  git -C "%ROOT%" show step-%S%:hdl/core/%1.vhd > "%D%\src\%1.vhd" 2>nul
)
exit /b 0

rem ---------------------------------------------------------------------------
:case
echo simulate %1 L=%2 stall=%3 runs=%4 ...
copy /y "%HERE%data\a_b_%1_%VB%.hex" a_b.hex > nul
call "%VIV%\xelab.bat" -debug off -relax -L unisim -L xil_defaultlib xil_defaultlib.tb_board_step -s tb_%1_%2_%3_%4 -generic_top "B_LATENCY=%2" -generic_top "W_STALL_N=%3" -generic_top "RUNS=%4" -generic_top "VAL_BYTES=%VB%" > xelab_%1_%2_%3_%4.log 2>&1
if errorlevel 1 (echo xelab FAILED for %1 & exit /b 0)
call "%VIV%\xsim.bat" tb_%1_%2_%3_%4 -R > xsim_%1_%2_%3_%4.log 2>&1
copy /y c_out.hex c_%1_%2_%3_%4.hex > nul
findstr /c:"blocks_written=" /c:"run2 blocks_total=" /c:"PERF address_errors" xsim_%1_%2_%3_%4.log
exit /b 0
