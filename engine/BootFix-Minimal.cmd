@echo off
rem ============================================================================
rem  BootFix-Minimal.cmd - for the stock recovery command prompt, which has no
rem  PowerShell. Started by BootFix.cmd, or directly.
rem
rem  Uses only cmd.exe and reg, diskpart, bcdedit, bcdboot, dism, manage-bde,
rem  attrib, wpeutil, each by full path. No timeout, choice, net session, find.
rem  No goto inside a ( ) block. diskpart text is read as ENGLISH; on other
rem  languages the operator picks the system partition from a list.
rem  Nothing is formatted, repartitioned or deleted. Every change shows its
rem  commands first and needs the word REPAIR.
rem  Pure ASCII, no BOM, CRLF line ends.
rem ============================================================================
setlocal EnableExtensions EnableDelayedExpansion
set "BM_BIN=!SystemRoot!\System32\"
set "BM_LETTERS=C D E F G H I J K L M N O P Q R S T U V W Y Z"
set "BM_ISPE=0"
"!BM_BIN!reg.exe" query "HKLM\SYSTEM\CurrentControlSet\Control\MiniNT" >nul 2>&1
if not errorlevel 1 set "BM_ISPE=1"
rem For tests only: a folder with fake programs, and the letters to look at.
rem They are refused in recovery and in an elevated session: there the programs to run
rem must never come from an environment variable.
if not defined BOOTFIX_TEST_BIN goto :after_test_bin
if "!BM_ISPE!"=="1" goto :test_refused
"!SystemRoot!\System32\fltmc.exe" >nul 2>&1
if not errorlevel 1 goto :test_refused
set "BM_BIN=!BOOTFIX_TEST_BIN!\"
set "BM_LETTERS=!BOOTFIX_TEST_LETTERS!"
set "BM_ISPE=1"
:after_test_bin
if not defined TEMP set "TEMP=!SystemRoot!\Temp"
set "BM_IN=!TEMP!\bootfix-in-!RANDOM!.txt"
set "BM_OUT=!TEMP!\bootfix-out-!RANDOM!.txt"
set "BM_LOG=!TEMP!\bootfix-minimal-!RANDOM!.log"
set "BM_TEMPLETTER="
set "BM_RC=0"
call :log "=== BootFix-Minimal started ==="
call :log "PE=!BM_ISPE! SystemRoot=!SystemRoot! TEMP=!TEMP!"

echo.
echo  Rubinit BootFixer, plain command version
echo  ------------------------------
if "!BM_ISPE!"=="1" goto :find_windows
echo  This version only works from the recovery command prompt, on a Windows
echo  that is not running. In Windows or Safe Mode start BootFix.cmd instead.
exit /b 2

:test_refused
echo  [ERROR] BOOTFIX_TEST_BIN is set. That test setting is refused in recovery and in
echo          an administrator session. Clear it and start again: set BOOTFIX_TEST_BIN=
exit /b 1

rem ==== choose the Windows ====================================================
:find_windows
set "BM_N=0"
echo  Looking for Windows...
for %%L in (!BM_LETTERS!) do (
    set "BM_HIT="
    if exist "%%L:\Windows\System32\config\SYSTEM" set "BM_HIT=1"
    if exist "%%L:\Windows\System32\ntoskrnl.exe" set "BM_HIT=1"
    if /i "%%L:"=="!SystemDrive!" if not defined BOOTFIX_TEST_BIN set "BM_HIT="
    if defined BM_HIT (
        set /a "BM_N+=1" >nul
        set "BM_WIN!BM_N!=%%L"
        echo    !BM_N!. %%L:\Windows
    )
)
if "!BM_N!"=="0" goto :no_windows
set "BM_W=!BM_WIN1!"
if "!BM_N!"=="1" goto :menu
set "BM_ANS="
set /p "BM_ANS= Number of the Windows to work on, Enter = quit: "
if not defined BM_ANS goto :end
call :is_number BM_ANS
if errorlevel 1 goto :find_windows
if not defined BM_WIN!BM_ANS! goto :find_windows
for %%I in (!BM_ANS!) do set "BM_W=!BM_WIN%%I!"
goto :menu

