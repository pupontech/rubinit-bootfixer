<#
  Run-Console.ps1 - text mode, for a PowerShell without WPF. The same steps as the window: it reads
  gui\steps.json and uses the window's own logic module (gui\Gui.Core.psm1, no WPF in it), so both
  front ends start the same scripts with the same arguments and apply the same exit-code rules.
  The scripts keep asking their own questions; what the operator types is passed on as typed.
  Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param([string]$ToolRoot = (Split-Path -Parent $PSScriptRoot))
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\gui\Gui.Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\gui\Gui.Tool.psm1') -Force
$catalogPath = Join-Path $PSScriptRoot '..\gui\steps.json'
$script:ConsoleLogPath = ''
$script:ConsoleLogBuffer = New-Object System.Collections.ArrayList

function Write-ConsoleLog {
    param([string]$Text)
    [void]$script:ConsoleLogBuffer.Add((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $Text)
    if (-not $script:ConsoleLogPath) { return }
    try {
        [IO.File]::AppendAllText($script:ConsoleLogPath, (($script:ConsoleLogBuffer.ToArray()) -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
        $script:ConsoleLogBuffer.Clear()
    } catch { }
}

function Set-ConsoleLogTarget {
    param([string]$Dir)
    if (-not $Dir -or $script:ConsoleLogPath) { return }
    try {
        if (-not [IO.Directory]::Exists($Dir)) { $null = [IO.Directory]::CreateDirectory($Dir) }
        $script:ConsoleLogPath = Join-Path $Dir 'console.log'
        [IO.File]::AppendAllText($script:ConsoleLogPath, (($script:ConsoleLogBuffer.ToArray()) -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
        $script:ConsoleLogBuffer.Clear()
    } catch { }
}

function Save-ConsoleFallbackLog {
    if ($script:ConsoleLogPath) { return $script:ConsoleLogPath }
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    foreach ($dir in @((Join-Path $ToolRoot 'BootFix-runs'), (Join-Path ([IO.Path]::GetTempPath()) 'BootFix'))) {
        try {
            if (-not [IO.Directory]::Exists($dir)) { $null = [IO.Directory]::CreateDirectory($dir) }
            $p = Join-Path $dir ('console-' + $stamp + '.log')
            [IO.File]::WriteAllText($p, (($script:ConsoleLogBuffer.ToArray()) -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
            $script:ConsoleLogPath = $p
            $script:ConsoleLogBuffer.Clear()
            return $p
        } catch { }
    }
    return ''
}

function Write-Line {
    param([string]$Text = '')
    Write-Host $Text
    Write-ConsoleLog $Text
}

function Read-Line {
    param([string]$Text)
    Write-Host ($Text + ' ') -NoNewline
    $ans = ([string](Read-Host)).Trim()
    Write-ConsoleLog ($Text + ' -> ' + $ans)
    return $ans
}

function Read-Ask {
    # A question from the catalog's "Asks", as text. Nothing is switched on by pressing Enter.
    param($Session, [string]$Name)
    $def = Get-GuiAsk -Session $Session -Name $Name
    $values = @{}
    Write-Line ''
    Write-Line ('--- ' + $def.Title + ' ---')
    Write-Line $def.Message
    $accepted = $true
    $sets = [string](Get-GuiProp $def 'Sets' '')
    if ($sets) {
        $accepted = (Read-Line ([string](Get-GuiProp $def 'AcceptText' 'Continue') + '? [y/N]')) -eq 'y'
        $values[$sets] = $accepted
    }
    foreach ($c in @(ConvertTo-GuiItems (Get-GuiProp $def 'Checks' $null))) {
        $dep = [string](Get-GuiProp $c 'DependsOn' '')
        $values[[string]$c.Key] = $accepted -and (-not $dep -or $values[$dep]) -and ((Read-Line ([string]$c.Text + '? [y/N]')) -eq 'y')
    }
    $inp = Get-GuiProp $def 'Input' $null
    if ($inp) { $values[[string]$inp.Key] = $(if ($accepted) { (Read-Line ([string]$inp.Label + ' (Enter = none):')).Trim('"') } else { '' }) }
    Set-GuiAnswer -Session $Session -Ask $Name -Values $values
}

function Invoke-Child {
    # Shows the script's output as it comes and hands over the operator's typed answers.
    param($Session, $Action)
    $child = Start-GuiChild -ScriptPath $Action.ScriptPath -ArgumentList $Action.Args -WorkingDirectory $Session.ToolRoot
    try {
        while ($true) {
            $u = Update-GuiChild -Child $child
            foreach ($l in $u.Lines) { if ($l -ne '[GUI sent a prompt response]') { Write-Line $l } }
            Update-GuiCapture -Session $Session -Action $Action -Lines $u.Lines
            if ($Session.RunRoot -and -not $script:ConsoleLogPath) { Set-ConsoleLogTarget $Session.RunRoot }
            if ($u.Exited) { return [int]$u.ExitCode }
            $p = Get-GuiPendingPrompt -Child $child -Catalog $Session.Catalog -Call $Action.Call
            if ($p -and $p.Kind -eq 'Known') { Send-GuiAnswer -Child $child -Text (Read-Line $p.Text) }
            Start-Sleep -Milliseconds 100
        }
    } finally { $child.Process.Dispose() }
}

$saved = Set-GuiConsoleEncoding
$code = 0
$cpIn = ''; $cpOut = ''; $ui = ''
try { $cpIn = [string][Console]::InputEncoding.CodePage } catch { $cpIn = '?' }
try { $cpOut = [string][Console]::OutputEncoding.CodePage } catch { $cpOut = '?' }
try { $ui = [Globalization.CultureInfo]::CurrentUICulture.Name } catch { $ui = '?' }
Write-ConsoleLog ('=== Rubinit BootFixer text mode ===')
Write-ConsoleLog ('ENV   PS=' + $PSVersionTable.PSVersion + ' OS=' + [Environment]::OSVersion.VersionString + ' UICulture=' + $ui + ' CodePageIn=' + $cpIn + ' CodePageOut=' + $cpOut + ' ToolRoot=' + $ToolRoot)
try {
    $modes = @(Get-GuiModes (Get-GuiCatalog -Path $catalogPath))
    Write-Line ''
    Write-Line 'Rubinit BootFixer (text mode)'
    for ($i = 0; $i -lt $modes.Count; $i++) { Write-Line ('  ' + ($i + 1) + '. ' + $modes[$i].Label + ' - ' + $modes[$i].Description) }
    Write-Line '  0. Quit'
    $n = 0
    if (-not [int]::TryParse((Read-Line 'Choose a number:'), [ref]$n) -or $n -lt 1 -or $n -gt $modes.Count) { Write-Line 'Nothing was run.'; exit 0 }

    $session = New-GuiSession -Mode $modes[$n - 1].Name -ToolRoot $ToolRoot -CatalogPath $catalogPath -Interactive
    Write-ConsoleLog ('MODE  ' + $modes[$n - 1].Name)
    while ($a = Get-GuiNextAction -Session $session) {
        if ($a.Kind -eq 'Ask') { Read-Ask $session $a.Ask; continue }
        Write-Line ''
        Write-Line ('=== Step ' + $a.StepId + ': ' + $a.Title + ' ===')
        Write-ConsoleLog ('ARGS  ' + $a.ScriptPath + ' ' + (@($a.Args) -join ' '))
        try { $rc = Invoke-Child $session $a }
        catch {
            Write-ConsoleLog ('LAUNCH FAILED: ' + $_.Exception.GetType().FullName + ': ' + $_.Exception.Message)
            if ($_.ScriptStackTrace) { Write-ConsoleLog ('STACK ' + ($_.ScriptStackTrace -replace "`r?`n", ' | ')) }
            Complete-GuiLaunchFailure -Session $session -Action $a -Message $_.Exception.Message
            continue
        }
        $o = Complete-GuiAction -Session $session -Action $a -ExitCode $rc
        Write-ConsoleLog ('STEP  ' + $o.StepId + ' exit=' + $o.ExitCode + ' status=' + $o.Status + ' message=' + $o.Message)
        $null = Save-GuiSession $session
    }
    Write-Line ''
    Write-Line '=== Summary ==='
    foreach ($r in $session.Results) { Write-Line ('  Step ' + $r.StepId + ' ' + $r.Title + ': ' + $r.Status + $(if ($r.Message) { ' - ' + $r.Message } else { '' })) }
    if ($session.Stopped) { Write-Line ('Stopped: ' + $session.StopMessage) }
    foreach ($r in @(Get-GuiResultItems -Session $session)) { Write-Line ($r.Label + ': ' + $r.Value) }
    $code = Get-GuiFinalStatus $session
    Write-ConsoleLog ('END   final=' + $code)
    if (-not $script:ConsoleLogPath -and $code -ne 0) { $null = Save-ConsoleFallbackLog }
    if ($script:ConsoleLogPath) { Write-Host ('Log: ' + $script:ConsoleLogPath) }
} catch {
    $code = 2
    Write-Line ('FAILED: ' + $_.Exception.Message)
    Write-ConsoleLog ('EXC   Type=' + $_.Exception.GetType().FullName + ' Id=' + $_.FullyQualifiedErrorId)
    if ($_.ScriptStackTrace) { Write-ConsoleLog ('STACK ' + ($_.ScriptStackTrace -replace "`r?`n", ' | ')) }
    $log = Save-ConsoleFallbackLog
    if ($log) { Write-Host ('Log: ' + $log) }
} finally { Restore-GuiConsoleEncoding $saved }
exit $code
