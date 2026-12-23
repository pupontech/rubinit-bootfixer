<#
  Test-Gui.ps1 - checks for a script-gui window. Needs no admin and touches nothing outside a temp
  folder. Run it after ANY change to gui\ or to a script that asks a question:

      powershell -NoProfile -ExecutionPolicy Bypass -File tests\gui\Test-Gui.ps1

  Parts:
    A  house rules     every gui file parses, is pure ASCII, has no BOM; the launcher is CRLF
    B  catalog         every script, Ask, hook and prompt the catalog names exists; each prompt's
                       text is printed by the script itself (Write-Host -NoNewline), because
                       Read-Host's own prompt is invisible when stdin is redirected
    C  headless core   a no-newline prompt is seen and answered over stdin; closing a dialog
                       refuses; a typed word is required
    D  window          the XAML loads with every named control; the typed-word gate and the
                       colour tokens hold (-SelfTest)
    E  call parity     the real catalog against STUB step scripts, through the window's logic and
                       through engine\Run-Console.ps1: both must start the same scripts with the
                       same arguments, in the order this file states

  Exit 0 = all checks passed. Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param(
    [string]$ToolRoot = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)),
    [switch]$KeepWork
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$gui = Join-Path $ToolRoot 'gui'
$script:Failures = New-Object System.Collections.ArrayList
$script:Passes = 0
function Check {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Passes++; Write-Host ('  [pass] ' + $Message) -ForegroundColor Green }
    else { [void]$script:Failures.Add($Message); Write-Host ('  [FAIL] ' + $Message) -ForegroundColor Red }
}
$psExe = Join-Path $PSHOME 'powershell.exe'
$work = Join-Path $env:TEMP ('script-gui-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work -Force

# ---- A: house rules --------------------------------------------------------------------------------
Write-Host 'A. House rules'
$files = @(Get-ChildItem -LiteralPath $gui -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1', '.xaml', '.json' })
$files += @(Get-ChildItem -LiteralPath $ToolRoot -File -Filter 'BootFix.cmd')
foreach ($f in $files) {
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    $rel = $f.FullName.Substring($ToolRoot.TrimEnd('\').Length + 1)
    Check (@($bytes | Where-Object { $_ -gt 127 }).Count -eq 0) ($rel + ' is pure ASCII')
    Check (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) ($rel + ' has no BOM')
    if ($f.Extension -in '.ps1', '.psm1') {
        $e = $null; $t = $null
        [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$t, [ref]$e) | Out-Null
        Check (@($e).Count -eq 0) ($rel + ' parses')
    }
    if ($f.Extension -eq '.cmd') {
        $text = [Text.Encoding]::ASCII.GetString($bytes)
        Check (($text -replace "`r`n", '') -notmatch "`n") ($rel + ' has CRLF line ends only')
    }
}

# ---- B: catalog ------------------------------------------------------------------------------------
Write-Host 'B. Catalog'
Import-Module (Join-Path $gui 'Gui.Core.psm1') -Force
$toolModule = Join-Path $gui 'Gui.Tool.psm1'
if (Test-Path -LiteralPath $toolModule -PathType Leaf) { Import-Module $toolModule -Force }
$catalog = Get-GuiCatalog
$modes = @(Get-GuiModes $catalog)
Check ($modes.Count -ge 1) 'the catalog has at least one mode'
$askNames = @()
$asks = Get-GuiProp $catalog 'Asks' $null
if ($asks) { $askNames = @($asks.PSObject.Properties | ForEach-Object { $_.Name }) }
$stepIds = @{}
foreach ($step in @($catalog.Steps)) {
    $stepIds[[string]$step.Id] = $true
    foreach ($call in @($step.Calls)) {
        $s = [string](Get-GuiProp $call 'Script' '')
        Check ($s -and (Test-Path -LiteralPath (Join-Path $ToolRoot $s) -PathType Leaf)) ('step ' + $step.Id + ': script exists - ' + $s)
        $a = [string](Get-GuiProp $call 'Ask' '')
        if ($a) { Check ($askNames -contains $a) ('step ' + $step.Id + ': Ask "' + $a + '" is defined') }
        foreach ($h in 'After', 'Before') {
            $n = [string](Get-GuiProp $call $h '')
            if ($n) { Check ($null -ne (Get-GuiHook ($h + ':' + $n))) ('step ' + $step.Id + ': ' + $h + ' hook "' + $n + '" is registered (gui\Gui.Tool.psm1)') }
        }
    }
}
foreach ($m in $modes) {
    $sess = New-GuiSession -Mode $m.Name -ToolRoot $ToolRoot -RunRootBase $work
    Check ($sess.Plan.Count -ge 1) ('mode ' + $m.Name + ' runs at least one call')
}
foreach ($row in (Get-GuiPromptTable $catalog)) {
    $id = [string]$row.Id
    $buttons = @(ConvertTo-GuiItems $row.Buttons)
    Check ($buttons.Count -ge 1) ('prompt ' + $id + ' has buttons')
    $word = [string](Get-GuiProp $row 'TypeWord' '')
    if ($word) { Check (@($buttons | Where-Object { [bool](Get-GuiProp $_ 'NeedsWord' $false) }).Count -ge 1) ('prompt ' + $id + ': a button needs the typed word') }
    # Closing the dialog must never approve: Refuse may not equal what an approving button sends.
    $approving = @($buttons | Where-Object { [bool](Get-GuiProp $_ 'NeedsWord' $false) } | ForEach-Object { [string](Get-GuiProp $_ 'Send' '') })
    Check ($approving -notcontains [string](Get-GuiProp $row 'Refuse' '')) ('prompt ' + $id + ': closing the dialog does not send the approving answer')
    foreach ($needle in @(ConvertTo-GuiItems $row.Needles)) {
        foreach ($s in @(ConvertTo-GuiItems (Get-GuiProp $row 'Scripts' $null))) {
            $p = Join-Path $ToolRoot ([string]$s)
            $src = $(if (Test-Path -LiteralPath $p -PathType Leaf) { [IO.File]::ReadAllText($p) } else { '' })
            Check ($src.Contains([string]$needle)) ('prompt ' + $id + ': ' + $s + ' still contains its text')
            # The text must be printed by Write-Host (not only handed to Read-Host, which stays silent
            # when stdin is redirected).
            $printed = $false
            foreach ($line in ($src -split "`r?`n")) { if ($line.Contains([string]$needle) -and $line -match 'Write-Host' -and $line -match '-NoNewline') { $printed = $true } }
            Check $printed ('prompt ' + $id + ': ' + $s + ' prints it with Write-Host -NoNewline')
        }
    }
}

# ---- C: headless core ------------------------------------------------------------------------------
Write-Host 'C. Headless core (a prompt without a line end, answered over stdin)'
$probe = Join-Path $work 'probe.ps1'
@'
Write-Host 'working...'
Write-Host 'Really do it? [y/N]' -NoNewline
$a = Read-Host
Write-Host ('GOT=[' + $a + ']')
if ($a -eq 'y') { exit 0 } else { exit 3 }
'@ | Set-Content -LiteralPath $probe -Encoding ASCII
$probeCatalog = [pscustomobject]@{ Prompts = @([pscustomobject]@{ Id = 'P'; Needles = @('Really do it? [y/N]'); TypeWord = 'GO'; Refuse = 'n'
            Buttons = @([pscustomobject]@{ Text = 'Do it'; Send = 'y'; NeedsWord = $true }, [pscustomobject]@{ Text = 'No'; Send = 'n' }) }) }
function Invoke-Probe {
    param($ButtonIndex, [string]$Typed)
    $saved = Set-GuiConsoleEncoding
    $child = $null
    try {
        $child = Start-GuiChild -ScriptPath $probe
        $lines = @(); $seen = $false; $deadline = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $deadline) {
            $u = Update-GuiChild -Child $child
            $lines += @($u.Lines)
            if ($u.Exited) { return [pscustomobject]@{ ExitCode = $u.ExitCode; Lines = $lines; Seen = $seen } }
            $pp = Get-GuiPendingPrompt -Child $child -Catalog $probeCatalog -Call @{ Prompts = @('P') }
            if ($pp -and $pp.Kind -eq 'Known') {
                $seen = $true
                Send-GuiAnswer -Child $child -Text (Resolve-GuiPromptSend -Row $pp.Row -ButtonIndex $ButtonIndex -Typed $Typed).Send
            }
            Start-Sleep -Milliseconds 100
        }
        Stop-GuiChild $child
        return [pscustomobject]@{ ExitCode = -1; Lines = $lines; Seen = $seen }
    } finally {
        if ($child) { $child.Process.Dispose() }
        Restore-GuiConsoleEncoding $saved
    }
}
$r = Invoke-Probe -ButtonIndex 0 -Typed 'GO'
Check ($r.Seen) 'the prompt printed without a line end is recognised'
Check ($r.ExitCode -eq 0 -and (@($r.Lines) -contains 'GOT=[y]')) 'approve + the typed word sends y, received clean (no byte order mark)'
$r = Invoke-Probe -ButtonIndex 0 -Typed 'go'
Check ($r.ExitCode -eq 3) 'approve with the wrong word sends the refusing answer'
$r = Invoke-Probe -ButtonIndex $null -Typed 'GO'
Check ($r.ExitCode -eq 3) 'closing the dialog sends the refusing answer'
$r = Invoke-Probe -ButtonIndex 1 -Typed ''
Check ($r.ExitCode -eq 3) 'the refusing button sends the refusing answer'
Check ((ConvertTo-GuiArg 'C:\a b\c (1)\') -eq '"C:\a b\c (1)\\"') 'a path with spaces, parentheses and a trailing backslash is quoted correctly'

$pending = [pscustomobject]@{
    Finished = $false; Tail = 'Really do it? [y/N]'; LastOutputUtc = (Get-Date).ToUniversalTime().AddSeconds(-10)
}
$unlisted = Get-GuiPendingPrompt -Child $pending -Catalog $probeCatalog -Call @{}
Check ($unlisted.Kind -eq 'Unknown' -and $null -eq $unlisted.Row) 'a prompt on the wrong call offers no response'
$pending.Tail = 'Different wording? [Y/n]'
$unknown = Get-GuiPendingPrompt -Child $pending -Catalog $probeCatalog -Call @{ Prompts = @('P') }
Check ($unknown.Kind -eq 'Unknown' -and $null -eq $unknown.Row) 'a reworded prompt offers no response'
$row = $probeCatalog.Prompts[0]
$row.TypeWord = ''
$noWord = Resolve-GuiPromptSend -Row $row -ButtonIndex 0 -Typed ''
Check (-not $noWord.Approved -and $noWord.Send -eq 'n') 'a gated button with no word fails closed'
$badCatalog = Join-Path $work 'bad-catalog.json'
$probeCatalog | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $badCatalog -Encoding ASCII
$validationError = ''
try { $null = Get-GuiCatalog -Path $badCatalog } catch { $validationError = $_.Exception.Message }
Check ($validationError -match 'TypeWord') 'the catalog rejects a gated button with no word'
$typedRow = @{ Refuse = 'n'; Buttons = @(@{ Send = '{Typed}' }) }
$multi = Resolve-GuiPromptSend -Row $typedRow -ButtonIndex 0 -Typed "one`r`ntwo"
Check ($multi.Send -eq 'n') 'a multiline input cannot answer more than one prompt'
$session = New-GuiSession -Mode $modes[0].Name -ToolRoot $ToolRoot
$fakeCall = @{ Script = 'sample.ps1'; ExitCodes = @{ '1' = @{ Status = 'Done'; Counts = $false } } }
$fakeEntry = @{ StepId = 'launch-test'; StepTitle = 'Launch test'; Call = $fakeCall }
$fake = @{ Entry = $fakeEntry; Call = $fakeCall; ScriptPath = (Join-Path $work 'sample.ps1'); Index = 0 }
Complete-GuiLaunchFailure -Session $session -Action $fake -Message 'Could not create process'
Check ($session.Stopped -and $session.Results[0].Status -eq 'Failed' -and $null -eq $session.Results[0].ExitCode) 'a launch failure stops without impersonating a script exit code'

# ---- D: window -------------------------------------------------------------------------------------
Write-Host 'D. Window'
$start = Join-Path $gui 'Start-Gui.ps1'
$out = & $psExe -NoProfile -STA -ExecutionPolicy Bypass -File $start -LoadOnly 2>&1 | Out-String
Check ($LASTEXITCODE -eq 0 -and $out -match 'LOAD_OK') ('the XAML loads with every named control' + $(if ($out -notmatch 'LOAD_OK') { ' :: ' + $out.Trim() } else { '' }))
foreach ($theme in 'Light', 'Dark') {
    $out = & $psExe -NoProfile -STA -ExecutionPolicy Bypass -File $start -SelfTest -Theme $theme 2>&1 | Out-String
    Check ($LASTEXITCODE -eq 0 -and $out -match 'SELFTEST_OK') ('typed-word gate and colour tokens hold (' + $theme + ')' + $(if ($out -notmatch 'SELFTEST_OK') { ' :: ' + $out.Trim() } else { '' }))
}

# ---- E: call parity --------------------------------------------------------------------------------
Write-Host 'E. Call parity (stub step scripts, window logic and text mode)'
$stubRoot = Join-Path $work 'tool (1)'
$null = New-Item -ItemType Directory -Path (Join-Path $stubRoot 'engine') -Force
# Every stub prints the real script's own question, records script|arguments|answer and ends with
# the exit code in <script>.exit (default 0).
$questions = @{}
foreach ($row in (Get-GuiPromptTable $catalog)) { $questions[[IO.Path]::GetFileName([string]$row.Scripts)] = [string]$row.Needles }
foreach ($s in @($catalog.Steps | ForEach-Object { $_.Calls } | ForEach-Object { [IO.Path]::GetFileName($_.Script) } | Select-Object -Unique)) {
    $q = $questions[$s]
    $body = @('$root = Split-Path -Parent $PSScriptRoot', "`$name = '$s'", '$answer = "-"')
    if ($s -eq 'Step-Diagnose.ps1') {
        $body += @('if ($args -notcontains "-After") {', '  if (Test-Path "$root\two") {', "    Write-Host '$q' -NoNewline; `$answer = Read-Host }", '  $run = "$root\run"; $null = New-Item -ItemType Directory $run -Force',
            '  if (-not (Test-Path "$root\nofindings")) { "{}" | Set-Content "$run\findings.json" }', '  Write-Host "RUNFOLDER: $run"; if (-not (Test-Path "$root\notarget")) { Write-Host "TARGET: W" } }')
    } else { $body += "Write-Host '$q' -NoNewline; `$answer = Read-Host" }
    $body += @('Add-Content -LiteralPath "$root\calls.txt" -Value ($name + "|" + ($args -join " ") + "|" + $answer)', '$e = "$root\$name.exit"; if (Test-Path $e) { exit [int](Get-Content $e) }', 'exit 0')
    $body | Set-Content -LiteralPath (Join-Path $stubRoot ('engine\' + $s)) -Encoding ASCII
}
function Reset-Stub {
    param([hashtable]$Exit = @{}, [string[]]$Flags = @())
    Get-ChildItem -LiteralPath $stubRoot -File | Remove-Item
    Remove-Item -LiteralPath (Join-Path $stubRoot 'run') -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($k in $Exit.Keys) { [string]$Exit[$k] | Set-Content -LiteralPath (Join-Path $stubRoot ($k + '.exit')) }
    foreach ($f in $Flags) { 'x' | Set-Content -LiteralPath (Join-Path $stubRoot $f) }
}
function Get-Calls { $p = Join-Path $stubRoot 'calls.txt'; if (Test-Path -LiteralPath $p) { return (@(Get-Content -LiteralPath $p) -join "`n").Replace((Join-Path $stubRoot 'run'), 'RUN') } return '' }
function Invoke-Window {
    # What the window does, without the window: asks get $Options, approvals get $Button and the word.
    param([string]$ModeName, [hashtable]$Options = @{}, $Button = 0, [string]$Typed = '')
    $sess = New-GuiSession -Mode $ModeName -ToolRoot $stubRoot -Interactive
    $sess.RunRoot = Initialize-GuiRunRoot -Session $sess
    $saved = Set-GuiConsoleEncoding
    try {
        while ($a = Get-GuiNextAction -Session $sess) {
            if ($a.Kind -eq 'Ask') {
                $def = Get-GuiAsk -Session $sess -Name $a.Ask; $v = @{}
                $keys = @(ConvertTo-GuiItems (Get-GuiProp $def 'Checks' $null) | ForEach-Object { $_.Key }) + @([string](Get-GuiProp $def 'Sets' '')) + @([string](Get-GuiProp (Get-GuiProp $def 'Input' $null) 'Key' ''))
                foreach ($k in $keys) { if ($k -and $Options.ContainsKey($k)) { $v[$k] = $Options[$k] } }
                Set-GuiAnswer -Session $sess -Ask $a.Ask -Values $v
                continue
            }
            $child = Start-GuiChild -ScriptPath $a.ScriptPath -ArgumentList $a.Args -WorkingDirectory $stubRoot
            $deadline = (Get-Date).AddSeconds(30)
            try {
                do {
                    $u = Update-GuiChild -Child $child
                    Update-GuiCapture -Session $sess -Action $a -Lines $u.Lines
                    if ($u.Exited) { break }
                    $p = Get-GuiPendingPrompt -Child $child -Catalog $sess.Catalog -Call $a.Call
                    if ($p -and $p.Kind -eq 'Known') {
                        $word = [string](Get-GuiProp $p.Row 'TypeWord' '')
                        $say = $(if ($Typed) { $Typed } elseif ($word) { $word } else { '1' })
                        Send-GuiAnswer -Child $child -Text (Resolve-GuiPromptSend -Row $p.Row -ButtonIndex $Button -Typed $say).Send
                    }
                    Start-Sleep -Milliseconds 50
                } while ((Get-Date) -lt $deadline)
                if (-not $u.Exited) { throw ('Stub did not finish: ' + $a.Title) }
                [void](Complete-GuiAction -Session $sess -Action $a -ExitCode $u.ExitCode)
            } finally { if (-not $child.Finished) { Stop-GuiChild $child }; $child.Process.Dispose() }
        }
    } finally { Restore-GuiConsoleEncoding $saved }
    return $sess
}
function Invoke-TextMode {
    # The real Run-Console.ps1 with the operator's typing on stdin.
    param([string[]]$Typing)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $psExe
    $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File ' + (ConvertTo-GuiArgString @((Join-Path $ToolRoot 'engine\Run-Console.ps1'), '-ToolRoot', $stubRoot))
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true
    $saved = Set-GuiConsoleEncoding     # on a UTF-8 console redirected input starts with a byte order mark
    try { $p = [Diagnostics.Process]::Start($psi)
    $bytes = [Text.Encoding]::ASCII.GetBytes(($Typing -join "`r`n") + "`r`n")
    $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length); $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEnd(); $p.WaitForExit() } finally { Restore-GuiConsoleEncoding $saved }
    return [pscustomobject]@{ Out = $out; Code = $p.ExitCode }
}
$t = '-Target W -RunDir RUN'
$expect = @{
    Diagnose = 'Step-Diagnose.ps1||-'
    Boot     = "Step-Diagnose.ps1||-`nStep-RebuildBoot.ps1|$t|REBUILD`nStep-FixBootFlags.ps1|$t|CHANGE`nStep-Diagnose.ps1|$t -After|-"
    Full     = "Step-Diagnose.ps1||-`nStep-RebuildBoot.ps1|$t -Anyway|REBUILD`nStep-FixBootFlags.ps1|$t|CHANGE`nStep-RevertUpdates.ps1|$t|REVERT`nStep-StorageDrivers.ps1|$t -DriverFolder D:\my drivers|DRIVERS`nStep-SystemFiles.ps1|$t -Anyway -RestoreHealth -Source D:\Windows|REPAIR`nStep-CheckDisk.ps1|$t -Anyway|CHECK`nStep-Diagnose.ps1|$t -After|-"
}
$all = @{ RebuildAnyway = $true; DoStorage = $true; DriverFolder = 'D:\my drivers'; FilesAnyway = $true; RestoreHealth = $true; Source = 'D:\Windows'; DiskAnyway = $true }
$typing = @{
    Diagnose = @('1')
    Boot     = @('2', 'n', 'REBUILD', 'CHANGE')
    Full     = @('3', 'y', 'REBUILD', 'CHANGE', 'REVERT', 'y', 'D:\my drivers', 'DRIVERS', 'y', 'y', 'D:\Windows', 'REPAIR', 'y', 'CHECK')
}
foreach ($m in 'Diagnose', 'Boot', 'Full') {
    Reset-Stub; $s = Invoke-Window $m $(if ($m -eq 'Full') { $all } else { @{} }); $c = Get-Calls
    Check ($c -ceq $expect[$m]) ($m + ': the window makes the expected calls' + $(if ($c -cne $expect[$m]) { " :: `n$c" } else { '' }))
    Check (-not $s.Stopped -and (Get-GuiFinalStatus $s) -eq 0 -and $s.RunRoot -eq (Join-Path $stubRoot 'run')) ($m + ': finishes clean and takes over the engine run folder')
    Reset-Stub; $o = Invoke-TextMode $typing[$m]; $c = Get-Calls
    Check ($c -ceq $expect[$m] -and $o.Code -eq 0) ($m + ': the text mode makes the same calls' + $(if ($c -cne $expect[$m]) { " :: `n$c`n" + $o.Out } else { '' }))
}
Reset-Stub; $s = Invoke-Window 'Full'
Check ((Get-Calls) -notmatch 'Storage|-Anyway|-RestoreHealth|-Source') 'Full with every question refused: storage step skipped, no option passed'
foreach ($b in @(@($null, ''), @(1, ''), @(0, 'rebuild'))) {
    Reset-Stub @{ 'Step-RebuildBoot.ps1' = 3; 'Step-FixBootFlags.ps1' = 3 }; $s = Invoke-Window 'Boot' @{} $b[0] $b[1]
    Check ((Get-Calls) -cmatch '(?m)^Step-RebuildBoot\.ps1\|.*\|$' -and @($s.Results | Where-Object { $_.StepId -eq '2' -and $_.Status -eq 'Done' -and $_.Message -like 'Not approved*' }).Count -eq 1 -and (Get-GuiFinalStatus $s) -eq 0) ('declined (button ' + $b[0] + ', typed "' + $b[1] + '"): the script gets an empty answer, the run goes on')
}
Reset-Stub @{ 'Step-Diagnose.ps1' = 10 }; $s = Invoke-Window 'Boot'
Check (-not $s.Stopped -and $s.Results[0].Status -eq 'Alert' -and $s.Results[$s.Results.Count - 1].Status -eq 'Alert' -and (Get-GuiFinalStatus $s) -eq 10) 'findings: the run goes on, remaining problems decide the final status'
Reset-Stub @{ 'Step-RebuildBoot.ps1' = 2 }; $s = Invoke-Window 'Boot'
Check ($s.Stopped -and (Get-Calls) -notmatch 'FixBootFlags') 'a failed rebuild stops the run'
Reset-Stub @{ 'Step-RebuildBoot.ps1' = 4 }; $s = Invoke-Window 'Boot'
Check (-not $s.Stopped -and @($s.Results | Where-Object { $_.StepId -eq '2' })[0].Status -eq 'Warn') 'a blocked rebuild is a warning'
Reset-Stub @{ 'Step-Diagnose.ps1' = 1 }; $s = Invoke-Window 'Boot'
Check ($s.Stopped -and (Get-Calls) -notmatch 'Rebuild') 'a check that crashes (exit 1) stops the run and is not taken for findings'
Reset-Stub @{ 'Step-Diagnose.ps1' = 10 } 'notarget'; $s = Invoke-Window 'Full'
Check (-not $s.Stopped -and @((Get-Calls) -split "`n").Count -eq 1) 'no Windows found: no repair step is started'
Reset-Stub @{} 'nofindings'; $s = Invoke-Window 'Boot'
Check ($s.Stopped -and (Get-Calls) -notmatch 'Rebuild') 'missing findings.json stops the run'
Reset-Stub @{ 'Step-Diagnose.ps1' = 3 } 'two'; $s = Invoke-Window 'Boot' @{} $null
Check ($s.Stopped -and (Get-Calls) -ceq 'Step-Diagnose.ps1||0') 'choosing no Windows sends 0 and stops the run'
Reset-Stub @{} 'two'; $o = Invoke-TextMode '1', '2'
Check ((Get-Calls) -ceq 'Step-Diagnose.ps1||2') 'text mode: the number of the Windows is passed on'
Reset-Stub; $o = Invoke-TextMode '0'
Check ((Get-Calls) -eq '' -and $o.Code -eq 0) 'text mode: 0 runs nothing'

# The exit code BootFix.cmd turns into "use the text mode".
$noWpf = Join-Path $work 'gui-nowpf'
Copy-Item -LiteralPath $gui -Destination $noWpf -Recurse
$broken = [IO.File]::ReadAllText((Join-Path $noWpf 'Start-Gui.ps1')).Replace('-AssemblyName PresentationFramework,', '-AssemblyName NoSuchPresentationFramework,')
[IO.File]::WriteAllText((Join-Path $noWpf 'Start-Gui.ps1'), $broken)
$out = & $psExe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $noWpf 'Start-Gui.ps1') -LoadOnly 2>&1 | Out-String
Check ($LASTEXITCODE -eq 3) 'without WPF the window script ends with exit 3'

if (-not $KeepWork) { try { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop } catch { } } else { Write-Host ('Work folder kept: ' + $work) }
Write-Host ''
if ($script:Failures.Count -eq 0) { Write-Host ('ALL PASSED: ' + $script:Passes + ' checks') -ForegroundColor Green; exit 0 }
Write-Host ($script:Failures.Count.ToString() + ' FAILED of ' + ($script:Passes + $script:Failures.Count)) -ForegroundColor Red
exit 1