:no_windows
echo  No Windows was found on any drive letter.
echo  If a drive below says "Lock Status: Locked", unlock it with this command and
echo  start Rubinit BootFixer again. Type the key only in your own command prompt:
echo    manage-bde -unlock ^<drive^>: -RecoveryPassword ^<key^>
echo.
"!BM_BIN!manage-bde.exe" -status
set "BM_RC=2"
goto :end

rem ==== menu ==================================================================
:menu
echo.
echo  Windows: !BM_W!:\Windows
echo    1. Rebuild boot files and boot configuration
echo    2. Remove a stuck Safe Mode setting
echo    3. Undo a half-installed update
echo    Enter = quit
set "BM_ANS="
set /p "BM_ANS= Choose: "
if not defined BM_ANS goto :end
if "!BM_ANS!"=="1" goto :boot
if "!BM_ANS!"=="2" goto :flags
if "!BM_ANS!"=="3" goto :revert
goto :menu

rem ==== 1. boot files =========================================================
:boot
call :open_system_partition
if errorlevel 1 goto :operation_failed
set "BM_HASBCD=0"
set "BM_BADBCD=0"
if exist "!BM_BCD!" set "BM_HASBCD=1"
if "!BM_HASBCD!"=="0" goto :boot_plan
"!BM_BIN!bcdedit.exe" /store "!BM_BCD!" /enum all >nul 2>&1
if errorlevel 1 set "BM_BADBCD=1"
:boot_plan
set "BM_BOOTSECT="
if "!BM_FW!"=="UEFI" goto :boot_show
if exist "!BM_BIN!bootsect.exe" set "BM_BOOTSECT=!BM_BIN!bootsect.exe"
for %%L in (!BM_LETTERS!) do if not defined BM_BOOTSECT if exist "%%L:\boot\bootsect.exe" set "BM_BOOTSECT=%%L:\boot\bootsect.exe"
:boot_show
call :pick_backup_folder
if errorlevel 1 goto :operation_failed
echo.
echo  This would run:
if "!BM_HASBCD!"=="1" echo    copy "!BM_BCD!" to "!BM_BACKUP!\BCD"
if "!BM_BADBCD!"=="1" echo    ren "!BM_BCD!" BCD.!BM_BACKUPNAME!.bak    ^(it cannot be read^)
echo    bcdboot !BM_W!:\Windows /s !BM_S!: /f !BM_FW!
if defined BM_BOOTSECT echo    "!BM_BOOTSECT!" /nt60 !BM_S!: /mbr
if "!BM_FW!"=="BIOS" if not defined BM_BOOTSECT echo    ^(bootsect.exe was not found, so the boot code in the MBR stays as it is^)
echo  Custom settings on the old Windows boot entry are not kept.
call :approve
if errorlevel 1 goto :operation_done
call :attach_log
if "!BM_HASBCD!"=="0" goto :boot_run
call :backup_bcd
if errorlevel 1 goto :operation_failed
if "!BM_BADBCD!"=="0" goto :boot_run
"!BM_BIN!attrib.exe" -h -s -r "!BM_BCD!"
ren "!BM_BCD!" "BCD.!BM_BACKUPNAME!.bak"
if exist "!BM_BCD!" goto :rename_failed
:boot_run
call :log "RUN bcdboot !BM_W!:\Windows /s !BM_S!: /f !BM_FW!"
"!BM_BIN!bcdboot.exe" !BM_W!:\Windows /s !BM_S!: /f !BM_FW!
set "BM_T=!errorlevel!"
call :log "EXIT bcdboot !BM_T!"
if not "!BM_T!"=="0" goto :bcdboot_failed
if not defined BM_BOOTSECT goto :boot_verify
call :log "RUN !BM_BOOTSECT! /nt60 !BM_S!: /mbr"
"!BM_BOOTSECT!" /nt60 !BM_S!: /mbr
set "BM_T=!errorlevel!"
call :log "EXIT bootsect !BM_T!"
if not "!BM_T!"=="0" goto :bootsect_failed
:boot_verify
echo.
echo  The new default boot entry. "device" and "osdevice" should say partition=!BM_W!:
"!BM_BIN!bcdedit.exe" /store "!BM_BCD!" /enum {default}
set "BM_T=!errorlevel!"
call :log "EXIT bcdedit enum default !BM_T!"
if not "!BM_T!"=="0" goto :verify_failed
echo.
echo  DONE: the boot files were rebuilt.
call :log "DONE boot files rebuilt"
if "!BM_HASBCD!"=="1" echo  The old boot configuration is in !BM_BACKUP!
if "!BM_FW!"=="UEFI" echo  If the PC still skips this disk, choose it in the firmware boot menu: bcdboot /s
if "!BM_FW!"=="UEFI" echo  does not add a "Windows Boot Manager" entry to the firmware.
goto :operation_done

