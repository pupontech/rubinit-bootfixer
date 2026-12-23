@echo off
rem ============================================================================
rem  BootFix.cmd - the one file to start, in all three environments:
rem    recovery command prompt without PowerShell -> engine\BootFix-Minimal.cmd
rem    PowerShell with WPF                        -> the window
rem    PowerShell without WPF                     -> engine\Run-Console.ps1
rem  Options: --text   start the text mode, not the window
rem           --cmd    start the plain command version
rem
rem  Must run in WinRE: no timeout, choice, net session, find or where, and no
rem  goto inside a ( ) block. Nothing here may need more than cmd.exe and reg.
rem  Pure ASCII, no BOM, CRLF line ends.
rem ============================================================================
rem ---- Capture our own path/args BEFORE enabling delayed expansion --------
rem A folder name such as "tool (1)" ends a ( ... ) block early when %~dp0 is
rem expanded inside it. !VAR! is substituted at run time, so it is safe.
set "BF_DP0=%~dp0"
set "BF_F0=%~f0"
set "BF_ARGS=%*"
setlocal EnableExtensions EnableDelayedExpansion
title Rubinit BootFixer

set "BF_ELEV_ATTEMPTED=0"
set "BF_MODE=gui"
for %%A in (!BF_ARGS!) do (
    if /i "%%~A"=="--elevation-attempted" set "BF_ELEV_ATTEMPTED=1"
    if /i "%%~A"=="--text" set "BF_MODE=text"
    if /i "%%~A"=="--cmd" set "BF_MODE=cmd"
)

set "BF_PE=0"
"!SystemRoot!\System32\reg.exe" query "HKLM\SYSTEM\CurrentControlSet\Control\MiniNT" >nul 2>&1
if not errorlevel 1 set "BF_PE=1"

set "BF_PS=!SystemRoot!\System32\WindowsPowerShell\v1.0\powershell.exe"
rem For tests only: pretend PowerShell is somewhere else, or missing. Refused in recovery
rem and in an elevated session: there the program to run never comes from a variable.
if not defined BOOTFIX_TEST_PSPATH goto :after_test_ps
if "!BF_PE!"=="1" goto :test_refused
"!SystemRoot!\System32\fltmc.exe" >nul 2>&1
if not errorlevel 1 goto :test_refused
set "BF_PS=!BOOTFIX_TEST_PSPATH!"
:after_test_ps

if "!BF_MODE!"=="cmd" goto :minimal
if not exist "!BF_PS!" goto :minimal
if "!BF_PE!"=="1" goto :start

rem ---- Outside recovery: at most ONE UAC prompt, decided by the real token ----
set "BF_SELF=!BF_F0!"
set "BF_PASS=--elevation-attempted"
if "!BF_MODE!"=="text" set "BF_PASS=--elevation-attempted --text"
"!BF_PS!" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "if(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){exit 0}else{exit 1}"
if not errorlevel 1 goto :start
if "!BF_ELEV_ATTEMPTED!"=="1" goto :not_elevated
echo  Asking for administrator rights...
"!BF_PS!" -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath $env:BF_SELF -ArgumentList $env:BF_PASS -Verb RunAs"
if errorlevel 1 goto :not_elevated
exit /b 0

:test_refused
echo  [ERROR] BOOTFIX_TEST_PSPATH is set. That test setting is refused in recovery and in
echo          an administrator session. Clear it and start again: set BOOTFIX_TEST_PSPATH=
exit /b 1

:not_elevated
echo.
echo  [ERROR] Rubinit BootFixer needs administrator rights and did not get them.
echo          Right-click BootFix.cmd and choose "Run as administrator".
pause
exit /b 1

:start
cd /d "!BF_DP0!"
if "!BF_MODE!"=="text" goto :text
echo.
echo  Rubinit BootFixer - opening the window. Leave this console open.
echo.
rem -STA is required for WPF. Never add -NonInteractive: Read-Host would throw.
"!BF_PS!" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "!BF_DP0!gui\Start-Gui.ps1"
set "BF_RC=!errorlevel!"
if "!BF_RC!"=="0" exit /b 0
if "!BF_RC!"=="3" goto :text
echo.
echo  [ERROR] The window ended with an error, exit !BF_RC!. Read the message above.
echo          Logs are in the run folder (gui-console.log) or !TEMP!\BootFix\gui-error.log
echo          The text mode does the same job: BootFix.cmd --text
pause
exit /b !BF_RC!

:text
"!BF_PS!" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "!BF_DP0!engine\Run-Console.ps1"
set "BF_RC=!errorlevel!"
echo.
pause
exit /b !BF_RC!

:minimal
if not exist "!BF_DP0!engine\BootFix-Minimal.cmd" goto :no_minimal
call "!BF_DP0!engine\BootFix-Minimal.cmd"
exit /b !errorlevel!

:no_minimal
echo  [ERROR] engine\BootFix-Minimal.cmd is missing next to this file.
exit /b 1
