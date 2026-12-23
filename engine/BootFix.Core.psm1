<#
  BootFix.Core.psm1 - all of BootFix's logic. The Step-*.ps1 scripts are thin front ends to it.

  Ground rules
    * Every external program goes through Invoke-BFTool. Nothing else in the project starts one.
    * A repair is a plan first (New-BF*Plan), printed in full, then run by Invoke-BFPlan, which
      checks the operator's typed word itself. What is printed is what is run.
    * No WMI. The Storage module is used when it is there; diskpart is the fallback.
    * Locale: exit codes, GUIDs, numbers, drive letters, registry types and column positions are
      used wherever they exist. Places that need English tool text are marked ENGLISH TEXT and end
      in "not known" or an error, never in a guess.

  Tests: when BOOTFIX_TOOL_STUB names a folder, Invoke-BFTool calls <folder>\Tool.ps1 and never a
  real program, and drive letters listed in <folder>\fixture.json map to folders.

  Windows PowerShell 5.1, pure ASCII, no BOM.
#>
Set-StrictMode -Version 2.0

# Exit codes of every Step-*.ps1; gui\steps.json mirrors them. 1 is left out on purpose: it is what
# powershell.exe itself returns when a script cannot start, and must not look like a finding.
$script:Exit = @{ Ok = 0; Failed = 2; Declined = 3; Blocked = 4; Findings = 10 }

$script:EspType = 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b'
$script:BootMgrId = '{9dea862c-5cdd-4e70-acc1-f32b344d4795}'
$script:InboxStorage = @('stornvme', 'storahci')
$script:IntelStorage = @('iaStorVD', 'iaStorAC', 'iaStorAVC', 'iaStorA', 'iaStorV', 'vmd')

$script:StubDir = ''
$script:Fixture = $null
$script:LogPath = ''
$script:ToolRoot = ''
$script:LogBuffer = New-Object System.Collections.ArrayList
$script:CommandLog = New-Object System.Collections.ArrayList

function Get-BFExitCode { param([string]$Name) return [int]$script:Exit[$Name] }

# =========================================================================================
# Test fixture and paths
# =========================================================================================