:rename_failed
echo  FAILED: the unreadable BCD could not be renamed. bcdboot was not run.
call :log "FAILED unreadable BCD could not be renamed"
goto :operation_failed
:bcdboot_failed
echo  FAILED: bcdboot reported an error. Backup, if there was one: !BM_BACKUP!
call :log "FAILED bcdboot failed"
if "!BM_BADBCD!"=="1" if not exist "!BM_BCD!" ren "!BM_BCD!.!BM_BACKUPNAME!.bak" BCD
goto :operation_failed
:bootsect_failed
echo  FAILED: the boot files were rebuilt, but bootsect reported an error.
call :log "FAILED bootsect failed"
goto :operation_failed
:verify_failed
echo  FAILED: the new boot configuration has no readable default entry.
call :log "FAILED new BCD has no readable default entry"
goto :operation_failed

rem ==== 2. Safe Mode flags ====================================================
:flags
call :open_system_partition
if errorlevel 1 goto :operation_failed
if not exist "!BM_BCD!" goto :flags_nobcd
"!BM_BIN!bcdedit.exe" /store "!BM_BCD!" /enum {default} >"!BM_OUT!" 2>&1
if errorlevel 1 goto :flags_nobcd
type "!BM_OUT!"
set "BM_SAFE="
set "BM_ALT="
for /f "usebackq tokens=1" %%a in ("!BM_OUT!") do (
    if /i "%%a"=="safeboot" set "BM_SAFE=1"
    if /i "%%a"=="safebootalternateshell" set "BM_ALT=1"
)
if defined BM_SAFE goto :flags_show
if defined BM_ALT goto :flags_show
echo  No Safe Mode setting is on the default entry. Nothing to change.
goto :operation_done
:flags_show
call :pick_backup_folder
if errorlevel 1 goto :operation_failed
echo.
echo  This would run:
echo    copy "!BM_BCD!" to "!BM_BACKUP!\BCD"
if defined BM_SAFE echo    bcdedit /store "!BM_BCD!" /deletevalue {default} safeboot
if defined BM_ALT echo    bcdedit /store "!BM_BCD!" /deletevalue {default} safebootalternateshell
call :approve
if errorlevel 1 goto :operation_done
call :attach_log
call :backup_bcd
if errorlevel 1 goto :operation_failed
set "BM_BAD="
if defined BM_SAFE (
    call :log "RUN bcdedit /store !BM_BCD! /deletevalue {default} safeboot"
    "!BM_BIN!bcdedit.exe" /store "!BM_BCD!" /deletevalue {default} safeboot
    if errorlevel 1 set "BM_BAD=1"
)
if defined BM_ALT (
    call :log "RUN bcdedit /store !BM_BCD! /deletevalue {default} safebootalternateshell"
    "!BM_BIN!bcdedit.exe" /store "!BM_BCD!" /deletevalue {default} safebootalternateshell
    if errorlevel 1 set "BM_BAD=1"
)
if defined BM_BAD goto :flags_failed
echo  DONE: the Safe Mode setting was removed. Backup: !BM_BACKUP!
call :log "DONE safe mode setting removed"
goto :operation_done
:flags_failed
echo  FAILED: bcdedit reported an error. Backup: !BM_BACKUP!
call :log "FAILED bcdedit deletevalue failed"
goto :operation_failed
:flags_nobcd
echo  The boot configuration is missing or has no readable default entry.
echo  Use menu item 1 first.
goto :operation_failed

