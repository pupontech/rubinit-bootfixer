<#
  Test-Core.ps1 - engine tests against tests\stubs\Tool.ps1. No Windows program that could change
  anything is started; drive letters W: and S: are folders in %TEMP%. Needs no admin rights.
      powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Core.ps1
  Exit 0 = all checks passed.
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$engine = Join-Path $repo 'engine'
$script:Pass = 0; $script:Fail = @()
function Check { param([bool]$Ok, [string]$What) if ($Ok) { $script:Pass++; Write-Host ('  [pass] ' + $What) -ForegroundColor Green } else { $script:Fail += $What; Write-Host ('  [FAIL] ' + $What) -ForegroundColor Red } }
$work = Join-Path $env:TEMP ('bootfix test (1) ' + [guid]::NewGuid().ToString('N').Substring(0, 8))
Import-Module (Join-Path $repo 'gui\Gui.Core.psm1') -Force
$ESP = 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b'; $DATA = 'ebd0a0a2-b9e5-4433-87c0-68b6b72699c7'
$WIN = '{11111111-1111-1111-1111-111111111111}'; $RE = '{22222222-2222-2222-2222-222222222222}'
$n = 0

function Get-BcdText {
    param([string]$Default = $WIN, [string]$Device = 'partition=W:', [string]$Path = '\Windows\system32\winload.efi', [string[]]$Extra = @(), [switch]$German)
    $t = @('', $(if ($German) { 'Windows-Start-Manager' } else { 'Windows Boot Manager' }), '--------------------', ($(if ($German) { 'Bezeichner' } else { 'identifier' }) + '              {9dea862c-5cdd-4e70-acc1-f32b344d4795}'),
        'device                  partition=\Device\HarddiskVolume1', 'path                    \EFI\Microsoft\Boot\bootmgfw.efi', ('default                 ' + $Default), ('displayorder            ' + $WIN), ('                        ' + $RE), 'timeout                 30', '',
        $(if ($German) { 'Windows-Startladeprogramm' } else { 'Windows Boot Loader' }), '-------------------', ($(if ($German) { 'Bezeichner' } else { 'identifier' }) + '              ' + $WIN), ('device                  ' + $Device), ('path                    ' + $Path), 'description             Windows 11', ('osdevice                ' + $Device), 'systemroot              \Windows')
    $t += $Extra
    $t += @('', 'Windows Boot Loader', '-------------------', ('identifier              ' + $RE), 'device                  ramdisk=[\Device\HarddiskVolume4]\Recovery\WindowsRE\Winre.wim,{33333333-3333-3333-3333-333333333333}', 'path                    \windows\system32\winload.efi', 'description             Windows Recovery Environment', 'osdevice                ramdisk=[\Device\HarddiskVolume4]\Recovery\WindowsRE\Winre.wim,{33333333-3333-3333-3333-333333333333}', 'winpe                   Yes', '')
    return $t
}

function New-Scenario {
    # A healthy UEFI/GPT PC seen from the recovery environment, changed by $Change (runs with $f).
    param([scriptblock]$Change = {}, [string[]]$Bcd = (Get-BcdText), [switch]$Bios)
    $script:n++
    $dir = Join-Path $work ('s' + $script:n)
    foreach ($d in 'W\Windows\System32\config', 'W\Windows\WinSxS', 'V\Windows\System32\config', 'S\EFI\Microsoft\Boot', 'S\Boot', 'run') { $null = [IO.Directory]::CreateDirectory("$dir\$d") }
    foreach ($x in 'ntoskrnl.exe', 'hal.dll', 'winload.efi', 'winload.exe') { [IO.File]::WriteAllText("$dir\W\Windows\System32\$x", 'x') }
    foreach ($h in 'SYSTEM', 'SYSTEM.LOG1', 'SOFTWARE') { [IO.File]::WriteAllText("$dir\W\Windows\System32\config\$h", 'regf' + $h) }
    foreach ($x in 'EFI\Microsoft\Boot\BCD', 'EFI\Microsoft\Boot\bootmgfw.efi', 'Boot\BCD', 'bootmgr') { [IO.File]::WriteAllText("$dir\S\$x", 'old') }
    [IO.File]::WriteAllLines("$dir\bcd.txt", $Bcd)
    [IO.File]::WriteAllLines("$dir\bcd-good.txt", [string[]](Get-BcdText -Path $(if ($Bios) { '\Windows\system32\winload.exe' } else { '\Windows\system32\winload.efi' })))
    $f = @{
        SystemDrive = 'X'; Elevated = $true; EnvFirmware = ''; UsedLetters = @('W', 'X'); StorageModule = $null; MissingTools = @(); Fail = @(); Locked = @(); Dirty = $false; Protected = $false
        Drives = @{ W = @{ Root = "$dir\W" }; S = @{ Root = "$dir\S"; Format = $(if ($Bios) { 'NTFS' } else { 'FAT32' }); Free = 60MB }; V = @{ Root = "$dir\V" } }
        Disk = @{ Style = 'GPT'; Number = 1; Parts = @(@{ N = 1; Type = $ESP; Letter = '' }, @{ N = 2; Type = $DATA; Letter = 'W' }) }
        Reg = @{
            'HKLM\SYSTEM\CurrentControlSet\Control\MiniNT' = @{}
            'HKLM\SYSTEM\CurrentControlSet\Control' = @{ PEFirmwareType = $(if ($Bios) { '0x1' } else { '0x2' }) }
            'OFFLINE\SYSTEM\Select' = @{ Current = '0x2' }
            'OFFLINE\SYSTEM\ControlSet002\Services\stornvme' = @{ Start = '0x0' }
            'OFFLINE\SYSTEM\ControlSet002\Services\storahci' = @{ Start = '0x0' }
        }
    }
    if ($Bios) { $f.Disk = @{ Style = 'MBR'; Number = 1; Parts = @(@{ N = 1; Active = $true; Letter = '' }, @{ N = 2; Active = $false; Letter = 'W' }) } }
    . $Change
    [IO.File]::WriteAllText("$dir\fixture.json", ($f | ConvertTo-Json -Depth 8))
    Copy-Item (Join-Path $PSScriptRoot 'stubs\Tool.ps1') $dir
    $env:BOOTFIX_TOOL_STUB = $dir
    return $dir
}

