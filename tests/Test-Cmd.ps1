<#
  Test-Cmd.ps1 - runs BootFix.cmd and engine\BootFix-Minimal.cmd in cmd.exe with fake programs
  (tests\stubs\FakeTool.cs) and folders mapped to spare drive letters with subst. No real
  diskpart, bcdedit, bcdboot, bootsect, dism or manage-bde is reached. Needs no admin rights.
      powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Cmd.ps1
#>
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$script:Pass = 0; $script:Fail = @()
function Check { param([bool]$Ok, [string]$What, [string]$More = '') if ($Ok) { $script:Pass++; Write-Host ('  [pass] ' + $What) -ForegroundColor Green } else { $script:Fail += $What; Write-Host ('  [FAIL] ' + $What + "`n" + $More) -ForegroundColor Red } }
$work = Join-Path $env:TEMP ('bootfix cmd (1) ' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory $work
$fake = Join-Path $work 'fake.exe'
Add-Type -Path (Join-Path $PSScriptRoot 'stubs\FakeTool.cs') -OutputAssembly $fake -OutputType ConsoleApplication -ReferencedAssemblies System, System.Core
# The tool in a folder with a space and parentheses, as after a second unzip.
$tool = Join-Path $work 'BootFix (1)'
$null = New-Item -ItemType Directory (Join-Path $tool 'engine')
Copy-Item (Join-Path $repo 'BootFix.cmd') $tool; Copy-Item (Join-Path $repo 'engine\BootFix-Minimal.cmd') (Join-Path $tool 'engine')
$used = @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1) })
$free = @('W', 'V', 'U', 'T', 'Y', 'Z' | Where-Object { $used -notcontains $_ })
if ($free.Count -lt 2) { throw 'Two free drive letters out of T-Z are needed.' }
$W = $free[0]; $V = $free[1]; $n = 0