rem ==== 3. half-installed update ==============================================
:revert
if exist "!BM_W!:\Windows\WinSxS\pending.xml" goto :revert_show
echo  There is no !BM_W!:\Windows\WinSxS\pending.xml, so no half-installed update was found.
goto :operation_done
:revert_show
call :pick_backup_folder
if errorlevel 1 goto :operation_failed
set "BM_SCRATCH=!BM_W!:\BootFix\scratch"
echo.
echo  This would run:
echo    copy pending.xml to "!BM_BACKUP!"
echo    dism /Image:!BM_W!:\ /Cleanup-Image /RevertPendingActions /ScratchDir:!BM_SCRATCH!
echo  The update is undone at the next start of Windows, which can take long.
call :approve
if errorlevel 1 goto :operation_done
mkdir "!BM_BACKUP!" >nul 2>&1
call :attach_log
mkdir "!BM_SCRATCH!" >nul 2>&1
copy /b /y "!BM_W!:\Windows\WinSxS\pending.xml" "!BM_BACKUP!\pending.xml" >nul
if errorlevel 1 goto :revert_nobackup
call :log "RUN dism /Image:!BM_W!:\ /Cleanup-Image /RevertPendingActions /ScratchDir:!BM_SCRATCH!"
"!BM_BIN!dism.exe" /Image:!BM_W!:\ /Cleanup-Image /RevertPendingActions /ScratchDir:!BM_SCRATCH!
set "BM_T=!errorlevel!"
call :log "EXIT dism !BM_T!"
if not "!BM_T!"=="0" goto :revert_failed
echo  DONE: DISM accepted the request. Restart the PC and give it time.
call :log "DONE DISM revert accepted"
goto :operation_done
:revert_nobackup
echo  FAILED: pending.xml could not be copied, so nothing was changed.
call :log "FAILED pending.xml backup failed"
goto :operation_failed
:revert_failed
echo  FAILED: DISM reported an error. Its log is !SystemRoot!\Logs\DISM\dism.log
call :log "FAILED dism revert failed"
goto :operation_failed

rem ==== common ends: the temporary letter always goes =========================
:operation_failed
set "BM_RC=2"
echo  Log: !BM_LOG!
call :close_system_partition
goto :menu
:operation_done
call :close_system_partition
goto :menu

:end
call :close_system_partition
call :log "=== BootFix-Minimal finished exit=!BM_RC! ==="
if exist "!BM_IN!" del "!BM_IN!" >nul 2>&1
if exist "!BM_OUT!" del "!BM_OUT!" >nul 2>&1
echo.
if exist "!BM_LOG!" echo  Log: !BM_LOG!
echo  Finished. To restart from the recovery prompt: wpeutil reboot
exit /b !BM_RC!

rem ============================================================================
rem  Subroutines
rem ============================================================================

:log
if not defined BM_LOG exit /b 0
>>"!BM_LOG!" echo %date% %time%  %~1 2>nul
exit /b 0

:attach_log
mkdir "!BM_BACKUP!" >nul 2>&1
set "BM_NEWLOG=!BM_BACKUP!\bootfix-minimal.log"
if exist "!BM_LOG!" copy /b /y "!BM_LOG!" "!BM_NEWLOG!" >nul 2>&1
if exist "!BM_NEWLOG!" (
    if /i not "!BM_LOG!"=="!BM_NEWLOG!" del "!BM_LOG!" >nul 2>&1
    set "BM_LOG=!BM_NEWLOG!"
)
call :log "Backup folder attached: !BM_BACKUP!"
exit /b 0

:is_number
rem %1 = variable name. errorlevel 0 when it holds digits only.
set "BM_T=!%~1!"
if not defined BM_T exit /b 1
for /f "delims=0123456789" %%Z in ("!BM_T!") do exit /b 1
exit /b 0

:approve
set "BM_ANS="
echo.
set /p "BM_ANS= Type REPAIR to run it, or press Enter to cancel: "
if not defined BM_ANS goto :approve_no
if "!BM_ANS!"=="REPAIR" exit /b 0
:approve_no
echo  Not approved. Nothing was changed.
exit /b 1

