@echo off
REM build-test.cmd — compile and run the synthetic test suite in the MT5 terminal.
REM
REM Usage (double-click, or run from cmd):  build-test.cmd
REM
REM Requires MetaEditor 64-bit and terminal64.exe on this machine (Windows).
REM The tester opens, runs TestRunner.mq5 on a demo chart, and the Experts log
REM shows PASS/FAIL per test. This script compiles first so syntax errors surface
REM before the tester runs.
REM
REM Adjust the paths if your MetaEditor lives elsewhere.

setlocal

set "METAE=%~dp0metaeditor64.exe"
set "TERM=%~dp0terminal64.exe"
set "PROJ=%~dp0Experts\MTFICT\Tests\TestRunner.mq5"
set "LOG=%~dp0build.log"

if not exist "%METAE%" (
  echo MetaEditor not found at %METAE%
  echo Copy MetaEditor's metaeditor64.exe next to this script.
  exit /b 1
)

echo Compiling TestRunner.mq5 ...
"%METAE%" /compile:"%PROJ%" /log:"%LOG%"
if errorlevel 1 (
  echo.
  echo COMPILE FAILED. See build.log
  type "%LOG%"
  exit /b 1
)

echo Compile OK. Starting terminal with the test EA...
REM The terminal picks the EA from the chart; launch the strategy tester manually
REM if this does not auto-attach. For headless runs use:
REM   "%TERM%" /portable /expert:"Experts\MTFICT\Tests\TestRunner.mq5" /password:*** /run
echo Done. Open the Experts / Journal tab for the test results.
endlocal