# Antivirus can refuse to start a program that was just copied ("Access is denied."). cmd then runs
# on without it and the script under test takes another path. So every new copy is started once
# here, until it runs.
function Copy-Fake {
    param([string]$To)
    Copy-Item $fake $To
    for ($i = 1; ; $i++) {
        try { & $To --warm; if ($LASTEXITCODE -eq 0) { return } } catch { if ($i -ge 40) { throw } }
        if ($i -ge 40) { throw "$To --warm: exit $LASTEXITCODE" }
        Start-Sleep -Milliseconds 500
    }
}
function New-Pc {
    # A PC with a UEFI/GPT disk; $Flags are marker files for the fake programs.
    param([hashtable]$Flags = @{}, [switch]$Second, [switch]$NoWindows, [switch]$NoBcd)
    $script:n++
    $d = Join-Path $work ('pc' + $script:n)
    foreach ($x in 'bin', 'w', 'v', 'esp\EFI\Microsoft\Boot', 'esp\Boot') { $null = New-Item -ItemType Directory (Join-Path $d $x) }
    foreach ($x in 'reg', 'diskpart', 'bcdedit', 'bcdboot', 'attrib', 'dism', 'manage-bde', 'wpeutil', 'bootsect') { Copy-Fake (Join-Path $d "bin\$x.exe") }
    if (-not $NoWindows) { $null = New-Item -ItemType Directory "$d\w\Windows\System32\config", "$d\w\Windows\WinSxS"; 'x' | Set-Content "$d\w\Windows\System32\config\SYSTEM" }
    if ($Second) { $null = New-Item -ItemType Directory "$d\v\Windows\System32"; 'x' | Set-Content "$d\v\Windows\System32\ntoskrnl.exe" }
    if (-not $NoBcd) { foreach ($b in 'esp\EFI\Microsoft\Boot\BCD', 'esp\Boot\BCD') { [IO.File]::WriteAllText("$d\$b", 'old'); [IO.File]::SetAttributes("$d\$b", 'Hidden,System') } }
    [IO.File]::WriteAllText("$d\win.txt", $W)
    foreach ($k in $Flags.Keys) { [IO.File]::WriteAllText("$d\$k", [string]$Flags[$k]) }
    return $d
}
function Invoke-Cmd {
    param([string]$Dir, [string[]]$Typing, [string]$Script = 'BootFix.cmd', [string]$CmdArgs = '--cmd', [hashtable]$Env = @{})
    & subst.exe "${W}:" "$Dir\w"; & subst.exe "${V}:" "$Dir\v"
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = "$env:SystemRoot\System32\cmd.exe"
        $psi.Arguments = '/d /c ""' + (Join-Path $tool $Script) + '" ' + $CmdArgs + '"'
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.EnvironmentVariables['BOOTFIX_TEST_BIN'] = "$Dir\bin"; $psi.EnvironmentVariables['BOOTFIX_TEST_LETTERS'] = "$W $V"
        foreach ($k in $Env.Keys) { $psi.EnvironmentVariables[$k] = $Env[$k] }
        # .NET gives the child's input the console's encoding and writes its preamble at once. With a
        # UTF-8 console that is a BOM, which the first set /p takes as an answer.
        $enc = [Console]::InputEncoding
        try { [Console]::InputEncoding = [Text.Encoding]::ASCII; $p = [Diagnostics.Process]::Start($psi) }
        finally { [Console]::InputEncoding = $enc }
        # One answer per question, sent when the question is on screen: set /p on a pipe takes
        # everything that is waiting there.
        $err = $p.StandardError.ReadToEndAsync(); $out = ''; $seen = 0; $i = 0; $buf = New-Object char[] 4096
        $task = $p.StandardOutput.ReadAsync($buf, 0, 4096); $end = (Get-Date).AddSeconds(180)
        while ($true) {
            if ($task.Wait(100)) {
                if ($task.Result -eq 0) { break }
                $out += New-Object string -ArgumentList @($buf, 0, $task.Result)
                $task = $p.StandardOutput.ReadAsync($buf, 0, 4096)
            } elseif ($out.Length -gt $seen -and $out -match '(: |\. \. \. ?)$') {
                $seen = $out.Length
                if ($i -ge $Typing.Count) { $p.StandardInput.Close() }
                else { $b = [Text.Encoding]::ASCII.GetBytes($Typing[$i] + "`r`n"); $i++; $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.BaseStream.Flush() }
            }
            if ((Get-Date) -gt $end) { $p.Kill(); throw ('cmd did not end: ' + $out) }
        }
        $p.WaitForExit()
        $calls = @(); if (Test-Path "$Dir\calls.log") { $calls = @(Get-Content "$Dir\calls.log") }
        return [pscustomobject]@{ Code = $p.ExitCode; Out = $out; Err = $err.Result; Calls = $calls; Leftover = (Test-Path "$Dir\letter.txt") }
    } finally {
        & subst.exe "${W}:" /D; & subst.exe "${V}:" /D
        if (Test-Path "$Dir\letter.txt") { & subst.exe ([IO.File]::ReadAllText("$Dir\letter.txt") + ':') /D }
    }
}
$changing = '^(bcdboot|bootsect|dism)|/deletevalue|^attrib'
function Get-Changing { param($R) return @($R.Calls | Where-Object { $_ -match $changing -and $_ -notmatch '^attrib' }) -join '|' }