:pick_backup_folder
set "BM_BACKUP="
for /l %%I in (1,1,999) do if not defined BM_BACKUP if not exist "!BM_W!:\BootFix\backup-%%I" (
    set "BM_BACKUP=!BM_W!:\BootFix\backup-%%I"
    set "BM_BACKUPNAME=bootfix-%%I"
)
if defined BM_BACKUP exit /b 0
echo  No free backup folder name in !BM_W!:\BootFix.
exit /b 1

:backup_bcd
rem copy cannot see hidden system files, so the attributes go off and on again.
mkdir "!BM_BACKUP!" >nul 2>&1
"!BM_BIN!attrib.exe" -h -s -r "!BM_BCD!"
copy /b /y "!BM_BCD!" "!BM_BACKUP!\BCD" >nul
set "BM_T=!errorlevel!"
"!BM_BIN!attrib.exe" +h +s "!BM_BCD!"
if not "!BM_T!"=="0" goto :backup_failed
if not exist "!BM_BACKUP!\BCD" goto :backup_failed
echo  Backup made: !BM_BACKUP!\BCD
exit /b 0
:backup_failed
echo  FAILED: the boot configuration could not be backed up, so nothing was changed.
exit /b 1

:read_firmware
rem 0x1 = BIOS, 0x2 = UEFI. Set by the recovery environment itself.
set "BM_FW="
"!BM_BIN!reg.exe" query "HKLM\SYSTEM\CurrentControlSet\Control" /v PEFirmwareType >"!BM_OUT!" 2>nul
for /f "usebackq tokens=1-3" %%a in ("!BM_OUT!") do (
    if "%%a"=="PEFirmwareType" if "%%c"=="0x1" set "BM_FW=BIOS"
    if "%%a"=="PEFirmwareType" if "%%c"=="0x2" set "BM_FW=UEFI"
)
exit /b 0

:open_system_partition
rem Finds the EFI or active partition on the disk of !BM_W!: and gives it a
rem letter if it has none. Sets BM_FW, BM_S and BM_BCD.
set "BM_S="
set "BM_TEMPLETTER="
set "BM_DISK="
set "BM_STYLE="
set "BM_SEL1="
set "BM_SEL2="
set "BM_HAVE="
call :read_firmware
if defined BM_FW goto :osp_disk
"!BM_BIN!wpeutil.exe" UpdateBootInfo >nul 2>&1
call :read_firmware
if defined BM_FW goto :osp_disk
echo  It is not known whether this PC started in UEFI or BIOS mode. Stopping.
exit /b 1

:osp_disk
echo  Reading the disk layout. This expects English diskpart text.
>"!BM_IN!" echo select volume !BM_W!
>>"!BM_IN!" echo list disk
>>"!BM_IN!" echo detail disk
rem BM_WHY is set before each test: in a .cmd file, set clears errorlevel.
set "BM_WHY=diskpart exit non-zero for the disk query"
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >"!BM_OUT!" 2>&1
if errorlevel 1 goto :osp_log
set "BM_ID="
rem "* Disk 0  Online ..." marks the selected disk. The first star is that line.
for /f "usebackq tokens=1-3" %%a in ("!BM_OUT!") do if "%%a"=="*" if "%%b"=="Disk" if not defined BM_DISK set "BM_DISK=%%c"
rem "Disk ID: {GUID}" is a GPT disk, "Disk ID: 1A2B3C4D" an MBR disk.
for /f "usebackq tokens=1* delims=:" %%a in ("!BM_OUT!") do if "%%a"=="Disk ID" set "BM_ID=%%b"
set "BM_WHY=disk number not read"
call :is_number BM_DISK
if errorlevel 1 goto :osp_log
set "BM_WHY=Disk ID not read"
if not defined BM_ID goto :osp_log
set "BM_ID=!BM_ID: =!"
set "BM_STYLE=MBR"
if "!BM_ID:~0,1!"=="{" set "BM_STYLE=GPT"
if "!BM_FW!!BM_STYLE!"=="UEFIMBR" goto :osp_mismatch
if "!BM_FW!!BM_STYLE!"=="BIOSGPT" goto :osp_mismatch