function Set-Online {
    # Turns $f into a running Windows on W:.
    $f.Reg.Remove('HKLM\SYSTEM\CurrentControlSet\Control\MiniNT')
    $f.SystemDrive = 'W'; $f.UsedLetters = @('W'); $f.EnvFirmware = 'UEFI'
    $f.Reg['HKLM\SYSTEM\Select'] = @{ Current = '0x1' }
    $f.Reg['HKLM\SYSTEM\ControlSet001\Services\stornvme'] = @{ Start = '0x0' }
}

function Invoke-Step {
    # Runs a real step script as the front ends do: child process, redirected, typed answers.
    param([string]$Script, [string]$Dir, [string[]]$More = @(), [string[]]$Answers = @(), [switch]$NoRunDir)
    $a = @(); if (-not $NoRunDir) { $a = @('-RunDir', "$Dir\run") }
    $child = Start-GuiChild -ScriptPath (Join-Path $engine $Script) -ArgumentList ($a + $More)
    $text = @(); $q = 0; $end = (Get-Date).AddSeconds(60)
    try {
        while ((Get-Date) -lt $end) {
            $u = Update-GuiChild $child
            $text += @($u.Lines)
            if ($u.Exited) { break }
            if ($child.Tail -match '(cancel|cancel\)):$') { Send-GuiAnswer $child $(if ($q -lt $Answers.Count) { $Answers[$q] } else { '' }); $q++ }
            Start-Sleep -Milliseconds 50
        }
        if (-not $child.Finished) { Stop-GuiChild $child; throw ('step did not end: ' + $Script) }
    } finally { $child.Process.Dispose() }
    $ids = @(); $jf = "$Dir\run\findings.json"
    if ($Script -eq 'Step-Diagnose.ps1' -and (Test-Path $jf)) { $ids = @(([IO.File]::ReadAllText($jf) | ConvertFrom-Json).Findings | ForEach-Object { $_.Id }) }
    return [pscustomobject]@{ Code = $u.ExitCode; Text = ($text -join "`n"); Asked = $q; Calls = @(Get-Content "$Dir\calls.log"); Ids = $ids }
}
$changing = '^(bcdboot|bootsect|dism|sfc|chkdsk)|^bcdedit.*(/deletevalue|/default|/set|/import)|^reg (add|delete)'
function Get-Changing { param($Calls) return @($Calls | Where-Object { $_ -match $changing }) }
function Test-LetterBalance { param($Calls) return (@($Calls | Where-Object { $_ -match 'assign letter=S' }).Count -eq 1 -and @($Calls | Where-Object { $_ -match 'remove letter=S' }).Count -eq 1 -and @($Calls | Where-Object { $_ -match 'letter=' })[-1] -match 'remove') }