try {
    Write-Host 'BootFix-Minimal.cmd'
    $d = New-Pc; $r = Invoke-Cmd $d '1', 'REPAIR', ''
    Check ($r.Code -eq 0 -and $r.Out -match 'DONE: the boot files were rebuilt') 'UEFI/GPT, ESP without letter: rebuilt' ($r.Out + $r.Err)
    Check ((Get-Changing $r) -match "^bcdboot ${W}:\\Windows /s [A-Z]: /f UEFI$") ('one changing command: ' + (Get-Changing $r))
    Check (@($r.Calls -match '^diskpart select disk 1; select partition 1; assign letter=').Count -eq 1 -and @($r.Calls -match 'select partition 1; remove letter=').Count -eq 1 -and -not $r.Leftover) 'temporary letter on partition 1 of the Windows disk, removed again'
    Check ((Test-Path "$d\w\BootFix\backup-1\BCD") -and [IO.File]::ReadAllText("$d\w\BootFix\backup-1\BCD") -eq 'old') 'the hidden BCD is backed up'
    Check ($r.Err -eq '') 'nothing on stderr' $r.Err
    foreach ($a in '', 'repair', 'REPAIR "x') {
        $d = New-Pc; $r = Invoke-Cmd $d '1', $a, ''
        Check ((Get-Changing $r) -eq '' -and @($r.Calls -match '^attrib').Count -eq 0 -and $r.Out -match 'Not approved' -and -not $r.Leftover -and -not (Test-Path "$d\w\BootFix")) ('answer [' + $a + ']: nothing changed, letter removed') ($r.Out + $r.Err)
    }
    $d = New-Pc @{ mbr = ''; fw = '0x1' }; $r = Invoke-Cmd $d '1', 'REPAIR', ''
    Check ((Get-Changing $r) -match "^bcdboot ${W}:\\Windows /s ([A-Z]): /f BIOS\|bootsect /nt60 \1: /mbr$") 'BIOS/MBR: active partition, bcdboot for BIOS, bootsect' ($r.Out + $r.Err)
    # bootsect.exe only on the install media. The fake run from there logs into that folder (w).
    $d = New-Pc @{ mbr = ''; fw = '0x1' }; Remove-Item "$d\bin\bootsect.exe"
    $null = New-Item -ItemType Directory "$d\w\boot"; Copy-Fake "$d\w\boot\bootsect.exe"
    $r = Invoke-Cmd $d '1', 'REPAIR', ''
    $media = @(); if (Test-Path "$d\w\calls.log") { $media = @(Get-Content "$d\w\calls.log") }
    $s = if ((Get-Changing $r) -match "^bcdboot ${W}:\\Windows /s ([A-Z]): /f BIOS$") { $Matches[1] } else { '?' }
    Check ($r.Code -eq 0 -and $r.Out -match 'DONE: the boot files were rebuilt' -and $r.Out.Contains("`"${W}:\boot\bootsect.exe`" /nt60 ${s}: /mbr") -and ($media -join '|') -eq "bootsect /nt60 ${s}: /mbr") 'bootsect.exe from the install media: the printed program is the one that runs' ($r.Out + $r.Err + ($r.Calls + $media -join "`n"))
    $d = New-Pc @{ fw = '0x1' }; $r = Invoke-Cmd $d '1', 'REPAIR', ''
    Check ((Get-Changing $r) -eq '' -and $r.Out -match 'started in BIOS mode but the Windows disk is GPT' -and $r.Code -eq 2) 'firmware/disk mismatch: refused' ($r.Out + $r.Err)
    $d = New-Pc @{ badbcd = '' }; $r = Invoke-Cmd $d '1', 'REPAIR', ''
    Check ($r.Code -eq 0 -and (Test-Path "$d\esp\EFI\Microsoft\Boot\BCD.bootfix-1.bak") -and $r.Out -match 'ren "') 'unreadable BCD: renamed, then rebuilt' ($r.Out + $r.Err)
    $d = New-Pc @{ badbcd = ''; 'fail.txt' = 'bcdboot' }; $r = Invoke-Cmd $d '1', 'REPAIR', ''
    Check ($r.Code -eq 2 -and [IO.File]::ReadAllText("$d\esp\EFI\Microsoft\Boot\BCD") -eq 'old' -and -not $r.Leftover) 'bcdboot fails: old BCD back, letter removed, exit 2' ($r.Out + $r.Err)
    $d = New-Pc -NoBcd; $r = Invoke-Cmd $d '1', 'REPAIR', ''
    Check ($r.Code -eq 0 -and (Get-Changing $r) -match '^bcdboot') 'missing BCD: rebuilt without a backup' ($r.Out + $r.Err)
    foreach ($f in @{ noesp = '' }, @{ german = '' }) {
        $d = New-Pc $f; $r = Invoke-Cmd $d '1', '2', 'REPAIR', ''
        Check ($r.Code -eq 0 -and $r.Out -match 'Pick it from this list' -and @($r.Calls -match '^diskpart select volume 2; detail volume; assign letter=').Count -eq 1 -and -not $r.Leftover) ('layout not recognised (' + @($f.Keys)[0] + '): the operator picks the volume') ($r.Out + $r.Err)
        $d = New-Pc $f; $r = Invoke-Cmd $d '1', '', ''
        Check ((Get-Changing $r) -eq '' -and $r.Out -match 'No system partition was chosen') ('layout not recognised (' + @($f.Keys)[0] + '), no choice: stops') ($r.Out + $r.Err)
    }
    $d = New-Pc @{ german = ''; fw = '0x1' }; $r = Invoke-Cmd $d '1', '2', 'REPAIR', ''
    Check ((Get-Changing $r) -eq '' -and $r.Out -match 'started in BIOS mode but the Windows disk is GPT' -and -not $r.Leftover) 'manual pick on a mismatched disk: refused' ($r.Out + $r.Err)
    $d = New-Pc -Second; $r = Invoke-Cmd $d '2', ''
    Check ($r.Out -match "Windows: ${V}:") 'two installs: the operator picks one' ($r.Out + $r.Err)
    $d = New-Pc -NoWindows; $r = Invoke-Cmd $d ''
    Check ($r.Code -eq 2 -and $r.Out -match 'manage-bde -unlock <drive>: -RecoveryPassword <key>' -and @($r.Calls -match '^manage-bde -status').Count -eq 1) 'no Windows: shows how to unlock' ($r.Out + $r.Err)
    $d = New-Pc @{ safeboot = '' }; $r = Invoke-Cmd $d '2', 'REPAIR', ''
    Check ($r.Code -eq 0 -and (Get-Changing $r) -match '^bcdedit /store [A-Z]:\\EFI\\Microsoft\\Boot\\BCD /deletevalue \{default\} safeboot$') 'safeboot: only that value is deleted' ($r.Out + $r.Err)
    $d = New-Pc; $r = Invoke-Cmd $d '2', ''
    Check ((Get-Changing $r) -eq '' -and $r.Out -match 'Nothing to change') 'no safeboot: nothing to do' ($r.Out + $r.Err)
    $d = New-Pc; 'x' | Set-Content "$d\w\Windows\WinSxS\pending.xml"; $r = Invoke-Cmd $d '3', 'REPAIR', ''
    Check ((Get-Changing $r) -match "^dism /Image:${W}:\\ /Cleanup-Image /RevertPendingActions /ScratchDir:${W}:\\BootFix\\scratch$" -and (Test-Path "$d\w\BootFix\backup-1\pending.xml")) 'pending update: DISM revert after a backup' ($r.Out + $r.Err)
    $d = New-Pc; $r = Invoke-Cmd $d '3', ''
    Check ((Get-Changing $r) -eq '') 'no pending update: nothing to do'

    Write-Host 'BootFix.cmd'
    $d = New-Pc; $r = Invoke-Cmd $d '' -CmdArgs '' -Env @{ BOOTFIX_TEST_PSPATH = 'C:\no\powershell.exe' }
    Check ($r.Out -match 'plain command version' -and $r.Out -match "Windows: ${W}:") 'no PowerShell: the command version starts' ($r.Out + $r.Err)
    $d = New-Pc; $r = Invoke-Cmd $d '' -Env @{ BOOTFIX_TEST_BIN = '' }
    Check ($r.Code -eq 2 -and $r.Out -match 'only works from the recovery command prompt' -and $r.Calls.Count -eq 0) 'the command version refuses a running Windows' ($r.Out + $r.Err)
    # A fake PowerShell: "elevated", then the exit code of the window, to follow the branches.
    foreach ($c in @(@('0', $false, 0), @('3', $true, 0), @('9', $false, 9))) {
        $ps = Join-Path $work 'ps.exe'
        if (-not (Test-Path $ps)) { Add-Type -OutputAssembly $ps -OutputType ConsoleApplication -TypeDefinition 'using System; using System.IO; static class P { static int Main(string[] a) { var l = string.Join(" ", a); File.AppendAllText(Environment.GetEnvironmentVariable("PSLOG"), l + "\r\n"); return l.Contains("Start-Gui.ps1") ? int.Parse(Environment.GetEnvironmentVariable("PSGUI")) : 0; } }' }
        $log = Join-Path $work ('ps' + $c[0] + '.log')
        $r = Invoke-Cmd (New-Pc) '', '' -CmdArgs '' -Env @{ BOOTFIX_TEST_PSPATH = $ps; PSLOG = $log; PSGUI = $c[0] }
        $l = Get-Content $log -Raw
        Check ($l -match '-STA .*Start-Gui\.ps1' -and ($l -match 'Run-Console\.ps1') -eq $c[1] -and $r.Code -eq $c[2] -and $l -notmatch 'RunAs') ('window exit ' + $c[0] + ': ' + $(if ($c[1]) { 'text mode follows' } else { 'no text mode' })) ($l + $r.Out + $r.Err)
    }
} finally { try { Remove-Item -LiteralPath $work -Recurse -Force } catch { } }
Write-Host ''
if ($script:Fail.Count -eq 0) { Write-Host ('ALL PASSED: ' + $script:Pass + ' checks') -ForegroundColor Green; exit 0 }
Write-Host ([string]$script:Fail.Count + ' FAILED of ' + ($script:Pass + $script:Fail.Count)) -ForegroundColor Red
exit 1
