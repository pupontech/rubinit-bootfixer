<#
  Step 1 and step 8 - look for boot problems. Changes nothing except a temporary drive letter for
  the hidden system partition, which is removed again.
  Prints "RUNFOLDER: <path>" and "TARGET: <letter>" for the front ends.
  Exit: 0 no problems, 10 problems found, 3 cancelled, 2 failed.
  Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param([string]$Target = '', [string]$RunDir = '', [switch]$After)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'BootFix.Core.psm1') -Force
$ctx = $null; $code = Get-BFExitCode Failed
try {
    $ctx = New-BFContext -Name $(if ($After) { 'diagnose-after' } else { 'diagnose' }) -ToolRoot (Split-Path -Parent $PSScriptRoot) -AllowUnelevated
    $cancelled = $false
    if ($Target) { Set-BFTarget $ctx $Target }
    elseif (@($ctx.Installs).Count -eq 1) { Set-BFTarget $ctx }
    elseif (@($ctx.Installs).Count -gt 1) {
        Write-BFLine 'More than one Windows was found:'
        $i = 0
        foreach ($w in $ctx.Installs) { $i++; Write-BFLine ('  ' + $i + '. ' + $w.Text) }
        Write-Host 'Number of the Windows to work on (0 = cancel):' -NoNewline
        $answer = Read-Host
        $letter = Select-BFInstall $ctx $answer
        if ($letter) { Set-BFTarget $ctx $letter } else { $cancelled = $true }
    }
    if ($cancelled) {
        Write-BFLine 'Cancelled. No Windows was chosen.'
        $code = Get-BFExitCode Declined
    } else {
        Set-BFRunFolder $ctx $RunDir
        Write-BFLine ('RUNFOLDER: ' + $ctx.RunDir)
        if ($ctx.Target) { Write-BFLine ('TARGET: ' + $ctx.Target) }
        Write-BFLine 'Checking...'
        $code = Save-BFFindings $ctx (Invoke-BFDiagnosis $ctx) $(if ($After) { '-after' } else { '' })
    }
} catch { $code = Write-BFFailure $ctx $_ }
finally { Close-BFContext $ctx }
Save-BFStepResult $ctx $code
exit $code