$saved = Set-GuiConsoleEncoding
try {
    Write-Host 'Source rules'
    foreach ($file in (Get-ChildItem $repo -Recurse -File -Include *.ps1, *.psm1, *.cmd, *.json, *.xaml, *.md)) {
        $rel = $file.FullName.Substring($repo.Length + 1)
        $b = [IO.File]::ReadAllBytes($file.FullName)
        Check (@($b | Where-Object { $_ -gt 127 }).Count -eq 0) ($rel + ' is ASCII')
        if ($file.Extension -in '.ps1', '.psm1') { $e = $null; $t = $null; $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$t, [ref]$e); Check (@($e).Count -eq 0) ($rel + ' parses') }
        if ($file.Extension -eq '.cmd') {
            $s = [Text.Encoding]::ASCII.GetString($b)
            Check (($s -replace "`r`n", '') -notmatch "[`r`n]") ($rel + ' has CRLF line ends')
            $lines = @($s -split "`r`n" | Where-Object { $_ -notmatch '^\s*rem\b' })
            Check (@($lines | Where-Object { $_ -match '(?i)\b(timeout|choice|powershell_ise|find|findstr|where|robocopy)(\.exe)?\s+[/"]|\bnet\s+session' }).Count -eq 0) ($rel + ' uses no program that recovery may lack')
            $depth = 0; $bad = @(); $labels = @($lines | Where-Object { $_ -match '^:(\w+)' } | ForEach-Object { $_.Trim().Substring(1) }); $missing = @()
            foreach ($l in $lines) {
                if ($l -match '^\s*\)') { $depth-- }
                if ($depth -gt 0 -and $l -match '\bgoto\b') { $bad += $l }
                if ($l -match '\($') { $depth++ }
                foreach ($m in [regex]::Matches($l, '(?i)(?:goto |call ):(\w+)')) { if ($labels -notcontains $m.Groups[1].Value) { $missing += $m.Groups[1].Value } }
            }
            Check ($bad.Count -eq 0 -and $depth -eq 0) ($rel + ' has no goto inside a block, blocks balance')
            Check ($missing.Count -eq 0) ($rel + ' jumps only to labels that exist')
        }
    }
    $core = [IO.File]::ReadAllText("$engine\BootFix.Core.psm1")
    Check (([regex]::Matches($core, 'Process\]::Start')).Count -eq 1) 'Core starts programs in one place'
    Check ($core -notmatch '(?i)forceunsigned|takeown|icacls|format fs|clean all|mountvol.*/S\b') 'Core has none of the forbidden commands'

    Write-Host 'Diagnose'
    $d = New-Scenario; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0 -and $r.Ids -contains 'SYSTEM_PARTITION_OK') ('healthy UEFI/GPT, ESP without letter, diskpart path: exit 0 (' + ($r.Ids -join ',') + ')')
    Check (Test-LetterBalance $r.Calls) 'the temporary letter is assigned and removed'
    Check (@($r.Calls -match '^diskpart select disk 1; select partition 1; assign letter=S$').Count -eq 1) 'the letter goes to partition 1 of the Windows disk'
    Check (@(Get-Changing $r.Calls).Count -eq 0) 'diagnose calls nothing that changes the PC'
    Check (@($r.Calls -match '^reg load').Count -eq 2 -and @($r.Calls -match '^reg unload').Count -eq 2) 'every loaded hive is unloaded'
    Check (@($r.Calls | Where-Object { $_ -match '^reg load' -and $_ -notmatch 'hive-copy' }).Count -eq 0 -and -not (Test-Path "$d\run\hive-copy-SYSTEM")) 'only hive copies are loaded, and they are deleted'
    Check ((Test-Path "$d\run\report.txt") -and (Test-Path "$d\run\diagnose.log") -and (Test-Path "$d\run\diagnose.json")) 'report, log and result are written'

    $d = New-Scenario -Bios -Bcd (Get-BcdText -Path '\Windows\system32\winload.exe'); $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0) ('healthy BIOS/MBR: exit 0 (' + ($r.Ids -join ',') + ')')
    $d = New-Scenario { $f.StorageModule = @{ DiskNumber = 1; Style = 'GPT'; Partitions = @(@{ Number = 1; Type = "{$ESP}"; Active = $false; Letter = '' }, @{ Number = 2; Type = "{$DATA}"; Active = $false; Letter = 'W' }) } }
    $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0 -and @($r.Calls -match 'detail').Count -eq 0) 'with the Storage module diskpart is not asked for the layout'
    $d = New-Scenario { $f.Disk.Parts[0].Letter = 'S'; $f.UsedLetters += 'S' }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0 -and @($r.Calls -match 'letter=').Count -eq 0) 'an ESP that already has a letter keeps it'
    $d = New-Scenario { Set-Online }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0 -and @($r.Calls -match '^reg load').Count -eq 0 -and @($r.Calls -match '^bcdedit /enum all /v$').Count -eq 1) 'running Windows: live registry and live system store'
    $d = New-Scenario { Set-Online; Remove-Item "$dir\W\Windows\System32\config\*" }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0) 'running Windows: registry files that cannot be seen are not called damaged'
    $d = New-Scenario -Bcd (Get-BcdText -German); $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0) 'translated bcdedit headings are understood'

    $cases = @(
        @{ T = 'GPT disk, PE in BIOS mode'; I = 'FIRMWARE_DISK_MISMATCH'; C = { $f.Reg['HKLM\SYSTEM\CurrentControlSet\Control'] = @{ PEFirmwareType = '0x1' } } }
        @{ T = 'firmware type not known'; I = 'FIRMWARE_UNKNOWN'; C = { $f.Reg['HKLM\SYSTEM\CurrentControlSet\Control'] = @{} } }
        @{ T = 'no ESP on the disk'; I = 'SYSTEM_PARTITION_MISSING'; C = { $f.Disk.Parts[0].Type = $DATA } }
        @{ T = 'two ESPs on the disk'; I = 'SYSTEM_PARTITION_AMBIGUOUS'; C = { $f.Disk.Parts[1].Type = $ESP } }
        @{ T = 'diskpart fails'; I = 'LAYOUT_UNKNOWN'; C = { $f.Fail = @('diskpart select volume*') } }
        @{ T = 'ESP is RAW'; I = 'SYSTEM_PARTITION_BAD_FILESYSTEM'; C = { $f.Drives.S.Format = 'RAW' } }
        @{ T = 'BCD missing'; I = 'BCD_MISSING'; C = { Remove-Item "$dir\S\EFI\Microsoft\Boot\BCD" } }
        @{ T = 'BCD unreadable'; I = 'BCD_UNREADABLE'; C = { Remove-Item "$dir\bcd.txt" } }
        @{ T = 'boot manager missing'; I = 'BOOTMGR_MISSING'; C = { Remove-Item "$dir\S\EFI\Microsoft\Boot\bootmgfw.efi" } }
        @{ T = 'default is WinRE'; I = 'BCD_DEFAULT_IS_WINRE'; B = (Get-BcdText -Default $RE) }
        @{ T = 'safeboot'; I = 'BCD_SAFEBOOT'; B = (Get-BcdText -Extra 'safeboot                Minimal') }
        @{ T = 'device unknown'; I = 'BCD_DEFAULT_DEVICE_UNRESOLVED'; B = (Get-BcdText -Device 'unknown') }
        @{ T = 'loader file missing'; I = 'BCD_DEFAULT_FILE_MISSING'; C = { Remove-Item "$dir\W\Windows\System32\winload.efi" } }
        @{ T = 'BIOS loader on UEFI'; I = 'BCD_DEFAULT_WRONG_LOADER'; B = (Get-BcdText -Path '\Windows\system32\winload.exe') }
        @{ T = 'ntoskrnl.exe empty'; I = 'FILE_MISSING'; C = { [IO.File]::WriteAllText("$dir\W\Windows\System32\ntoskrnl.exe", '') } }
        @{ T = 'SYSTEM hive is not a hive'; I = 'HIVE_DAMAGED'; C = { [IO.File]::WriteAllText("$dir\W\Windows\System32\config\SYSTEM", 'zzzz') } }
        @{ T = 'pending.xml'; I = 'SERVICING_PENDING'; C = { [IO.File]::WriteAllText("$dir\W\Windows\WinSxS\pending.xml", 'x') } }
        @{ T = 'storahci not boot start'; I = 'STORAGE_NOT_BOOT_START'; C = { $f.Reg['OFFLINE\SYSTEM\ControlSet002\Services\storahci'] = @{ Start = '0x3' } } }
        @{ T = 'volume dirty'; I = 'VOLUME_DIRTY'; C = { $f.Dirty = $true } }
        @{ T = 'boot log, last startup only'; I = 'BOOTLOG_STORAGE_DRIVER'; C = { [IO.File]::WriteAllText("$dir\W\Windows\ntbtlog.txt", "Microsoft (R) Windows (R)`r`nDid not load driver \SystemRoot\old.sys`r`n 12 22 2026`r`nLoaded driver \SystemRoot\a.sys`r`nDid not load driver \SystemRoot\System32\drivers\stornvme.sys`r`n", [Text.Encoding]::Unicode) } }
    )
    foreach ($c in $cases) {
        $d = New-Scenario -Change $(if ($c.ContainsKey('C')) { $c.C } else { {} }) -Bcd $(if ($c.ContainsKey('B')) { $c.B } else { Get-BcdText })
        $r = Invoke-Step Step-Diagnose.ps1 $d
        Check ($r.Code -eq 10 -and $r.Ids -contains $c.I) ($c.T + ' -> ' + $c.I + $(if ($r.Ids -notcontains $c.I) { ' :: exit ' + $r.Code + ' ' + ($r.Ids -join ',') + $r.Text } else { '' }))
    }
    $d = New-Scenario { $f.Reg['OFFLINE\SYSTEM\ControlSet002\Services\storahci\StartOverride'] = @{ '0' = '0x3' } }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 0 -and $r.Ids -contains 'STORAGE_STARTOVERRIDE') 'StartOverride alone is information, not a problem'
    $d = New-Scenario { $f.Fail = @('diskpart*assign letter*') }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Ids -contains 'SYSTEM_PARTITION_UNREADABLE' -and (Test-LetterBalance $r.Calls)) 'a failed assign is still followed by a remove'
    $d = New-Scenario { $f.Elevated = $false; $f.Fail = @('bcdedit*') }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 10 -and $r.Text -match 'could not be done' -and $r.Ids -contains 'BOOT_NOT_CHECKED' -and $r.Ids -notcontains 'BCD_UNREADABLE') 'without admin rights the BCD is "not checked", never "unreadable"'

    Write-Host 'Choosing the Windows'
    $two = { $f.UsedLetters = @('W', 'V', 'X'); [IO.File]::WriteAllText("$dir\V\Windows\System32\config\SYSTEM", 'regf') }
    $d = New-Scenario $two; $r = Invoke-Step Step-Diagnose.ps1 $d -Answers '1'
    Check ($r.Asked -eq 1 -and $r.Text -match 'TARGET: W') 'two installs: the operator picks one'
    foreach ($a in '0', '', '7', 'W') {
        $d = New-Scenario $two; $r = Invoke-Step Step-Diagnose.ps1 $d -Answers $a
        Check ($r.Code -eq 3 -and $r.Text -notmatch 'TARGET:') ('two installs, answer "' + $a + '": cancelled')
    }
    $d = New-Scenario $two; $r = Invoke-Step Step-RebuildBoot.ps1 $d
    Check ($r.Code -eq 2 -and @(Get-Changing $r.Calls).Count -eq 0) 'a repair step does not guess between two installs'
    $d = New-Scenario { $f.UsedLetters = @('D', 'X'); $f.Drives.Remove('W'); $f.Locked = @('D') }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 10 -and $r.Ids -contains 'NO_WINDOWS' -and $r.Ids -contains 'BITLOCKER_LOCKED' -and $r.Text -match 'manage-bde -unlock D: -RecoveryPassword <key>') 'locked drive and no Windows: says how to unlock it'
    $d = New-Scenario { $f.UsedLetters = @('D', 'X'); $f.Drives.Remove('W'); $f.Drives['D'] = @{ Root = "$dir\V"; Ready = $true; Format = '' }; $f.Locked = @('D') }; $r = Invoke-Step Step-Diagnose.ps1 $d
    Check ($r.Code -eq 10 -and $r.Ids -contains 'NO_WINDOWS' -and $r.Ids -contains 'BITLOCKER_LOCKED' -and $r.Text -match 'manage-bde -unlock D: -RecoveryPassword <key>') 'locked drive reported ready with blank format: says how to unlock it'
    $d = New-Scenario { Set-Online }; $r = Invoke-Step Step-RebuildBoot.ps1 $d -More '-Target', 'V'
    Check ($r.Code -eq 2 -and @(Get-Changing $r.Calls).Count -eq 0) 'running Windows: another drive is refused as target'
    $d = New-Scenario; $r = Invoke-Step Step-Diagnose.ps1 $d -NoRunDir
    Check ($r.Text -match 'RUNFOLDER: (W:\\BootFix\\[\d-]+)' -and @(Get-ChildItem "$d\W\BootFix\*\report.txt").Count -eq 1) 'the run folder is made on the Windows drive'

    Write-Host 'Rebuild'
    $noBcd = { Remove-Item "$dir\bcd.txt" }
    $d = New-Scenario $noBcd; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers 'REBUILD'
    Check ($r.Code -eq 0) ('unreadable BCD: rebuilt and verified' + $(if ($r.Code) { $r.Text } else { '' }))
    Check (((Get-Changing $r.Calls) -join '|') -eq 'bcdboot W:\Windows /s S: /f UEFI') 'exactly one changing command: bcdboot for UEFI'
    Check (@(Get-ChildItem "$d\S\EFI\Microsoft\Boot\BCD.bootfix-*.bak").Count -eq 1 -and [IO.File]::ReadAllText("$d\run\BCD-file-rebuild-boot.bak") -eq 'old') 'the bad store is renamed and backed up'
    Check (Test-LetterBalance $r.Calls) 'the temporary letter is removed'
    Check ($r.Text -match '(?s)\d\. bcdboot W:\\Windows /s S: /f UEFI.*GUI sent a prompt response.*> bcdboot W:\\Windows /s S: /f UEFI') 'the command is shown before the answer and is the one that runs'
    foreach ($a in '', 'rebuild', 'y') {
        $d = New-Scenario $noBcd; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers $a
        Check ($r.Code -eq 3 -and @(Get-Changing $r.Calls).Count -eq 0 -and [IO.File]::ReadAllText("$d\S\EFI\Microsoft\Boot\BCD") -eq 'old' -and -not (Test-Path "$d\run\*.bak") -and (Test-LetterBalance $r.Calls)) ('answer "' + $a + '": declined, nothing touched, letter removed')
    }
    $d = New-Scenario { . $noBcd; $f.Fail = @('bcdboot*') }; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers 'REBUILD'
    Check ($r.Code -eq 2 -and (Test-LetterBalance $r.Calls) -and [IO.File]::ReadAllText("$d\S\EFI\Microsoft\Boot\BCD") -eq 'old') 'bcdboot fails: exit 2, old store back in place, letter removed'
    $d = New-Scenario { . $noBcd; $f.Protected = $true }; $r = Invoke-Step Step-RebuildBoot.ps1 $d
    Check ($r.Asked -eq 1 -and $r.Text -match 'BitLocker protects W:\..*recovery key' -and @($r.Calls -match '^manage-bde').Count -eq 1) 'BitLocker on: the rebuild confirmation says so'
    $d = New-Scenario $noBcd; $r = Invoke-Step Step-RebuildBoot.ps1 $d
    Check ($r.Asked -eq 1 -and $r.Text -notmatch 'BitLocker') 'BitLocker off: no BitLocker note'
    $d = New-Scenario; $r = Invoke-Step Step-RebuildBoot.ps1 $d
    Check ($r.Code -eq 0 -and $r.Asked -eq 0 -and @(Get-Changing $r.Calls).Count -eq 0) 'healthy PC: not needed, no question'
    $d = New-Scenario; $r = Invoke-Step Step-RebuildBoot.ps1 $d -More '-Anyway' -Answers 'REBUILD'
    Check ($r.Code -eq 0 -and $r.Asked -eq 1 -and @(Get-Changing $r.Calls).Count -eq 1) '-Anyway offers it, still with the question'
    $d = New-Scenario -Bios $noBcd; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers 'REBUILD'
    Check ($r.Code -eq 0 -and ((Get-Changing $r.Calls) -join '|') -eq 'bcdboot W:\Windows /s S: /f BIOS|bootsect /nt60 S: /mbr') 'BIOS/MBR: bcdboot for BIOS, then bootsect'
    $d = New-Scenario -Bios { . $noBcd; $f.MissingTools = @('bootsect') }; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers 'REBUILD'
    Check ($r.Code -eq 0 -and $r.Text -match 'bootsect.exe is not available') 'BIOS without bootsect.exe: says so'
    $d = New-Scenario { . $noBcd; $f.Reg['HKLM\SYSTEM\CurrentControlSet\Control'] = @{ PEFirmwareType = '0x1' } }; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers 'REBUILD'
    Check ($r.Code -eq 4 -and $r.Asked -eq 0 -and @(Get-Changing $r.Calls).Count -eq 0) 'firmware/disk mismatch: refused without a question'
    $d = New-Scenario { Set-Online; $f.Fail = @('bcdedit /export*') }; $r = Invoke-Step Step-RebuildBoot.ps1 $d -More '-Anyway' -Answers 'REBUILD'
    Check ($r.Code -eq 2 -and @(Get-Changing $r.Calls).Count -eq 0) 'running Windows: no backup, no rebuild'
    $d = New-Scenario; $r = Invoke-Step Step-RebuildBoot.ps1 $d -More '-Anyway' -Answers 'REBUILD'
    Check (@($r.Calls -match '/export').Count -eq 0) 'offline: bcdedit /export is not used (it only knows the system store)'
    $d = New-Scenario { $f.Elevated = $false }; $r = Invoke-Step Step-RebuildBoot.ps1 $d -Answers 'REBUILD'
    Check ($r.Code -eq 2 -and @(Get-Changing $r.Calls).Count -eq 0) 'without admin rights a repair step stops'

    Write-Host 'Boot flags'
    $d = New-Scenario -Bcd (Get-BcdText -Default $RE -Extra 'safeboot                Minimal', 'safebootalternateshell  Yes'); $r = Invoke-Step Step-FixBootFlags.ps1 $d -Answers 'CHANGE'
    $st = 'bcdedit /store S:\EFI\Microsoft\Boot\BCD '
    Check ($r.Code -eq 0 -and ((Get-Changing $r.Calls) -join '|') -eq ($st + "/default $WIN|" + $st + "/deletevalue $WIN safeboot|" + $st + "/deletevalue $WIN safebootalternateshell")) 'WinRE default and safeboot: both fixed on the Windows entry, verified'
    $d = New-Scenario; $r = Invoke-Step Step-FixBootFlags.ps1 $d
    Check ($r.Code -eq 0 -and $r.Asked -eq 0 -and @(Get-Changing $r.Calls).Count -eq 0) 'no flags: not needed'

    # The default starts another Windows (V:); the target's own entry is not the default.
    $own = '{44444444-4444-4444-4444-444444444444}'
    $ownEntry = @('', 'Windows Boot Loader', '-------------------', ('identifier              ' + $own), 'device                  partition=W:', 'path                    \Windows\system32\winload.efi', 'description             Windows 11', 'osdevice                partition=W:')
    $flag = 'safeboot                Minimal'
    foreach ($extra in @(($ownEntry + $flag), (@($flag) + $ownEntry + $flag))) {
        $d = New-Scenario -Bcd (Get-BcdText -Device 'partition=V:' -Extra $extra); $r = Invoke-Step Step-FixBootFlags.ps1 $d -Answers 'CHANGE'
        Check ($r.Code -eq 0 -and ((Get-Changing $r.Calls) -join '|') -eq ($st + "/deletevalue $own safeboot")) ('default is another Windows: the flag is removed from the target''s entry only, verified' + $(if ($r.Code) { $r.Text } else { '' }))
    }
    foreach ($extra in @((, $flag), (@($flag) + $ownEntry))) {
        $d = New-Scenario -Bcd (Get-BcdText -Device 'partition=V:' -Extra $extra); $r = Invoke-Step Step-FixBootFlags.ps1 $d
        Check ($r.Code -eq 0 -and $r.Asked -eq 0 -and @(Get-Changing $r.Calls).Count -eq 0) 'flag only on the other Windows'' entry: not needed'
        $r = Invoke-Step Step-Diagnose.ps1 $d
        Check ($r.Ids -contains 'BCD_DEFAULT_OTHER_WINDOWS' -and @($r.Ids -like 'BCD_SAFEBOOT*').Count -eq 0) 'flag only on the other Windows'' entry: no Safe Mode finding'
    }

    Write-Host 'Servicing, storage, files, disk'
    $pend = { [IO.File]::WriteAllText("$dir\W\Windows\WinSxS\pending.xml", 'x') }
    $d = New-Scenario $pend; $r = Invoke-Step Step-RevertUpdates.ps1 $d -Answers 'REVERT'
    Check ($r.Code -eq 0 -and @(Get-Changing $r.Calls)[0] -match '^dism /Image:W:\\ /Cleanup-Image /RevertPendingActions /ScratchDir:' -and (Test-Path "$d\run\pending.xml.bak")) 'pending update offline: DISM revert, pending.xml backed up'
    $d = New-Scenario { . $pend; Set-Online }; $r = Invoke-Step Step-RevertUpdates.ps1 $d
    Check ($r.Code -eq 0 -and $r.Asked -eq 0 -and @(Get-Changing $r.Calls).Count -eq 0) 'running Windows: revert is never offered'
    $over = { $f.Reg['OFFLINE\SYSTEM\ControlSet002\Services\storahci'] = @{ Start = '0x3' }; $f.Reg['OFFLINE\SYSTEM\ControlSet002\Services\storahci\StartOverride'] = @{ '0' = '0x3' } }
    $d = New-Scenario $over; $r = Invoke-Step Step-StorageDrivers.ps1 $d -Answers 'DRIVERS'
    $c = (Get-Changing $r.Calls) -replace 'HKLM\\BootFix_\w+', 'H'
    Check ($r.Code -eq 0 -and ($c -join '|') -eq 'reg add H\ControlSet002\Services\storahci /v Start /t REG_DWORD /d 0 /f|reg delete H\ControlSet002\Services\storahci\StartOverride /f') 'StartOverride: fixed in the active control set (002)'
    Check ((Test-Path "$d\run\SYSTEM.bak") -and @($r.Calls -match '^reg load').Count -eq @($r.Calls -match '^reg unload').Count) 'the hive is backed up and unloaded'
    $d = New-Scenario { . $over; $f.Fail = @('reg add*') }; $r = Invoke-Step Step-StorageDrivers.ps1 $d -Answers 'DRIVERS'
    Check ($r.Code -eq 2 -and $r.Calls[-1] -match '^reg unload') 'reg add fails: the hive is still unloaded'
    $d = New-Scenario { . $over; [IO.File]::Delete("$dir\W\Windows\System32\config\SYSTEM.LOG1") }
    $null = [IO.Directory]::CreateDirectory("$d\my drivers (x)"); [IO.File]::WriteAllText("$d\my drivers (x)\a.inf", 'x')
    $r = Invoke-Step Step-StorageDrivers.ps1 $d -More '-DriverFolder', "$d\my drivers (x)" -Answers 'DRIVERS'
    $all = $r.Calls -join "`n"
    Check ($r.Code -eq 0 -and $all.LastIndexOf('reg unload') -lt $all.IndexOf('/Add-Driver') -and $all -notmatch '(?i)forceunsigned') 'driver folder: DISM runs after the hive is unloaded, unsigned not forced'
    $d = New-Scenario; $r = Invoke-Step Step-StorageDrivers.ps1 $d -More '-DriverFolder', "$d\nothing"
    Check ($r.Code -eq 4 -and $r.Asked -eq 0) 'a driver folder that does not exist is refused'
    $d = New-Scenario; $r = Invoke-Step Step-SystemFiles.ps1 $d -More '-Anyway', '-RestoreHealth' -Answers 'REPAIR'
    Check ($r.Code -eq 0 -and ((Get-Changing $r.Calls) -join '|') -eq 'sfc /scannow /offbootdir=W:\ /offwindir=W:\Windows') 'offline without a source: sfc only'
    $d = New-Scenario; $r = Invoke-Step Step-SystemFiles.ps1 $d -More '-Anyway', '-RestoreHealth', '-Source', 'wim:D:\install.wim:1' -Answers 'REPAIR'
    Check (@(Get-Changing $r.Calls)[0] -match '^dism /Image:W:\\ /Cleanup-Image /RestoreHealth /Source:wim:D:\\install.wim:1 /LimitAccess' -and @(Get-Changing $r.Calls)[1] -match '^sfc') 'offline with a source: DISM, then sfc'
    $d = New-Scenario { Set-Online; $f.Fail = @('dism*') }; $r = Invoke-Step Step-SystemFiles.ps1 $d -More '-Anyway', '-RestoreHealth' -Answers 'REPAIR'
    Check ($r.Code -eq 2 -and ((Get-Changing $r.Calls) -join '|') -eq 'dism /Online /Cleanup-Image /RestoreHealth|sfc /scannow') 'online: DISM failing is reported, sfc still runs'
    $d = New-Scenario; $r = Invoke-Step Step-SystemFiles.ps1 $d
    Check ($r.Code -eq 0 -and $r.Asked -eq 0) 'no file missing, no full check asked: not needed'
    $d = New-Scenario { $f.Dirty = $true }; $r = Invoke-Step Step-CheckDisk.ps1 $d -Answers 'CHECK'
    Check ($r.Code -eq 0 -and ((Get-Changing $r.Calls) -join '|') -eq 'chkdsk W: /f') 'dirty volume: chkdsk'
    $d = New-Scenario { Set-Online; $f.Dirty = $true }; $r = Invoke-Step Step-CheckDisk.ps1 $d
    Check ($r.Code -eq 4 -and @(Get-Changing $r.Calls).Count -eq 0) 'running Windows: only says how to schedule it'
    foreach ($s in @(@('Step-FixBootFlags.ps1'), @('Step-RevertUpdates.ps1'), @('Step-StorageDrivers.ps1'), @('Step-SystemFiles.ps1', '-Anyway'), @('Step-CheckDisk.ps1', '-Anyway'))) {
        $d = New-Scenario { . $pend; . $over } -Bcd (Get-BcdText -Extra 'safeboot                Minimal')
        $r = Invoke-Step $s[0] $d -More @($s | Select-Object -Skip 1) -Answers 'yes'
        Check ($r.Code -eq 3 -and $r.Asked -eq 1 -and @(Get-Changing $r.Calls).Count -eq 0) ($s[0] + ': declined, nothing changing was called')
    }

    Write-Host 'The real program wrapper (harmless programs only)'
    $env:BOOTFIX_TOOL_STUB = ''
    Import-Module "$engine\BootFix.Core.psm1" -Force
    Initialize-BFCore
    $r = Invoke-BFTool -Tool 'reg' -Arguments @('query', 'HKLM\SYSTEM\Select', '/v', 'Current')
    Check ($r.ExitCode -eq 0 -and $null -ne (Get-BFRegDword -Key 'HKLM\SYSTEM\Select' -Name 'Current')) 'reg.exe runs and its output is parsed'
    Check ((Invoke-BFTool -Tool 'reg' -Arguments @('query', 'HKLM\SYSTEM\NoSuchKey')).ExitCode -eq 1) 'a failing program returns its exit code'
    Check (-not (Invoke-BFTool -Tool 'no-such-program').Found) 'a program that is not there is reported as not found'
    Check ((Format-BFCommand 'x' @('/Driver:C:\a b (1)\', 'S:') $null) -eq 'x "/Driver:C:\a b (1)\\" S:') 'arguments with spaces are quoted'
    $env:BOOTFIX_TOOL_STUB = $work; $threw = $false
    try { Initialize-BFCore } catch { $threw = $true }
    Check $threw 'an incomplete stub folder stops the engine instead of using real programs'
} finally {
    $env:BOOTFIX_TOOL_STUB = ''
    Restore-GuiConsoleEncoding $saved
    try { Remove-Item -LiteralPath $work -Recurse -Force } catch { }
}
Write-Host ''
if ($script:Fail.Count -eq 0) { Write-Host ('ALL PASSED: ' + $script:Pass + ' checks') -ForegroundColor Green; exit 0 }
Write-Host ([string]$script:Fail.Count + ' FAILED of ' + ($script:Pass + $script:Fail.Count)) -ForegroundColor Red
exit 1