function Initialize-BFCore {
    $script:LogPath = ''
    $script:ToolRoot = ''
    $script:LogBuffer.Clear()
    $script:CommandLog.Clear()
    $script:StubDir = [string]$env:BOOTFIX_TOOL_STUB
    $script:Fixture = $null
    if ($script:StubDir) {
        # Test runs need no administrator rights. An elevated process (recovery included) must never
        # take its programs from an environment variable, and must not fall through to the real ones.
        if (([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'BOOTFIX_TOOL_STUB is set in an administrator session. That test setting is refused here; clear the variable and start again.'
        }
        # Fails closed: a half-made stub folder must never fall through to the real programs.
        foreach ($f in 'Tool.ps1', 'fixture.json') {
            if (-not (Test-Path -LiteralPath (Join-BFPath $script:StubDir $f))) { throw ('BOOTFIX_TOOL_STUB is set but ' + $f + ' is missing in ' + $script:StubDir) }
        }
        $script:Fixture = [IO.File]::ReadAllText((Join-BFPath $script:StubDir 'fixture.json')) | ConvertFrom-Json
    }
}

function Get-BFFixture {
    param([string]$Name, $Default = $null)
    if ($null -eq $script:Fixture) { return $Default }
    $p = $script:Fixture.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $Default
}

function Join-BFPath {
    # Join-Path throws for a drive PowerShell has not noticed yet, such as a letter just assigned.
    param([string]$Folder, [string]$Name)
    return [IO.Path]::Combine($Folder, $Name)
}

function Resolve-BFPath {
    # The path to use for file access. Outside tests this is the path itself.
    param([string]$Path)
    if ($null -ne $script:Fixture -and $Path -match '^([A-Za-z]):(.*)$') {
        $letter = $Matches[1]; $rest = $Matches[2]
        $drive = (Get-BFFixture 'Drives').PSObject.Properties[$letter]
        if ($drive) { return ([IO.Path]::Combine([string]$drive.Value.Root, $rest.TrimStart('\'))) }
    }
    return $Path
}

function Test-BFFile { param([string]$Path) return [IO.File]::Exists((Resolve-BFPath $Path)) }

function Get-BFFileSize {
    # -1 when the file is not there.
    param([string]$Path)
    $p = Resolve-BFPath $Path
    if (-not [IO.File]::Exists($p)) { return [long]-1 }
    return ([IO.FileInfo]$p).Length
}

function Get-BFUsedLetters {
    # Every letter Windows has handed out, including locked and empty drives.
    if ($null -ne $script:Fixture) { return @(Get-BFFixture 'UsedLetters' @() | ForEach-Object { [string]$_ }) }
    return @([IO.DriveInfo]::GetDrives() | ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })
}

function Get-BFVolumeFacts {
    param([string]$Letter)
    if ($null -ne $script:Fixture) {
        $d = (Get-BFFixture 'Drives').PSObject.Properties[$Letter]
        if (-not $d) { return [pscustomobject]@{ Ready = $false; Format = ''; Free = [long]-1; Type = 'Fixed'; LockedError = $false } }
        $v = $d.Value
        $get = { param($n, $def) $q = $v.PSObject.Properties[$n]; if ($q) { $q.Value } else { $def } }
        return [pscustomobject]@{ Ready = [bool](& $get 'Ready' $true); Format = [string](& $get 'Format' 'NTFS'); Free = [long](& $get 'Free' 50MB); Type = 'Fixed'; LockedError = $false }
    }
    $r = [pscustomobject]@{ Ready = $false; Format = ''; Free = [long]-1; Type = ''; LockedError = $false }
    try {
        $di = New-Object System.IO.DriveInfo $Letter
        $r.Type = [string]$di.DriveType
        # Asking for the format raises the real error (IsReady would hide it).
        $r.Format = $di.DriveFormat; $r.Free = $di.AvailableFreeSpace; $r.Ready = $true
    } catch {
        $e = $_.Exception
        $hr = ''
        while ($e) {
            # FVE_E_LOCKED_VOLUME: the same number in every language.
            if ($e.HResult -eq [int]0x80310000) { $r.LockedError = $true }
            if (-not $hr) { $hr = ('0x{0:X8}' -f ($e.HResult -band 0xFFFFFFFFL)) }
            $e = $e.InnerException
        }
        if (-not $r.LockedError) { Write-BFLog ('Volume facts for ' + $Letter + ': failed (' + $hr + '): ' + $_.Exception.Message) }
    }
    return $r
}

# =========================================================================================
# Log and console
# =========================================================================================

function Write-BFLog {
    param([string]$Text)
    [void]$script:LogBuffer.Add((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $Text)
    if (-not $script:LogPath) { return }
    # Opened and closed for each write, so chkdsk can lock the volume the log is on.
    try {
        [IO.File]::AppendAllText((Resolve-BFPath $script:LogPath), (($script:LogBuffer.ToArray()) -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
        $script:LogBuffer.Clear()
    } catch { }
}

function Write-BFCrashLog {
    # When a step fails before Set-BFRunFolder succeeds, persist buffered diagnostics anyway.
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $candidates = @()
    if ($script:ToolRoot) { $candidates += (Join-BFPath $script:ToolRoot ('BootFix-runs\bootfix-crash-' + $stamp + '.log')) }
    $candidates += (Join-BFPath ([IO.Path]::GetTempPath()) ('BootFix\bootfix-crash-' + $stamp + '.log'))
    $text = (($script:LogBuffer.ToArray()) -join "`r`n") + "`r`n"
    foreach ($c in $candidates) {
        try {
            $dir = [IO.Path]::GetDirectoryName($c)
            if ($dir -and -not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
            [IO.File]::WriteAllText($c, $text, (New-Object System.Text.UTF8Encoding($false)))
            $script:LogBuffer.Clear()
            return $c
        } catch { }
    }
    return ''
}

function Write-BFEnvironmentHeader {
    param($Context)
    Write-BFLog ('=== BootFix step ' + $Context.Name + ' ===')
    Write-BFLog ('ENV   PE=' + $Context.IsPE + ' Online=' + $Context.Online + ' Firmware=' + $Context.Firmware + ' Elevated=' + $Context.Elevated + ' System=' + $Context.SystemLetter + ': Target=' + $Context.Target)
    Write-BFLog ('ENV   ToolRoot=' + $Context.ToolRoot + ' RunDir=' + $Context.RunDir)
    $cpIn = ''; $cpOut = ''; $ui = ''
    try { $cpIn = [string][Console]::InputEncoding.CodePage } catch { $cpIn = '?' }
    try { $cpOut = [string][Console]::OutputEncoding.CodePage } catch { $cpOut = '?' }
    try { $ui = [Globalization.CultureInfo]::CurrentUICulture.Name } catch { $ui = '?' }
    Write-BFLog ('ENV   PS=' + $PSVersionTable.PSVersion + ' OS=' + [Environment]::OSVersion.VersionString + ' 64bitOS=' + [Environment]::Is64BitOperatingSystem + ' 64bitProc=' + [Environment]::Is64BitProcess + ' UICulture=' + $ui + ' CodePageIn=' + $cpIn + ' CodePageOut=' + $cpOut)
    try {
        $inst = @($Context.Installs | ForEach-Object { $_.Text })
        Write-BFLog ('ENV   Installs=(' + $inst.Count + ') ' + ($inst -join ' | '))
    } catch { }
    try {
        foreach ($l in @(Get-BFUsedLetters)) {
            $vf = Get-BFVolumeFacts $l
            $mb = $(if ($vf.Free -ge 0) { [string][Math]::Floor($vf.Free / 1MB) + 'MB' } else { '?' })
            Write-BFLog ('ENV   Drive ' + $l + ': Type=' + $vf.Type + ' Ready=' + $vf.Ready + ' Format=' + $vf.Format + ' Free=' + $mb + ' LockedError=' + $vf.LockedError)
        }
    } catch { Write-BFLog ('ENV   Drive scan error: ' + $_.Exception.Message) }
}

function Write-BFLine {
    param([string]$Text = '')
    Write-Host $Text
    Write-BFLog $Text
}

# =========================================================================================
# The one place that starts programs
# =========================================================================================

function ConvertTo-BFArg {
    param([AllowEmptyString()][string]$Value)
    if ($Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $t = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    return '"' + [regex]::Replace($t, '(\\+)$', '$1$1') + '"'
}

function Format-BFCommand {
    # The command as an operator would type it. diskpart takes its commands from a script file.
    param([string]$Tool, [string[]]$Arguments, [string[]]$Script)
    if ($null -ne $Script -and $Script.Length -gt 0) { return $Tool + '  { ' + ($Script -join ' ; ') + ' }' }
    if ($null -eq $Arguments -or $Arguments.Length -eq 0) { return $Tool }
    return $Tool + ' ' + ((@($Arguments) | ForEach-Object { ConvertTo-BFArg $_ }) -join ' ')
}

function Find-BFTool {
    # Full path, always from the running system's System32: never the current folder or PATH.
    param([string]$Tool)
    if ($null -ne $script:Fixture) {
        if (@(Get-BFFixture 'MissingTools' @()) -contains $Tool) { return '' }
        return $Tool + '.exe'
    }
    $p = Join-BFPath ([Environment]::SystemDirectory) ($Tool + '.exe')
    if ([IO.File]::Exists($p)) { return $p }
    if ($Tool -eq 'bootsect') {
        # Not in every recovery image; Windows install media carries it in \boot.
        foreach ($l in (Get-BFUsedLetters)) {
            $p = $l + ':\boot\bootsect.exe'
            if ([IO.File]::Exists($p)) { return $p }
        }
    }
    return ''
}

function Invoke-BFTool {
    # Returns ExitCode, Output (string[]), Found, CommandLine. Never throws for a failing program:
    # the caller decides what an exit code means. -Live also shows the output as it arrives.
    param([Parameter(Mandatory = $true)][string]$Tool, [string[]]$Arguments, [string[]]$Script, [switch]$Live)
    if ($null -eq $Arguments) { $Arguments = [string[]]@() }
    $line = Format-BFCommand $Tool $Arguments $Script
    [void]$script:CommandLog.Add($line)
    Write-BFLog ('RUN   ' + $line)
    $res = [pscustomobject]@{ ExitCode = -1; Output = [string[]]@(); Found = $true; CommandLine = $line }

    $exe = Find-BFTool $Tool
    if (-not $exe) {
        $res.Found = $false
        Write-BFLog ('      ' + $Tool + '.exe is not available in this environment')
        return $res
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if ($script:StubDir) {
        Write-BFLog ('      exe (stub): ' + $exe)
        $r = & (Join-BFPath $script:StubDir 'Tool.ps1') -Tool $Tool -Arguments $Arguments -Script $Script
        $res.ExitCode = [int]$r.ExitCode
        $res.Output = [string[]]@($r.Output)
        if ($Live) { foreach ($l in $res.Output) { Write-Host ('    ' + $l) } }
        foreach ($l in $res.Output) { if ($l) { Write-BFLog ('      | ' + $l) } }
    } else {
        Write-BFLog ('      exe: ' + $exe)
        $tmp = ''
        try {
            if ($null -ne $Script -and $Script.Length -gt 0) {
                $tmp = Join-BFPath ([IO.Path]::GetTempPath()) ('bootfix-' + [guid]::NewGuid().ToString('N') + '.txt')
                [IO.File]::WriteAllText($tmp, ($Script -join "`r`n") + "`r`n", [Text.Encoding]::ASCII)
                $Arguments = [string[]]@('/s', $tmp)
            }
            Start-BFProcess -Exe $exe -Arguments $Arguments -Result $res -Live:$Live
        } finally { if ($tmp) { try { [IO.File]::Delete($tmp) } catch { } } }
    }
    $sw.Stop()
    Write-BFLog ('      exit ' + $res.ExitCode + ' (' + $sw.ElapsedMilliseconds + ' ms)')
    return $res
}

function Start-BFProcess {
    param([string]$Exe, [string[]]$Arguments, $Result, [switch]$Live)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = (@($Arguments) | ForEach-Object { ConvertTo-BFArg $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.WorkingDirectory = [Environment]::SystemDirectory
    $out = New-Object System.Collections.ArrayList
    $p = $null
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
        # A program that asks something gets end-of-input, never an answer.
        $p.StandardInput.Close()
        $err = $p.StandardError.ReadToEndAsync()
        $lastTen = -1
        while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
            $l = $l.Replace([string][char]0, '').TrimEnd()     # sfc writes UTF-16
            if ($l -match '(\d{1,3})(?:[.,]\d+)?\s?%') {
                # Progress: one line for each ten percent.
                $ten = [int][Math]::Floor([int]$Matches[1] / 10)
                if ($ten -eq $lastTen) { continue }
                $lastTen = $ten
            }
            if ($l -eq '' -and ($out.Count -eq 0 -or $out[$out.Count - 1] -eq '')) { continue }
            [void]$out.Add($l)
            if ($l) { Write-BFLog ('      | ' + $l) }
            if ($Live) { Write-Host ('    ' + $l) }
        }
        $p.WaitForExit()
        foreach ($l in ($err.Result -split "`r?`n")) {
            $l = $l.Replace([string][char]0, '').TrimEnd()
            if ($l) { [void]$out.Add($l); Write-BFLog ('      ! ' + $l); if ($Live) { Write-Host ('    ' + $l) } }
        }
        $Result.ExitCode = [int]$p.ExitCode
    } catch {
        $Result.ExitCode = -1
        $msg = 'Could not run ' + $Exe + ' (' + $_.Exception.GetType().FullName + '): ' + $_.Exception.Message
        [void]$out.Add($msg)
        Write-BFLog ('      ! ' + $msg)
    } finally { if ($p) { $p.Dispose() } }
    $Result.Output = [string[]]$out.ToArray([string])
}

# =========================================================================================
# Registry, through reg.exe (REG_* type names and hex values are the same in every language)
# =========================================================================================

function Get-BFRegValues {
    # The values directly under a key (or below it with -Recurse): Name, Type, Data. Nothing when the key is missing.
    param([string]$Key, [string]$Name = '', [switch]$Recurse)
    $a = @('query', $Key)
    if ($Name) { $a += @('/v', $Name) }
    if ($Recurse) { $a += '/s' }
    $r = Invoke-BFTool -Tool 'reg' -Arguments $a
    if ($r.ExitCode -ne 0) { return }
    foreach ($l in $r.Output) {
        if ($l -match '^\s+(.+?)\s{2,}(REG_\w+)(?:\s+(.*))?$') {
            [pscustomobject]@{ Name = $Matches[1]; Type = $Matches[2]; Data = $(if ($Matches.ContainsKey(3)) { $Matches[3].Trim() } else { '' }) }
        }
    }
}

function Get-BFRegDword {
    # $null when the value is missing.
    param([string]$Key, [string]$Name)
    foreach ($v in @(Get-BFRegValues -Key $Key -Name $Name)) {
        if ($v.Name -eq $Name -and $v.Data -match '^0x([0-9a-fA-F]+)$') { return [Convert]::ToInt64($Matches[1], 16) }
    }
    return $null
}

function Test-BFRegKey { param([string]$Key) return ((Invoke-BFTool -Tool 'reg' -Arguments @('query', $Key)).ExitCode -eq 0) }

function Invoke-BFWithHive {
    # Runs $Script with the root key of the target's SYSTEM or SOFTWARE hive. Running Windows: the
    # live key. Offline: a COPY of the hive is loaded, because loading a hive replays its log files
    # and so writes to it, and looking must not change anything. Always unloaded again.
    param($Context, [ValidateSet('SYSTEM', 'SOFTWARE')][string]$Hive, [scriptblock]$Script)
    if ($Context.Online) { return (& $Script ('HKLM\' + $Hive)) }
    $work = Join-BFPath $Context.RunDir ('hive-copy-' + $Hive)
    $key = 'HKLM\BootFix_' + $Hive + '_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $loaded = $false
    try {
        $null = [IO.Directory]::CreateDirectory((Resolve-BFPath $work))
        foreach ($ext in '', '.LOG1', '.LOG2') {
            $src = Resolve-BFPath ($Context.Target + ':\Windows\System32\config\' + $Hive + $ext)
            if ([IO.File]::Exists($src)) { [IO.File]::Copy($src, (Resolve-BFPath (Join-BFPath $work ($Hive + $ext))), $true) }
        }
        $r = Invoke-BFTool -Tool 'reg' -Arguments @('load', $key, (Join-BFPath $work $Hive))
        if ($r.ExitCode -ne 0) { throw ('The ' + $Hive + ' registry hive could not be loaded (exit ' + $r.ExitCode + ').') }
        $loaded = $true
        return (& $Script $key)
    } finally {
        if ($loaded) { Dismount-BFHive $key }
        try { [IO.Directory]::Delete((Resolve-BFPath $work), $true) } catch { Write-BFLog ('Could not delete ' + $work) }
    }
}

function Dismount-BFHive {
    param([string]$Key)
    for ($i = 0; $i -lt 3; $i++) {
        if ((Invoke-BFTool -Tool 'reg' -Arguments @('unload', $Key)).ExitCode -eq 0) { return }
        if (-not $script:StubDir) { Start-Sleep -Seconds 1 }
    }
    Write-BFLine ('WARNING: ' + $Key + ' could not be unloaded. Run: reg unload ' + $Key)
}

# =========================================================================================
# Environment and target
# =========================================================================================

function Test-BFElevated {
    if ($null -ne $script:Fixture) { return [bool](Get-BFFixture 'Elevated' $true) }
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-BFFirmware {
    param([bool]$IsPE)
    if ($IsPE) {
        $key = 'HKLM\SYSTEM\CurrentControlSet\Control'
        $v = Get-BFRegDword -Key $key -Name 'PEFirmwareType'
        if ($null -eq $v) {
            # Documented: wpeutil fills in the value on images where it is not there yet.
            $null = Invoke-BFTool -Tool 'wpeutil' -Arguments @('UpdateBootInfo')
            $v = Get-BFRegDword -Key $key -Name 'PEFirmwareType'
        }
        if ($v -eq 1) { return 'BIOS' }
        if ($v -eq 2) { return 'UEFI' }
        return 'Unknown'
    }
    $e = [string]$(if ($null -ne $script:Fixture) { Get-BFFixture 'EnvFirmware' '' } else { $env:firmware_type })
    if ($e -eq 'UEFI') { return 'UEFI' }
    if ($e -eq 'Legacy') { return 'BIOS' }
    # The key exists only on PCs started through UEFI. Its absence proves nothing.
    if (Test-BFRegKey 'HKLM\SYSTEM\CurrentControlSet\Control\SecureBoot\State') { return 'UEFI' }
    return 'Unknown'
}

function Get-BFInstalls {
    # Offline: every letter with a Windows on it. Either file is enough, because the other one may be
    # the damage we are here for.
    param($Context)
    $letters = @($Context.SystemLetter)
    if (-not $Context.Online) { $letters = @(Get-BFUsedLetters | Where-Object { $_ -ne $Context.SystemLetter -and $_ -notin 'A', 'B' }) }
    foreach ($l in $letters) {
        $kernel = $l + ':\Windows\System32\ntoskrnl.exe'
        $hive = $l + ':\Windows\System32\config\SYSTEM'
        if (-not ($Context.Online -or (Test-BFFile $kernel) -or (Test-BFFile $hive))) { continue }
        $build = 'version not readable'
        try {
            $v = [Diagnostics.FileVersionInfo]::GetVersionInfo((Resolve-BFPath $kernel))
            if ($v.FileBuildPart -gt 0) { $build = 'Windows build ' + $v.FileBuildPart + '.' + $v.FilePrivatePart }
        } catch { }
        [pscustomobject]@{ Letter = $l; Text = ($l + ':\Windows (' + $build + ')') }
    }
}

function Get-BFLockedLetters {
    foreach ($l in (Get-BFUsedLetters)) {
        $f = Get-BFVolumeFacts $l
        if (($f.Ready -and $f.Format) -or $f.Type -in 'CDRom', 'Network') { continue }
        if ($f.LockedError) { $l; continue }
        # ENGLISH TEXT: manage-bde has no exit code for "locked". On other languages the volume is
        # reported as unreadable instead.
        $r = Invoke-BFTool -Tool 'manage-bde' -Arguments @('-status', ($l + ':'))
        if (@($r.Output | Where-Object { $_ -match '^\s*Lock Status:\s+Locked\s*$' }).Count -gt 0) { $l }
    }
}

function New-BFContext {
    param([string]$Name, [string]$ToolRoot, [switch]$AllowUnelevated)
    Initialize-BFCore
    $script:ToolRoot = $ToolRoot
    $sys = $(if ($null -ne $script:Fixture) { [string](Get-BFFixture 'SystemDrive' 'X') } else { [Environment]::SystemDirectory.Substring(0, 1) })
    $isPE = Test-BFRegKey 'HKLM\SYSTEM\CurrentControlSet\Control\MiniNT'
    $ctx = @{
        Name = $Name; ToolRoot = $ToolRoot; IsPE = $isPE; Online = (-not $isPE); SystemLetter = $sys.ToUpperInvariant()
        Elevated = (Test-BFElevated); Firmware = 'Unknown'; Installs = @(); Target = ''; RunDir = ''
        Layout = $null; Bcd = $null; SystemPartition = $null; EspLetter = ''; TempLetter = ''; Message = ''
    }
    if (-not $ctx.Elevated -and -not $AllowUnelevated) { throw 'This step needs administrator rights. Start BootFix.cmd, which asks for them.' }
    $ctx.Firmware = Get-BFFirmware -IsPE $isPE
    $ctx.Installs = @(Get-BFInstalls $ctx)
    return $ctx
}

function Set-BFTarget {
    param($Context, [string]$Letter)
    $l = $Letter.Trim().TrimEnd('\').TrimEnd(':').ToUpperInvariant()
    if (-not $l -and @($Context.Installs).Count -eq 1) { $l = $Context.Installs[0].Letter }
    if (-not $l) { throw 'More than one Windows, or none, was found. Name it with -Target <drive letter>.' }
    if (@($Context.Installs | Where-Object { $_.Letter -eq $l }).Count -ne 1) {
        if ($Context.Online) { throw ('Outside the recovery environment BootFix works on the running Windows only (' + $Context.SystemLetter + ':), not on ' + $l + ':.') }
        throw ('No Windows was found on ' + $l + ':.')
    }
    $Context.Target = $l
}

function Select-BFInstall {
    # The operator's typed number -> a letter, or '' for cancel and anything that is not in the list.
    param($Context, [string]$Answer)
    $n = 0
    if (-not [int]::TryParse(([string]$Answer).Trim(), [ref]$n)) { return '' }
    if ($n -lt 1 -or $n -gt @($Context.Installs).Count) { return '' }
    return $Context.Installs[$n - 1].Letter
}

function New-BFFolder {
    # A run folder holds registry and boot-store copies: administrators, SYSTEM and the operator only.
    param([string]$Path)
    $real = Resolve-BFPath $Path
    $parent = [IO.Path]::GetDirectoryName($real)
    if (-not [IO.Directory]::Exists($parent)) { $null = [IO.Directory]::CreateDirectory($parent) }
    $sec = New-Object System.Security.AccessControl.DirectorySecurity
    $sec.SetAccessRuleProtection($true, $false)
    $sids = @('S-1-5-32-544', 'S-1-5-18', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
    foreach ($s in ($sids | Select-Object -Unique)) {
        $sec.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule((New-Object System.Security.Principal.SecurityIdentifier $s), 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')))
    }
    try { $null = [IO.Directory]::CreateDirectory($real, $sec) }
    catch { $null = [IO.Directory]::CreateDirectory($real) }     # FAT32 sticks have no permissions
    $probe = Join-BFPath $real 'write-test.tmp'
    [IO.File]::WriteAllText($probe, 'x'); [IO.File]::Delete($probe)
}

function Set-BFRunFolder {
    param($Context, [string]$RunDir)
    if ($RunDir) { $candidates = @($RunDir) }
    else {
        $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
        $candidates = @()
        if ($Context.Target) { $candidates += ($Context.Target + ':\BootFix\' + $stamp) }
        $candidates += (Join-BFPath $Context.ToolRoot ('BootFix-runs\' + $stamp))
        $candidates += (Join-BFPath ([IO.Path]::GetTempPath()) ('BootFix\' + $stamp))
    }
    foreach ($c in $candidates) {
        try {
            if ([IO.Directory]::Exists((Resolve-BFPath $c))) { $Context.RunDir = $c } else { New-BFFolder $c; $Context.RunDir = $c }
            break
        } catch { Write-BFLog ('Run folder ' + $c + ' cannot be used: ' + $_.Exception.Message) }
    }
    if (-not $Context.RunDir) { throw 'No writable place for the run folder was found.' }
    $script:LogPath = Join-BFPath $Context.RunDir ($Context.Name + '.log')
    Write-BFEnvironmentHeader $Context
}

function Get-BFScratchArgs {
    # The recovery environment's RAM disk is too small for DISM, so scratch space goes in the run folder.
    param($Context)
    if (-not $Context.IsPE -or $Context.RunDir.StartsWith($Context.SystemLetter + ':', [StringComparison]::OrdinalIgnoreCase)) { return }
    $p = Join-BFPath $Context.RunDir 'scratch'
    $null = [IO.Directory]::CreateDirectory((Resolve-BFPath $p))
    '/ScratchDir:' + $p
}

# =========================================================================================
# Disk layout: the target's disk and the system partition ON THAT DISK
# =========================================================================================

function Get-BFStorageLayout {
    # First choice. $null when the Storage module is missing or cannot answer.
    param([string]$Letter)
    if ($null -ne $script:Fixture) { return (Get-BFFixture 'StorageModule' $null) }
    if (-not (Get-Command -Name 'Get-Partition' -ErrorAction SilentlyContinue)) { return $null }
    try {
        $n = (Get-Partition -DriveLetter $Letter -ErrorAction Stop).DiskNumber
        $style = [string](Get-Disk -Number $n -ErrorAction Stop).PartitionStyle
        $rows = @(Get-Partition -DiskNumber $n -ErrorAction Stop | ForEach-Object {
                $l = [string]$_.DriveLetter
                [pscustomobject]@{ Number = [int]$_.PartitionNumber; Type = [string]$_.GptType; Active = [bool]$_.IsActive; Letter = $(if ($l -match '^[A-Za-z]$') { $l.ToUpperInvariant() } else { '' }) }
            })
        return [pscustomobject]@{ DiskNumber = [int]$n; Style = $style; Partitions = $rows }
    } catch {
        Write-BFLog ('Storage module could not answer, using diskpart: ' + $_.Exception.Message)
        return $null
    }
}

function ConvertFrom-BFDiskpartTable {
    # Cuts a diskpart table by the positions of its "---  ---" ruler, which does not depend on the
    # language. Each row: Star (selected), Cells.
    param([string[]]$Lines)
    $cols = $null
    foreach ($l in @($Lines)) {
        if ($l -match '^\s*-{2,}(\s+-{2,})+\s*$') { $cols = @([regex]::Matches($l, '-+')); continue }
        if ($null -eq $cols) { continue }
        if ([string]::IsNullOrWhiteSpace($l)) { $cols = $null; continue }
        $cells = @()
        foreach ($c in $cols) {
            if ($l.Length -le $c.Index) { $cells += '' } else { $cells += $l.Substring($c.Index, [Math]::Min($c.Length, $l.Length - $c.Index)).Trim() }
        }
        [pscustomobject]@{ Star = $l.StartsWith('*'); Cells = $cells }
    }
}

function Get-BFNumberIn { param([string]$Text) if ($Text -match '(\d+)') { return [int]$Matches[1] } return -1 }

function Get-BFDiskpartLayout {
    param([string]$Letter)
    $r = Invoke-BFTool -Tool 'diskpart' -Script @(('select volume ' + $Letter), 'list disk', 'detail disk')
    if ($r.ExitCode -ne 0) { throw ('diskpart could not select volume ' + $Letter + ': (exit ' + $r.ExitCode + ').') }
    # "list disk" is the first table; the selected disk has the star.
    $star = @(ConvertFrom-BFDiskpartTable $r.Output | Where-Object { $_.Star })
    if ($star.Count -eq 0) { throw 'diskpart did not mark the disk that holds Windows.' }
    $disk = Get-BFNumberIn $star[0].Cells[0]
    # "Disk ID: {GUID}" is GPT and "Disk ID: 1A2B3C4D" is MBR, whatever the label is translated to.
    $style = ''
    foreach ($l in $r.Output) {
        if ($l -match ':\s*\{[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\}\s*$') { $style = 'GPT'; break }
        if ($l -match '^[^:]+:\s*[0-9A-Fa-f]{8}\s*$') { $style = 'MBR'; break }
    }
    if ($disk -lt 0 -or -not $style) { throw 'The disk number or the partition style could not be read from diskpart.' }

    $r = Invoke-BFTool -Tool 'diskpart' -Script @(('select disk ' + $disk), 'list partition')
    if ($r.ExitCode -ne 0) { throw ('diskpart could not list the partitions of disk ' + $disk + '.') }
    $rows = @()
    foreach ($row in @(ConvertFrom-BFDiskpartTable $r.Output)) {
        $n = Get-BFNumberIn $row.Cells[0]
        if ($n -lt 1) { continue }     # 0 is the MBR extended container
        $d = Invoke-BFTool -Tool 'diskpart' -Script @(('select disk ' + $disk), ('select partition ' + $n), 'detail partition')
        if ($d.ExitCode -ne 0) { throw ('diskpart could not read partition ' + $n + ' of disk ' + $disk + '.') }
        $type = ''; $active = $false
        foreach ($l in $d.Output) {
            if ($l -match ':\s*\{?([0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\}?\s*$' -and -not $type) { $type = $Matches[1] }
            # ENGLISH TEXT: there is no other mark for the active flag. No match means "no active
            # partition found", which stops the repair.
            if ($l -match '^\s*Active\s*:\s*Yes\s*$') { $active = $true }
        }
        $vol = @(ConvertFrom-BFDiskpartTable $d.Output | Where-Object { $_.Star })
        $rows += [pscustomobject]@{ Number = $n; Type = $type; Active = $active; Letter = $(if ($vol.Count -gt 0 -and $vol[0].Cells[1] -match '^[A-Za-z]$') { $vol[0].Cells[1].ToUpperInvariant() } else { '' }) }
    }
    return [pscustomobject]@{ DiskNumber = $disk; Style = $style; Partitions = $rows }
}

function Get-BFDiskLayout {
    # DiskNumber, Style, Partitions, Source, System (the system partitions on this disk; one is right).
    param([string]$Letter)
    $source = 'Storage module'
    $l = Get-BFStorageLayout $Letter
    if ($null -eq $l) { $source = 'diskpart'; $l = Get-BFDiskpartLayout $Letter }
    $system = @()
    if ($l.Style -eq 'GPT') { $system = @($l.Partitions | Where-Object { ([string]$_.Type).Trim('{', '}') -eq $script:EspType }) }
    elseif ($l.Style -eq 'MBR') { $system = @($l.Partitions | Where-Object { $_.Active }) }
    return [pscustomobject]@{ DiskNumber = [int]$l.DiskNumber; Style = [string]$l.Style; Partitions = @($l.Partitions); Source = $source; System = $system }
}

function Get-BFFreeLetter {
    $used = @(Get-BFUsedLetters)
    foreach ($c in 'S', 'R', 'Q', 'P', 'O', 'N', 'M', 'L', 'K', 'J', 'I', 'H', 'G') { if ($used -notcontains $c) { return $c } }
    throw 'No free drive letter for the system partition.'
}

function Get-BFSelectScript {
    param($Context, [string]$Last)
    return @(('select disk ' + $Context.Layout.DiskNumber), ('select partition ' + $Context.SystemPartition.Number), $Last)
}

function Mount-BFSystemPartition {
    # Sets EspLetter. A temporary letter is remembered BEFORE diskpart runs, so Close-BFContext
    # takes it away even if something goes wrong halfway.
    param($Context)
    if ($Context.EspLetter) { return }
    if ($Context.SystemPartition.Letter) { $Context.EspLetter = $Context.SystemPartition.Letter; return }
    $l = Get-BFFreeLetter
    $Context.TempLetter = $l
    $r = Invoke-BFTool -Tool 'diskpart' -Script (Get-BFSelectScript $Context ('assign letter=' + $l))
    if ($r.ExitCode -ne 0) { throw ('The system partition could not get a temporary drive letter (diskpart exit ' + $r.ExitCode + ').') }
    for ($i = 0; $i -lt 10 -and -not [IO.Directory]::Exists((Resolve-BFPath ($l + ':\'))); $i++) { Start-Sleep -Milliseconds 500 }
    if (-not [IO.Directory]::Exists((Resolve-BFPath ($l + ':\')))) { throw ('The system partition got letter ' + $l + ': but cannot be opened.') }
    $Context.EspLetter = $l
}

function Close-BFContext {
    # Belongs in the finally block of every step.
    param($Context)
    if ($null -eq $Context -or -not $Context.TempLetter) { return }
    $l = $Context.TempLetter
    $Context.TempLetter = ''; $Context.EspLetter = ''
    $r = Invoke-BFTool -Tool 'diskpart' -Script (Get-BFSelectScript $Context ('remove letter=' + $l))
    if ($r.ExitCode -ne 0 -and (Get-BFUsedLetters) -contains $l) {
        $r = Invoke-BFTool -Tool 'mountvol' -Arguments @(($l + ':'), '/D')
        if ($r.ExitCode -ne 0) { Write-BFLine ('WARNING: temporary drive letter ' + $l + ': could not be removed. Run: mountvol ' + $l + ': /D') }
    }
}

# =========================================================================================
# BCD
# =========================================================================================

function ConvertFrom-BFBcdText {
    # "bcdedit /enum all /v" -> entries. Section titles and the word "identifier" are translated on
    # other languages, so an entry starts at its ruler line and its first line holds the ID. Element
    # names (device, path, safeboot ...) are not translated.
    param([string[]]$Lines)
    $cur = $null; $last = ''
    foreach ($l in @($Lines)) {
        if ($l -match '^-{3,}\s*$') { if ($cur -and $cur.Id) { $cur }; $cur = [pscustomobject]@{ Id = ''; Elements = @{} }; $last = ''; continue }
        if ($null -eq $cur) { continue }
        if ([string]::IsNullOrWhiteSpace($l)) { if ($cur.Id) { $cur }; $cur = $null; continue }
        if ($l -match '^\s+(\S.*)$') { if ($last) { $cur.Elements[$last] += "`n" + $Matches[1].Trim() }; continue }
        if ($l -match '^(\S+)\s+(.*)$') {
            if (-not $cur.Id) { $cur.Id = $Matches[2].Trim(); continue }
            $last = $Matches[1]; $cur.Elements[$last] = $Matches[2].Trim()
        }
    }
    if ($cur -and $cur.Id) { $cur }
}

function Get-BFElement { param($Entry, [string]$Name) if ($Entry -and $Entry.Elements.ContainsKey($Name)) { return [string]$Entry.Elements[$Name] } return '' }
function Test-BFRamdiskEntry { param($Entry) return ((Get-BFElement $Entry 'device') -match '^ramdisk=' -or (Get-BFElement $Entry 'osdevice') -match '^ramdisk=') }
function Test-BFWindowsEntry { param($Entry) return ((Get-BFElement $Entry 'path') -match '\\winload\.(efi|exe)$' -and -not (Test-BFRamdiskEntry $Entry) -and (Get-BFElement $Entry 'osdevice') -match '^(partition|vhd)=') }

function Read-BFBcd {
    # State: Missing | Unreadable | Ok. Running Windows: the live system store (its file is in use).
    param($Context)
    $path = $Context.EspLetter + $(if ($Context.Firmware -eq 'UEFI') { ':\EFI\Microsoft\Boot\BCD' } else { ':\Boot\BCD' })
    $store = @()
    if (-not $Context.Online) { $store = @('/store', $path) }
    $b = [pscustomobject]@{ State = 'Missing'; Path = $path; StoreArgs = $store; Entries = @(); DefaultId = ''; Default = $null }
    if (-not (Test-BFFile $path)) { return $b }
    $r = Invoke-BFTool -Tool 'bcdedit' -Arguments ($store + @('/enum', 'all', '/v'))
    if (-not $r.Found) { throw 'bcdedit.exe is not available in this environment.' }
    $b.Entries = @(ConvertFrom-BFBcdText $r.Output)
    if ($r.ExitCode -ne 0 -or $b.Entries.Count -eq 0) { $b.State = 'Unreadable'; $b.Entries = @(); return $b }
    $b.State = 'Ok'
    $mgr = @($b.Entries | Where-Object { $_.Id -eq $script:BootMgrId }) | Select-Object -First 1
    $b.DefaultId = Get-BFElement $mgr 'default'
    if ($b.DefaultId) { $b.Default = @($b.Entries | Where-Object { $_.Id -eq $b.DefaultId }) | Select-Object -First 1 }
    return $b
}

function Find-BFWindowsEntry {
    # The entry that should be the default: the target's own, else the only other Windows entry.
    param($Context)
    $all = @($Context.Bcd.Entries | Where-Object { Test-BFWindowsEntry $_ })
    $own = @($all | Where-Object { (Get-BFElement $_ 'osdevice') -eq ('partition=' + $Context.Target + ':') })
    if ($own.Count -gt 0) { return $own[0] }
    if ($all.Count -eq 1) { return $all[0] }
    return $null
}

function Get-BFFlagsEntry {
    # The entry whose Safe Mode flags belong to the target, for the findings and for step 3: the
    # default; if that starts recovery, the one step 3 makes the default; if it starts another
    # Windows, the target's own, or none, because the other install's flags are left alone.
    param($Context)
    $d = $Context.Bcd.Default
    if (Test-BFRamdiskEntry $d) { return (Find-BFWindowsEntry $Context) }
    if ((Get-BFElement $d 'device') -notmatch '^(partition|vhd|file|locate)=' -or (Get-BFElement $d 'osdevice') -notmatch '^partition=([A-Za-z]):$' -or $Matches[1] -eq $Context.Target) { return $d }
    $e = Find-BFWindowsEntry $Context
    if ((Get-BFElement $e 'osdevice') -eq ('partition=' + $Context.Target + ':')) { return $e }
    return $null
}

# =========================================================================================
# Findings
# =========================================================================================

function New-BFFinding {
    # RepairStep: the step number that addresses it, or '' when no step does.
    param([string]$Id, [ValidateSet('Error', 'Warning', 'Info')][string]$Severity, [string]$Title, [string]$Evidence = '', [string]$RepairStep = '')
    return [pscustomobject]@{ Id = $Id; Severity = $Severity; Title = $Title; Evidence = $Evidence; RepairStep = $RepairStep }
}

function Get-BFBootFindings {
    # Firmware, disk, system partition, boot files and BCD. Fills Layout, SystemPartition and Bcd.
    param($Context)
    $fw = $Context.Firmware; $w = $Context.Target
    if (-not $Context.Elevated) { New-BFFinding 'BOOT_NOT_CHECKED' 'Warning' 'Boot files and BCD were not checked: that needs administrator rights.'; return }
    if ($fw -eq 'Unknown') { New-BFFinding 'FIRMWARE_UNKNOWN' 'Error' 'It could not be determined whether this PC started in UEFI or in BIOS mode, so boot files are left alone.'; return }
    try { $Context.Layout = Get-BFDiskLayout $w }
    catch { New-BFFinding 'LAYOUT_UNKNOWN' 'Error' 'The partitions of the Windows disk could not be read, so boot files are left alone.' $_.Exception.Message; return }
    $lay = $Context.Layout
    $where = 'disk ' + $lay.DiskNumber + ', ' + $lay.Style + ', read with ' + $lay.Source
    if ($lay.Style -notin 'GPT', 'MBR') { New-BFFinding 'LAYOUT_UNKNOWN' 'Error' 'The Windows disk is neither GPT nor MBR.' $where; return }
    if (($fw -eq 'UEFI') -ne ($lay.Style -eq 'GPT')) {
        $fix = $(if ($Context.IsPE) { 'Most often the recovery stick was started in the wrong mode: restart it and pick the ' + $(if ($lay.Style -eq 'GPT') { 'UEFI' } else { 'BIOS/legacy' }) + ' entry for it in the boot menu.' } else { 'Check the boot mode in the firmware setup.' })
        New-BFFinding 'FIRMWARE_DISK_MISMATCH' 'Error' ('The PC was started in ' + $fw + ' mode but the Windows disk is ' + $lay.Style + '. ' + $fix + ' Boot files are left alone until they match.') $where
        return
    }
    $what = $(if ($fw -eq 'UEFI') { 'EFI system partition' } else { 'active partition' })
    if ($lay.System.Count -eq 0) { New-BFFinding 'SYSTEM_PARTITION_MISSING' 'Error' ('There is no ' + $what + ' on the Windows disk. BootFix never creates or formats partitions.') $where; return }
    if ($lay.System.Count -gt 1) { New-BFFinding 'SYSTEM_PARTITION_AMBIGUOUS' 'Error' ('The Windows disk has more than one ' + $what + ' (partitions ' + (@($lay.System | ForEach-Object { $_.Number }) -join ', ') + '), so BootFix does not choose one.') $where; return }
    $Context.SystemPartition = $lay.System[0]
    try { Mount-BFSystemPartition $Context }
    catch { New-BFFinding 'SYSTEM_PARTITION_UNREADABLE' 'Error' ('The ' + $what + ' could not be opened.') $_.Exception.Message; return }
    $s = $Context.EspLetter
    $facts = Get-BFVolumeFacts $s
    $where = 'disk ' + $lay.DiskNumber + ' partition ' + $Context.SystemPartition.Number + ', ' + $facts.Format + ', ' + [Math]::Floor($facts.Free / 1MB) + ' MB free'
    if (-not $facts.Ready -or ($fw -eq 'UEFI' -and $facts.Format -notmatch '^FAT')) {
        New-BFFinding 'SYSTEM_PARTITION_BAD_FILESYSTEM' 'Error' ('The ' + $what + ' has no usable file system. Repairing that means formatting it, which BootFix never does.') $where
        return
    }
    New-BFFinding 'SYSTEM_PARTITION_OK' 'Info' ('The ' + $what + ' was found on the Windows disk.') $where
    if ($facts.Free -lt 10MB) { New-BFFinding 'SYSTEM_PARTITION_LOW_SPACE' 'Warning' ('The ' + $what + ' is almost full, so rebuilding boot files may fail.') $where }

    $mgr = $s + $(if ($fw -eq 'UEFI') { ':\EFI\Microsoft\Boot\bootmgfw.efi' } else { ':\bootmgr' })
    if ((Get-BFFileSize $mgr) -le 0) { New-BFFinding 'BOOTMGR_MISSING' 'Error' 'The Windows boot manager file is missing or empty.' $mgr '2' }

    $Context.Bcd = Read-BFBcd $Context
    $bcd = $Context.Bcd
    if ($bcd.State -eq 'Missing') { New-BFFinding 'BCD_MISSING' 'Error' 'The boot configuration (BCD) is missing.' $bcd.Path '2'; return }
    if ($bcd.State -eq 'Unreadable') { New-BFFinding 'BCD_UNREADABLE' 'Error' 'The boot configuration (BCD) is there but cannot be read.' $bcd.Path '2'; return }
    $d = $bcd.Default
    if (-not $d) { New-BFFinding 'BCD_DEFAULT_MISSING' 'Error' 'The boot configuration has no usable default entry.' ('default=' + $bcd.DefaultId) '2'; return }
    $entry = Get-BFFlagsEntry $Context
    if (Test-BFRamdiskEntry $d) {
        New-BFFinding 'BCD_DEFAULT_IS_WINRE' 'Error' 'The PC starts the recovery environment instead of Windows, because recovery is the default boot entry.' ($d.Id + ' ' + (Get-BFElement $d 'device')) $(if ($entry) { '3' } else { '2' })
        if (-not $entry) { return }
    } else {
        $path = Get-BFElement $d 'path'; $osdev = Get-BFElement $d 'osdevice'; $dev = Get-BFElement $d 'device'
        $ev = $d.Id + ' device=' + $dev + ' osdevice=' + $osdev + ' path=' + $path
        # bcdedit prints a translated "unknown" for a partition that is gone; a good one always has type=.
        $good = '^(partition|vhd|file|locate)='
        if ($dev -notmatch $good -or $osdev -notmatch $good) { New-BFFinding 'BCD_DEFAULT_DEVICE_UNRESOLVED' 'Error' 'The default boot entry points to a partition that is not there.' $ev '2' }
        elseif ($osdev -match '^partition=([A-Za-z]):$' -and $Matches[1] -ne $w) { New-BFFinding 'BCD_DEFAULT_OTHER_WINDOWS' 'Info' ('The default boot entry starts another Windows, on ' + $Matches[1] + ':.') $ev }
        elseif ($osdev -eq ('partition=' + $w + ':')) {
            if (-not $path -or (Get-BFFileSize ($w + ':' + $path)) -le 0) { New-BFFinding 'BCD_DEFAULT_FILE_MISSING' 'Error' 'The file the default boot entry starts is missing or empty.' $ev '2' }
            elseif (($path -match '\.exe$') -eq ($fw -eq 'UEFI')) { New-BFFinding 'BCD_DEFAULT_WRONG_LOADER' 'Error' ('The default boot entry uses a loader that does not work in ' + $fw + ' mode.') $ev '2' }
        }
        else { New-BFFinding 'BCD_DEFAULT_NO_LETTER' 'Info' 'The default boot entry points to a partition without a drive letter here; its file was not checked.' $ev }
    }
    $sb = Get-BFElement $entry 'safeboot'
    if ($sb) { New-BFFinding 'BCD_SAFEBOOT' 'Warning' 'Windows is set to start in Safe Mode every time.' ($entry.Id + ' safeboot=' + $sb) '3' }
    if ((Get-BFElement $entry 'safebootalternateshell')) { New-BFFinding 'BCD_SAFEBOOT_ALTSHELL' 'Warning' 'Windows is set to start in Safe Mode with a command prompt every time.' $entry.Id '3' }
}

function Get-BFFileFindings {
    param($Context)
    $w = $Context.Target
    $files = @('Windows\System32\ntoskrnl.exe', 'Windows\System32\hal.dll')
    if ($Context.Firmware -ne 'BIOS') { $files += 'Windows\System32\winload.efi' }
    if ($Context.Firmware -ne 'UEFI') { $files += 'Windows\System32\winload.exe' }
    foreach ($f in $files) {
        if ((Get-BFFileSize ($w + ':\' + $f)) -le 0) { New-BFFinding 'FILE_MISSING' 'Error' 'A file Windows needs to start is missing or empty.' ($w + ':\' + $f) '6' }
    }
    # A running Windows has its registry loaded, and its files cannot be looked at.
    if ($Context.Online) { return }
    foreach ($h in 'SYSTEM', 'SOFTWARE') {
        $p = $w + ':\Windows\System32\config\' + $h
        $bad = (Get-BFFileSize $p) -le 0
        if (-not $bad) {
            $buf = New-Object byte[] 4
            try {
                $fs = [IO.File]::Open((Resolve-BFPath $p), 'Open', 'Read', 'ReadWrite')
                try { $null = $fs.Read($buf, 0, 4) } finally { $fs.Dispose() }
                $bad = [Text.Encoding]::ASCII.GetString($buf) -ne 'regf'
            } catch { New-BFFinding 'HIVE_NOT_READABLE' 'Warning' ('The ' + $h + ' registry file could not be opened.') $_.Exception.Message; continue }
        }
        if ($bad) { New-BFFinding 'HIVE_DAMAGED' 'Error' ('The ' + $h + ' registry file is missing, empty or not a registry file. BootFix has no repair for this; restore it from a backup or a restore point.') $p }
    }
}

function Get-BFServicingFindings {
    param($Context)
    $xml = $Context.Target + ':\Windows\WinSxS\pending.xml'
    $ev = @()
    if (Test-BFFile $xml) { $ev += $xml }
    try {
        # Its output is a list of marks, so nothing else may be written to the pipeline in there.
        $ev += @(Invoke-BFWithHive -Context $Context -Hive 'SOFTWARE' -Script {
                param($root)
                foreach ($k in 'RebootPending', 'PackagesPending') {
                    if (Test-BFRegKey ($root + '\Microsoft\Windows\CurrentVersion\Component Based Servicing\' + $k)) { 'Component Based Servicing\' + $k }
                }
            })
    } catch { New-BFFinding 'SERVICING_NOT_CHECKED' 'Info' 'The update state in the registry could not be read.' $_.Exception.Message }
    if ($ev.Count -eq 0) { return }
    if ($Context.Online) { New-BFFinding 'SERVICING_PENDING' 'Info' 'An update is waiting for a restart. That is normal on a running Windows.' ($ev -join '; ') }
    else { New-BFFinding 'SERVICING_PENDING' 'Warning' 'An update is half installed. If Windows stopped starting after an update, undoing it can help.' ($ev -join '; ') '4' }
}

function Get-BFStorageState {
    # Start value and StartOverride of each storage service, from the active control set.
    param($Context)
    Invoke-BFWithHive -Context $Context -Hive 'SYSTEM' -Script {
        param($root)
        $n = Get-BFRegDword -Key ($root + '\Select') -Name 'Current'
        if ($null -eq $n) { throw 'The active control set (Select\Current) could not be read.' }
        $set = 'ControlSet{0:000}' -f [int]$n
        foreach ($svc in ($script:InboxStorage + $script:IntelStorage)) {
            $key = $set + '\Services\' + $svc
            $start = Get-BFRegDword -Key ($root + '\' + $key) -Name 'Start'
            if ($null -eq $start) { continue }
            $over = @(Get-BFRegValues -Key ($root + '\' + $key + '\StartOverride') | Where-Object { $_.Type -eq 'REG_DWORD' })
            [pscustomobject]@{
                Service = $svc; Key = $key; Start = [int]$start; Inbox = ($script:InboxStorage -contains $svc)
                Overridden = (@($over | Where-Object { $_.Data -ne '0x0' }).Count -gt 0)
                OverrideText = (@($over | ForEach-Object { $_.Name + '=' + $_.Data }) -join ', ')
            }
        }
    }
}

function Get-BFStorageFindings {
    param($Context)
    try { $state = @(Get-BFStorageState $Context) }
    catch { New-BFFinding 'STORAGE_NOT_CHECKED' 'Info' 'The storage driver settings could not be read.' $_.Exception.Message; return }
    foreach ($s in $state) {
        $ev = $s.Key + ' Start=' + $s.Start + $(if ($s.OverrideText) { ' StartOverride: ' + $s.OverrideText } else { '' })
        if (-not $s.Inbox) { New-BFFinding 'STORAGE_INTEL_DRIVER' 'Info' ('Intel storage driver ' + $s.Service + ' is installed.') $ev; continue }
        if ($s.Start -ne 0) { New-BFFinding 'STORAGE_NOT_BOOT_START' 'Warning' ('Windows storage driver ' + $s.Service + ' is not set to load at startup.') $ev '5' }
        # Windows itself sets StartOverride for the controller type a PC does not use, so on its own
        # this is not a fault. It matters when the controller mode or the disk type has changed.
        elseif ($s.Overridden) { New-BFFinding 'STORAGE_STARTOVERRIDE' 'Info' ('Windows storage driver ' + $s.Service + ' is held back by a StartOverride. Normal when the PC does not use it; a cause of stop code 0x7B after a change between RAID/VMD and AHCI/NVMe.') $ev '5' }
    }
}

function Get-BFBootLogFindings {
    param($Context)
    $p = $Context.Target + ':\Windows\ntbtlog.txt'
    if (-not (Test-BFFile $p)) { return }
    $failed = @()
    try {
        # ENGLISH TEXT, or the BOOTLOG_ tokens newer builds write. The file collects many startups;
        # any other text is the heading of the next one, so only the last startup is kept.
        foreach ($l in ([IO.File]::ReadAllText((Resolve-BFPath $p)) -split "`r?`n")) {
            if ([string]::IsNullOrWhiteSpace($l)) { continue }
            if ($l -match '^\s*(?:Did not load driver|BOOTLOG_NOT_LOADED)\s+(.+?)\s*$') { $failed += $Matches[1] }
            elseif ($l -notmatch '^\s*(?:Loaded driver|BOOTLOG_LOADED)\s') { $failed = @() }
        }
    } catch { New-BFFinding 'BOOTLOG_NOT_READABLE' 'Info' 'ntbtlog.txt could not be read.' $_.Exception.Message; return }
    $failed = @($failed | Select-Object -Unique)
    $disk = @($failed | Where-Object { $_ -match '(?i)(stornvme|storahci|iastor\w*|vmd|disk|partmgr|volmgr|ntfs|fvevol)(\.sys)?$' })
    if ($disk.Count -gt 0) { New-BFFinding 'BOOTLOG_STORAGE_DRIVER' 'Warning' 'The last boot log shows a storage driver that did not load.' ($disk -join '; ') '5' }
    if ($failed.Count -gt $disk.Count) { New-BFFinding 'BOOTLOG_DRIVERS' 'Info' ('The last boot log lists ' + $failed.Count + ' drivers that did not load. Most of them are harmless.') ((@($failed | Select-Object -First 10)) -join '; ') }
}

function Test-BFBitLockerOn {
    # Exit 0 = protection on, in every language.
    param($Context)
    $r = Invoke-BFTool -Tool 'manage-bde' -Arguments @('-status', ($Context.Target + ':'), '-ProtectionAsErrorLevel')
    return ($r.Found -and $r.ExitCode -eq 0)
}

function Get-BFVolumeFindings {
    param($Context)
    $w = $Context.Target + ':'
    # ENGLISH TEXT: fsutil has no documented exit code for this.
    $t = (Invoke-BFTool -Tool 'fsutil' -Arguments @('dirty', 'query', $w)).Output -join ' '
    if ($t -match 'is NOT Dirty') { }
    elseif ($t -match 'is Dirty') { New-BFFinding 'VOLUME_DIRTY' 'Warning' ('Windows has marked ' + $w + ' for a disk check.') $w '7' }
    else { New-BFFinding 'VOLUME_NOT_CHECKED' 'Info' ('It could not be read whether ' + $w + ' is marked for a disk check.') }
    if (Test-BFBitLockerOn $Context) { New-BFFinding 'BITLOCKER_ON' 'Info' ('BitLocker protects ' + $w + '. After a boot repair Windows can ask for the recovery key, so have it at hand.') $w }
}

function Get-BFLockedFindings {
    param([bool]$NoWindows)
    foreach ($l in @(Get-BFLockedLetters)) {
        New-BFFinding 'BITLOCKER_LOCKED' $(if ($NoWindows) { 'Error' } else { 'Info' }) ('Drive ' + $l + ': is locked by BitLocker. If Windows is on it, unlock it yourself in a command prompt and run the check again: manage-bde -unlock ' + $l + ': -RecoveryPassword <key>') ($l + ':')
    }
}

function Invoke-BFDiagnosis {
    # Read-only. All findings for the chosen target, or for "no target".
    param($Context)
    if (-not $Context.Target) {
        New-BFFinding 'NO_WINDOWS' 'Error' 'No Windows was found on any drive letter.' ('letters checked: ' + (@(Get-BFUsedLetters) -join ' '))
        Get-BFLockedFindings $true
        return
    }
    if (-not $Context.Online) { Get-BFLockedFindings $false }
    Get-BFVolumeFindings $Context
    Get-BFBootFindings $Context
    Get-BFFileFindings $Context
    Get-BFServicingFindings $Context
    Get-BFStorageFindings $Context
    Get-BFBootLogFindings $Context
}

function Save-BFFindings {
    # findings.json + report.txt (or findings-after.json + report-after.txt). Returns the exit code.
    param($Context, $Findings, [string]$Suffix = '')
    $Findings = @($Findings)
    $sorted = @(foreach ($sev in 'Error', 'Warning', 'Info') { $Findings | Where-Object { $_.Severity -eq $sev } })
    $bad = @($sorted | Where-Object { $_.Severity -ne 'Info' })
    $doc = [ordered]@{
        SchemaVersion = 1; Created = (Get-Date).ToString('s')
        Environment = $(if ($Context.IsPE) { 'Recovery' } else { 'RunningWindows' }); Firmware = $Context.Firmware
        Disk = $(if ($Context.Layout) { $Context.Layout.DiskNumber } else { $null }); DiskStyle = $(if ($Context.Layout) { $Context.Layout.Style } else { $null })
        Target = $Context.Target; Installs = @($Context.Installs | ForEach-Object { $_.Text }); Findings = $sorted
    }
    [IO.File]::WriteAllText((Resolve-BFPath (Join-BFPath $Context.RunDir ('findings' + $Suffix + '.json'))), ($doc | ConvertTo-Json -Depth 5))
    $t = @('BootFix report', ('Created:      ' + $doc.Created), ('Environment:  ' + $(if ($Context.IsPE) { 'recovery environment' } else { 'running Windows' })),
        ('Firmware:     ' + $Context.Firmware), ('Windows:      ' + $(if ($Context.Target) { @($Context.Installs | Where-Object { $_.Letter -eq $Context.Target })[0].Text } else { 'none selected' })), '')
    $t += $(if ($bad.Count -eq 0) { 'No problems found.' } else { [string]$bad.Count + ' problem(s) found.' })
    $open = @($sorted | Where-Object { $_.Id -like '*_NOT_CHECKED' }).Count
    if ($open -gt 0) { $t += [string]$open + ' check(s) could not be done; see below.' }
    foreach ($f in $sorted) {
        $t += ''
        $t += '[' + $f.Severity.ToUpperInvariant() + '] ' + $f.Title
        if ($f.Evidence) { $t += '    Evidence: ' + $f.Evidence }
        if ($f.RepairStep) { $t += '    Repair:   step ' + $f.RepairStep }
        $t += '    ID:       ' + $f.Id
    }
    [IO.File]::WriteAllText((Resolve-BFPath (Join-BFPath $Context.RunDir ('report' + $Suffix + '.txt'))), ($t -join "`r`n") + "`r`n")
    foreach ($l in $t) { Write-BFLine $l }
    if ($bad.Count -gt 0) { return $script:Exit.Findings }
    return $script:Exit.Ok
}

# =========================================================================================
# Plans
# =========================================================================================
# A plan: Status 'Ready' (needs approval) | 'NotNeeded' | 'Blocked', Message, Actions, Notes, Verify.
# An action is one of
#   Tool   Tool, Arguments      run through Invoke-BFTool; OkCodes
#   Copy   From, To             backup; never overwrites
#   Rename From, To
# Optional      a failure is a warning and the plan goes on
# Continue      a failure fails the step, but the next actions still run (independent repairs)
# Undo          an action that must run later if this one worked; it runs in the finally block
#               unless an action with IsUndo has already done it

function New-BFPlan {
    param([string]$Status, [string]$Message = '', $Actions = @(), $Notes = @(), $Verify = $null)
    return [pscustomobject]@{ Status = $Status; Message = $Message; Actions = @($Actions); Notes = @($Notes); Verify = $Verify }
}

function New-BFAction {
    param([ValidateSet('Tool', 'Copy', 'Rename')][string]$Kind, [string]$Tool = '', [string[]]$Arguments, [string]$From = '', [string]$To = '',
        [int[]]$OkCodes = @(0), [switch]$Optional, [switch]$Continue, $Undo = $null, [switch]$IsUndo)
    return [pscustomobject]@{ Kind = $Kind; Tool = $Tool; Arguments = $Arguments; From = $From; To = $To; OkCodes = $OkCodes
        Optional = [bool]$Optional; Continue = [bool]$Continue; Undo = $Undo; IsUndo = [bool]$IsUndo }
}

function Format-BFAction {
    param($Action)
    if ($Action.Kind -eq 'Tool') { return (Format-BFCommand $Action.Tool $Action.Arguments $null) }
    return $Action.Kind.ToLowerInvariant() + ' ' + (ConvertTo-BFArg $Action.From) + ' -> ' + (ConvertTo-BFArg $Action.To)
}

function Get-BFBlocker {
    # Why boot files and BCD cannot be touched, or ''.
    param($Context, $Findings)
    if ($Context.Bcd) { return '' }
    $e = @($Findings | Where-Object { $_.Severity -eq 'Error' }) | Select-Object -First 1
    if ($e) { return $e.Title }
    return 'The system partition could not be checked.'
}

function Get-BFBackupActions {
    # Running Windows: "bcdedit /export" (the store file is in use, a file copy may fail). Offline:
    # a file copy, because /export works on the system store of the running system only.
    param($Context)
    $b = $Context.Bcd
    if ($b.State -eq 'Missing') { return }
    if ($Context.Online) { New-BFAction Tool -Tool 'bcdedit' -Arguments @('/export', (Join-BFPath $Context.RunDir ('BCD-export-' + $Context.Name + '.bak'))) }
    New-BFAction Copy -From $b.Path -To (Join-BFPath $Context.RunDir ('BCD-file-' + $Context.Name + '.bak')) -Optional:$Context.Online
}

function New-BFRebuildPlan {
    # Step 2.
    param($Context, [switch]$Anyway)
    $found = @(Get-BFBootFindings $Context)
    $block = Get-BFBlocker $Context $found
    if ($block) { return (New-BFPlan 'Blocked' $block) }
    $mine = @($found | Where-Object { $_.RepairStep -eq '2' })
    if ($mine.Count -eq 0 -and -not $Anyway) { return (New-BFPlan 'NotNeeded' 'The boot files and the boot configuration look right. Nothing to rebuild.') }
    $w = $Context.Target; $s = $Context.EspLetter; $b = $Context.Bcd
    $act = @(Get-BFBackupActions $Context)
    if ($b.State -eq 'Unreadable') { $act += New-BFAction Rename -From $b.Path -To ($b.Path + '.bootfix-' + (Get-Date).ToString('yyyyMMdd-HHmmss') + '.bak') }
    $act += New-BFAction Tool -Tool 'bcdboot' -Arguments @(($w + ':\Windows'), '/s', ($s + ':'), '/f', $Context.Firmware)
    $notes = @($mine | ForEach-Object { 'Reason: ' + $_.Title })
    $notes += 'This recreates the start entry of this Windows. Custom settings on the old entry are not kept.'
    if (Test-BFBitLockerOn $Context) { $notes += 'BitLocker protects ' + $w + ':. After this change Windows can ask for the recovery key at the next start; have it at hand.' }
    if ($Context.Firmware -eq 'BIOS') {
        if (Find-BFTool 'bootsect') { $act += New-BFAction Tool -Tool 'bootsect' -Arguments @('/nt60', ($s + ':'), '/mbr') }
        else { $notes += 'bootsect.exe is not available here, so the boot code in the MBR is not rewritten. If the PC still does not start, run bootsect /nt60 <drive>: /mbr from Windows install media.' }
    } else { $notes += 'bcdboot /s does not add a "Windows Boot Manager" entry to the firmware. If the PC still skips this disk, choose the disk in the firmware boot menu.' }
    $notes += 'If automatic recovery is missing afterwards, run "reagentc /enable" in Windows.'
    return (New-BFPlan 'Ready' '' $act $notes {
            param($Context)
            $after = @(Get-BFBootFindings $Context | Where-Object { $_.RepairStep -eq '2' })
            if ($null -eq $Context.Bcd -or $Context.Bcd.State -ne 'Ok') { return 'The new boot configuration cannot be read back.' }
            if ($after.Count -gt 0) { return 'Still wrong after the rebuild: ' + $after[0].Title }
            if ((Get-BFElement $Context.Bcd.Default 'osdevice') -ne ('partition=' + $Context.Target + ':')) { return 'The default boot entry does not point to ' + $Context.Target + ':.' }
            return ''
        })
}

function New-BFFlagsPlan {
    # Step 3.
    param($Context)
    $found = @(Get-BFBootFindings $Context)
    $block = Get-BFBlocker $Context $found
    if ($block) { return (New-BFPlan 'Blocked' $block) }
    $mine = @($found | Where-Object { $_.RepairStep -eq '3' })
    if ($mine.Count -eq 0) { return (New-BFPlan 'NotNeeded' 'No Safe Mode flag is set and recovery is not the default. Nothing to change.') }
    $b = $Context.Bcd; $act = @(Get-BFBackupActions $Context); $entry = Get-BFFlagsEntry $Context
    if (Test-BFRamdiskEntry $b.Default) {
        $act += New-BFAction Tool -Tool 'bcdedit' -Arguments ($b.StoreArgs + @('/default', $entry.Id))
    }
    foreach ($e in 'safeboot', 'safebootalternateshell') {
        if (Get-BFElement $entry $e) { $act += New-BFAction Tool -Tool 'bcdedit' -Arguments ($b.StoreArgs + @('/deletevalue', $entry.Id, $e)) }
    }
    return (New-BFPlan 'Ready' '' $act @($mine | ForEach-Object { 'Reason: ' + $_.Title }) {
            param($Context)
            $after = @(Get-BFBootFindings $Context | Where-Object { $_.RepairStep -eq '3' })
            if ($null -eq $Context.Bcd -or $Context.Bcd.State -ne 'Ok') { return 'The boot configuration cannot be read back.' }
            if ($after.Count -gt 0) { return 'Still set: ' + $after[0].Title }
            return ''
        })
}

function New-BFServicingPlan {
    # Step 4. Microsoft: /RevertPendingActions is not supported on a running Windows.
    param($Context)
    $f = @(Get-BFServicingFindings $Context | Where-Object { $_.Id -eq 'SERVICING_PENDING' })
    if ($f.Count -eq 0) { return (New-BFPlan 'NotNeeded' 'No half-installed update was found. Nothing to undo.') }
    if ($Context.Online) { return (New-BFPlan 'NotNeeded' 'An update is waiting for a restart, which is normal here. Undoing it works only from the recovery environment.') }
    $w = $Context.Target; $act = @()
    $xml = $w + ':\Windows\WinSxS\pending.xml'
    if (Test-BFFile $xml) { $act += New-BFAction Copy -From $xml -To (Join-BFPath $Context.RunDir 'pending.xml.bak') }
    $act += New-BFAction Tool -Tool 'dism' -Arguments (@(('/Image:' + $w + ':\'), '/Cleanup-Image', '/RevertPendingActions') + @(Get-BFScratchArgs $Context))
    return (New-BFPlan 'Ready' '' $act @('Reason: ' + $f[0].Title, 'The update is undone at the next start of Windows, which can take long. Do not switch the PC off then.'))
}

function New-BFStoragePlan {
    # Step 5.
    param($Context, [string]$DriverFolder = '')
    if ($Context.Online) { return (New-BFPlan 'NotNeeded' 'This Windows is running, so its storage driver works. This step is for a Windows that does not start, from the recovery environment.') }
    $w = $Context.Target
    if ($DriverFolder) {
        $dir = Resolve-BFPath $DriverFolder
        if (-not [IO.Directory]::Exists($dir)) { return (New-BFPlan 'Blocked' ('The driver folder does not exist: ' + $DriverFolder)) }
        if (@([IO.Directory]::GetFiles($dir, '*.inf', 'AllDirectories')).Count -eq 0) { return (New-BFPlan 'Blocked' ('There is no .inf file in the driver folder: ' + $DriverFolder + '. Unpack the driver first.')) }
    }
    $change = @(Get-BFStorageState $Context | Where-Object { $_.Inbox -and ($_.Start -ne 0 -or $_.Overridden) })
    if ($change.Count -eq 0 -and -not $DriverFolder) { return (New-BFPlan 'NotNeeded' 'The Windows NVMe and AHCI drivers already load at startup, and no driver folder was given. Nothing to change.') }
    $act = @(); $notes = @()
    $hive = $w + ':\Windows\System32\config\SYSTEM'
    foreach ($ext in '', '.LOG1', '.LOG2') { if (Test-BFFile ($hive + $ext)) { $act += New-BFAction Copy -From ($hive + $ext) -To (Join-BFPath $Context.RunDir ('SYSTEM' + $ext + '.bak')) } }
    if ($change.Count -gt 0) {
        $key = 'HKLM\BootFix_' + [guid]::NewGuid().ToString('N').Substring(0, 8)
        $unload = New-BFAction Tool -Tool 'reg' -Arguments @('unload', $key) -IsUndo
        $act += New-BFAction Tool -Tool 'reg' -Arguments @('load', $key, $hive) -Undo $unload
        foreach ($s in $change) {
            $notes += 'Reason: ' + $s.Service + ' has Start=' + $s.Start + $(if ($s.Overridden) { ' and StartOverride ' + $s.OverrideText } else { '' })
            if ($s.Start -ne 0) { $act += New-BFAction Tool -Tool 'reg' -Arguments @('add', ($key + '\' + $s.Key), '/v', 'Start', '/t', 'REG_DWORD', '/d', '0', '/f') }
            if ($s.Overridden) { $act += New-BFAction Tool -Tool 'reg' -Arguments @('delete', ($key + '\' + $s.Key + '\StartOverride'), '/f') }
        }
        $act += $unload
    }
    if ($DriverFolder) {
        $act += New-BFAction Tool -Tool 'dism' -Arguments (@(('/Image:' + $w + ':\'), '/Add-Driver', ('/Driver:' + $DriverFolder), '/Recurse') + @(Get-BFScratchArgs $Context))
        $notes += 'Unsigned drivers are refused by DISM and are not forced.'
    }
    return (New-BFPlan 'Ready' '' $act $notes)
}

function New-BFFilesPlan {
    # Step 6. DISM repairs the component store that sfc copies from, so it goes first.
    param($Context, [switch]$Anyway, [switch]$RestoreHealth, [string]$Source = '')
    $w = $Context.Target
    $f = @(Get-BFFileFindings $Context | Where-Object { $_.RepairStep -eq '6' })
    if ($f.Count -eq 0 -and -not $Anyway) { return (New-BFPlan 'NotNeeded' 'The files Windows needs to start are there, and no full check was asked for.') }
    $act = @(); $notes = @($f | ForEach-Object { 'Reason: missing or empty: ' + $_.Evidence })
    if ($Source -and $Source -notmatch '^(wim|esd):' -and -not (Test-Path -LiteralPath (Resolve-BFPath $Source))) { return (New-BFPlan 'Blocked' ('The repair source does not exist: ' + $Source)) }
    if ($RestoreHealth) {
        $src = @(); if ($Source) { $src = @(('/Source:' + $Source), '/LimitAccess') }
        if ($Context.Online) { $act += New-BFAction Tool -Tool 'dism' -Arguments (@('/Online', '/Cleanup-Image', '/RestoreHealth') + $src) -Continue }
        elseif ($Source) { $act += New-BFAction Tool -Tool 'dism' -Arguments (@(('/Image:' + $w + ':\'), '/Cleanup-Image', '/RestoreHealth') + $src + @(Get-BFScratchArgs $Context)) -Continue }
        else { $notes += 'DISM RestoreHealth is left out: from the recovery environment it needs a repair source.' }
    }
    if ($Context.Online) { $act += New-BFAction Tool -Tool 'sfc' -Arguments @('/scannow') }
    else { $act += New-BFAction Tool -Tool 'sfc' -Arguments @('/scannow', ('/offbootdir=' + $w + ':\'), ('/offwindir=' + $w + ':\Windows')) }
    $notes += 'No backup is made: these tools only put back Microsoft''s own files. This can take an hour.'
    return (New-BFPlan 'Ready' '' $act $notes)
}

function New-BFDiskPlan {
    # Step 7.
    param($Context, [switch]$Anyway)
    $w = $Context.Target + ':'
    $dirty = @(Get-BFVolumeFindings $Context | Where-Object { $_.Id -eq 'VOLUME_DIRTY' }).Count -gt 0
    if (-not $dirty -and -not $Anyway) { return (New-BFPlan 'NotNeeded' ($w + ' is not marked for a disk check, and none was asked for.')) }
    if ($Context.Online) { return (New-BFPlan 'Blocked' ('Windows is running from ' + $w + ', so it can only be checked while starting. To plan that, run "chkdsk ' + $w + ' /f" in an administrator command prompt, answer Y and restart.')) }
    # chkdsk: 0 no errors, 1 fixed, 2 cleanup done, 3 could not check or fix.
    return (New-BFPlan 'Ready' '' @(New-BFAction Tool -Tool 'chkdsk' -Arguments @($w, '/f') -OkCodes 0, 1, 2) @('There is no undo for a disk check. If the disk is failing, copy the data off it first.'))
}

function Show-BFPlan {
    param($Context, $Plan)
    Write-BFLine ('Windows on ' + $Context.Target + ':. These actions would run, in this order:')
    $i = 0
    foreach ($a in $Plan.Actions) { $i++; Write-BFLine ('  ' + $i + '. ' + (Format-BFAction $a)) }
    if ($Context.TempLetter) { Write-BFLine ('  ' + $Context.TempLetter + ': is a temporary letter for the system partition and is removed at the end.') }
    foreach ($n in $Plan.Notes) { Write-BFLine ('  - ' + $n) }
    Write-BFLine ('  Backups and logs: ' + $Context.RunDir)
}

function Invoke-BFAction {
    # '' when it worked, else what went wrong.
    param($Action)
    Write-BFLine ('> ' + (Format-BFAction $Action))
    if ($Action.Kind -eq 'Tool') {
        $r = Invoke-BFTool -Tool $Action.Tool -Arguments $Action.Arguments -Live
        if (-not $r.Found) { return $Action.Tool + '.exe is not available in this environment.' }
        if ($Action.OkCodes -notcontains $r.ExitCode) { return $Action.Tool + ' ended with exit code ' + $r.ExitCode + '.' }
        return ''
    }
    try {
        $from = Resolve-BFPath $Action.From; $to = Resolve-BFPath $Action.To
        if ($Action.Kind -eq 'Copy') {
            # Two copies of a step in one run folder must not overwrite the first backup.
            if ([IO.File]::Exists($to)) { $to += '.' + (Get-Date).ToString('HHmmssfff') }
            [IO.File]::Copy($from, $to, $false)
            if (([IO.FileInfo]$to).Length -ne ([IO.FileInfo]$from).Length) { return 'The copy is not complete.' }
        } else { [IO.File]::Move($from, $to) }
        return ''
    } catch { return $_.Exception.Message }
}

function Invoke-BFPlan {
    # Runs a plan only when the typed answer is exactly the word. Returns the exit code.
    param($Context, $Plan, [string]$Word, [AllowNull()][AllowEmptyString()][string]$Answer)
    if ($Plan.Status -ne 'Ready') { throw 'Only a ready plan can run.' }
    if (-not $Word -or ([string]$Answer).Trim() -cne $Word) {
        $Context.Message = 'Not approved. Nothing was changed.'
        Write-BFLine $Context.Message
        return $script:Exit.Declined
    }
    Write-BFLog ('Approved with ' + $Word)
    $failure = ''; $undo = $null; $renamed = $null
    try {
        foreach ($a in $Plan.Actions) {
            $e = Invoke-BFAction $a
            if (-not $e) {
                if ($a.Undo) { $undo = $a.Undo }
                if ($a.IsUndo) { $undo = $null }
                if ($a.Kind -eq 'Rename') { $renamed = $a }
                continue
            }
            if ($a.Optional) { Write-BFLine ('  Note: ' + $e + ' This part is optional; going on.'); continue }
            Write-BFLine ('  FAILED: ' + $e)
            if (-not $failure) { $failure = $e }
            if (-not $a.Continue) { break }
        }
    } finally {
        if ($undo) {
            $e = Invoke-BFAction $undo
            if ($e) { Write-BFLine ('  WARNING: ' + $e + ' Run it by hand: ' + (Format-BFAction $undo)) }
        }
        # A store that was moved aside goes back when nothing replaced it.
        if ($failure -and $renamed -and -not (Test-BFFile $renamed.From)) { $null = Invoke-BFAction (New-BFAction Rename -From $renamed.To -To $renamed.From) }
    }
    if (-not $failure -and $Plan.Verify) {
        Write-BFLine 'Checking the result...'
        $failure = [string](& $Plan.Verify $Context)
    }
    if ($failure) { $Context.Message = 'The repair did not succeed: ' + $failure; Write-BFLine $Context.Message; return $script:Exit.Failed }
    $Context.Message = 'Done.'
    Write-BFLine $Context.Message
    return $script:Exit.Ok
}

function Skip-BFPlan {
    # A plan that will not run: says why, returns the exit code.
    param($Context, $Plan)
    $Context.Message = $Plan.Message
    Write-BFLine $Plan.Message
    if ($Plan.Status -eq 'Blocked') { return $script:Exit.Blocked }
    return $script:Exit.Ok
}

function Write-BFFailure {
    param($Context, $ErrorRecord)
    $m = 'FAILED: ' + $ErrorRecord.Exception.Message
    Write-BFLine $m
    Write-BFLog ('EXC   Type=' + $ErrorRecord.Exception.GetType().FullName + ' Id=' + $ErrorRecord.FullyQualifiedErrorId)
    if ($ErrorRecord.InvocationInfo -and $ErrorRecord.InvocationInfo.PositionMessage) {
        Write-BFLog ('POS   ' + ($ErrorRecord.InvocationInfo.PositionMessage -replace "`r?`n", ' '))
    }
    $inner = $ErrorRecord.Exception.InnerException
    while ($inner) {
        Write-BFLog ('INNER ' + $inner.GetType().FullName + ': ' + $inner.Message)
        $inner = $inner.InnerException
    }
    if ($ErrorRecord.ScriptStackTrace) { Write-BFLog ('STACK ' + ($ErrorRecord.ScriptStackTrace -replace "`r?`n", ' | ')) }
    if (-not $script:LogPath) {
        $crash = Write-BFCrashLog
        if ($crash) { Write-Host ('Log: ' + $crash) }
    } elseif ($Context -and $Context.RunDir) {
        Write-Host ('Log: ' + $script:LogPath)
    }
    if ($Context) { $Context.Message = $m }
    return $script:Exit.Failed
}

function Save-BFStepResult {
    param($Context, [int]$ExitCode)
    if (-not $Context -or -not $Context.RunDir) { return }
    $names = @{ 0 = 'Ok'; 2 = 'Failed'; 3 = 'Declined'; 4 = 'Blocked'; 10 = 'Findings' }
    Write-BFLog ('END   exit=' + $ExitCode + ' (' + [string]$names[$ExitCode] + ') message=' + $Context.Message)
    $doc = [ordered]@{ Step = $Context.Name; Target = $Context.Target; ExitCode = $ExitCode; Result = [string]$names[$ExitCode]; Message = $Context.Message; Finished = (Get-Date).ToString('s'); Commands = @($script:CommandLog.ToArray()) }
    try { [IO.File]::WriteAllText((Resolve-BFPath (Join-BFPath $Context.RunDir ($Context.Name + '.json'))), ($doc | ConvertTo-Json -Depth 4)) }
    catch {
        Write-BFLog ('Could not write ' + $Context.Name + '.json: ' + $_.Exception.Message)
        Write-Host ('Could not write the step result: ' + $_.Exception.Message)
    }
}

Export-ModuleMember -Function *-BF*