>"!BM_IN!" echo select disk !BM_DISK!
>>"!BM_IN!" echo list partition
set "BM_WHY=partition list failed"
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >"!BM_OUT!" 2>&1
if errorlevel 1 goto :osp_log
set "BM_PLIST="
for /f "usebackq tokens=1-3" %%a in ("!BM_OUT!") do (
    if "%%a"=="Partition" if not "%%b"=="###" set "BM_PLIST=!BM_PLIST! %%b"
    if "%%a"=="*" if "%%b"=="Partition" set "BM_PLIST=!BM_PLIST! %%c"
)
set "BM_MATCHES=0"
for %%P in (!BM_PLIST!) do call :check_partition %%P
if "!BM_MATCHES!"=="1" goto :osp_letter
echo  Found !BM_MATCHES! possible system partitions on disk !BM_DISK!, expected 1.
set "BM_WHY=!BM_MATCHES! matches for a system partition on disk !BM_DISK!, expected 1"

:osp_log
rem Keep why the automatic search gave up, with the last diskpart output.
call :log "FALLBACK to the manual list: !BM_WHY!"
if exist "!BM_OUT!" type "!BM_OUT!" >>"!BM_LOG!" 2>nul

:osp_manual
echo.
echo  The system partition could not be found automatically. Pick it from this list:
echo  on the SAME disk as !BM_W!:, usually 100 to 500 MB, FAT32 on UEFI PCs, NTFS on
echo  BIOS PCs. Press Enter if you are not sure.
>"!BM_IN!" echo list volume
"!BM_BIN!diskpart.exe" /s "!BM_IN!"
set "BM_ANS="
set /p "BM_ANS= Volume number of the system partition: "
call :is_number BM_ANS
if errorlevel 1 goto :osp_none
set "BM_SEL1=select volume !BM_ANS!"
set "BM_SEL2=detail volume"
rem The same guard as the automatic search, for the disk the operator picked.
>"!BM_IN!" echo select volume !BM_ANS!
>>"!BM_IN!" echo detail disk
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >"!BM_OUT!" 2>&1
call :read_disk_style
call :log "Manual pick: volume !BM_ANS!, disk style [!BM_STYLE!], firmware !BM_FW!"
if "!BM_FW!!BM_STYLE!"=="UEFIMBR" goto :osp_mismatch
if "!BM_FW!!BM_STYLE!"=="BIOSGPT" goto :osp_mismatch
if not defined BM_STYLE echo  NOTE: it could not be checked that this disk matches !BM_FW! mode ^(GPT for UEFI, MBR for BIOS^).
>"!BM_IN!" echo select volume !BM_ANS!
>>"!BM_IN!" echo list volume
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >"!BM_OUT!" 2>&1
if errorlevel 1 goto :osp_none
call :read_star_letter
set "BM_HAVE=!BM_STAR!"

:osp_letter
if defined BM_HAVE set "BM_S=!BM_HAVE!"
if defined BM_S goto :osp_ready
for %%L in (S R Q P O N) do if not defined BM_S if not exist "%%L:\" call :assign_letter %%L
if defined BM_S goto :osp_ready
echo  FAILED: the system partition did not get a drive letter.
exit /b 1

:osp_ready
set "BM_BCD=!BM_S!:\EFI\Microsoft\Boot\BCD"
if "!BM_FW!"=="BIOS" set "BM_BCD=!BM_S!:\Boot\BCD"
echo  System partition: !BM_S!:   Firmware: !BM_FW!   Disk: !BM_DISK! !BM_STYLE!
exit /b 0

:osp_mismatch
echo.
echo  The PC was started in !BM_FW! mode but the Windows disk is !BM_STYLE!. A repair now
echo  would write the wrong kind of boot files. Restart the recovery stick and pick
echo  its other entry in the boot menu: UEFI for a GPT disk, legacy/BIOS for MBR.
exit /b 1

:osp_none
echo  No system partition was chosen. Nothing was changed.
exit /b 1

:check_partition
rem %1 = partition number on disk BM_DISK. GPT: the EFI type. MBR: active.
>"!BM_IN!" echo select disk !BM_DISK!
>>"!BM_IN!" echo select partition %1
>>"!BM_IN!" echo detail partition
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >"!BM_OUT!" 2>&1
if errorlevel 1 goto :check_partition_failed
set "BM_ISSYS="
for /f "usebackq tokens=1* delims=:" %%a in ("!BM_OUT!") do (
    set "BM_K=%%a"
    set "BM_V=%%b"
    if defined BM_V (
        set "BM_K=!BM_K: =!"
        set "BM_V=!BM_V: =!"
        set "BM_V=!BM_V:{=!"
        set "BM_V=!BM_V:}=!"
        if "!BM_STYLE!"=="GPT" if "!BM_K!"=="Type" if /i "!BM_V!"=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b" set "BM_ISSYS=1"
        if "!BM_STYLE!"=="MBR" if "!BM_K!"=="Active" if "!BM_V!"=="Yes" set "BM_ISSYS=1"
    )
)
if not defined BM_ISSYS exit /b 0
set /a "BM_MATCHES+=1" >nul
set "BM_SEL1=select disk !BM_DISK!"
set "BM_SEL2=select partition %1"
call :read_star_letter
set "BM_HAVE=!BM_STAR!"
exit /b 0
:check_partition_failed
call :log "diskpart exit non-zero for partition %1 on disk !BM_DISK!"
if exist "!BM_OUT!" type "!BM_OUT!" >>"!BM_LOG!" 2>nul
exit /b 0

:read_disk_style
rem GPT or MBR from the last "detail disk" output, by the shape of the disk ID and not by
rem its translated label: "<label>: {GUID}" is GPT, "<label>: 1A2B3C4D" is MBR. A GUID
rem anywhere wins, so a computer name of eight hex digits cannot pass for an MBR disk.
set "BM_STYLE="
set "BM_PASS=GPT"
for /f "usebackq tokens=1* delims=:" %%a in ("!BM_OUT!") do (
    set "BM_V=%%b"
    if defined BM_V if not defined BM_STYLE call :style_of
)
if defined BM_STYLE exit /b 0
set "BM_PASS=MBR"
for /f "usebackq tokens=1* delims=:" %%a in ("!BM_OUT!") do (
    set "BM_V=%%b"
    if defined BM_V if not defined BM_STYLE call :style_of
)
exit /b 0

:style_of
set "BM_V=!BM_V: =!"
if not defined BM_V exit /b 0
if "!BM_PASS!"=="MBR" goto :style_mbr
if "!BM_V:~0,1!"=="{" if "!BM_V:~37,1!"=="}" if "!BM_V:~38,1!"=="" set "BM_STYLE=GPT"
exit /b 0
:style_mbr
if "!BM_V:~7,1!"=="" exit /b 0
if not "!BM_V:~8,1!"=="" exit /b 0
for /f "delims=0123456789ABCDEFabcdef" %%Z in ("!BM_V!") do exit /b 0
set "BM_STYLE=MBR"
exit /b 0

:read_star_letter
rem The drive letter in the "* Volume 2     S   Label" line: always column 15.
set "BM_STAR="
for /f "usebackq delims=" %%L in ("!BM_OUT!") do (
    set "BM_LINE=%%L"
    if "!BM_LINE:~0,8!"=="* Volume" set "BM_STAR=!BM_LINE:~15,1!"
)
if "!BM_STAR!"==" " set "BM_STAR="
exit /b 0

:assign_letter
>"!BM_IN!" echo !BM_SEL1!
>>"!BM_IN!" echo !BM_SEL2!
>>"!BM_IN!" echo assign letter=%1
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >"!BM_OUT!" 2>&1
if errorlevel 1 exit /b 0
set "BM_TEMPLETTER=%1"
if exist "%1:\" set "BM_S=%1"
if defined BM_S exit /b 0
call :close_system_partition
exit /b 0

:close_system_partition
if not defined BM_TEMPLETTER exit /b 0
>"!BM_IN!" echo !BM_SEL1!
>>"!BM_IN!" echo !BM_SEL2!
>>"!BM_IN!" echo remove letter=!BM_TEMPLETTER!
"!BM_BIN!diskpart.exe" /s "!BM_IN!" >nul 2>&1
if errorlevel 1 echo  WARNING: temporary letter !BM_TEMPLETTER!: is still there. It is gone after a restart.
set "BM_TEMPLETTER="
set "BM_S="
exit /b 0
