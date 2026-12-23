<#
  Step 6 - repair Windows system files (sfc, optionally DISM RestoreHealth first).
  -Anyway: also when the check finds no missing file.
  Prints the exact commands, asks, then runs them. Exit: 0 done or not needed, 3 not approved,
  4 cannot be done here, 2 failed. Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param([string]$Target = '', [string]$RunDir = '', [switch]$Anyway, [switch]$RestoreHealth, [string]$Source = '')
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'BootFix.Core.psm1') -Force
$ctx = $null; $code = Get-BFExitCode Failed
try {
    $ctx = New-BFContext -Name 'system-files' -ToolRoot (Split-Path -Parent $PSScriptRoot)
    Set-BFTarget $ctx $Target
    Set-BFRunFolder $ctx $RunDir
    $plan = New-BFFilesPlan $ctx -Anyway:$Anyway -RestoreHealth:$RestoreHealth -Source $Source
    if ($plan.Status -ne 'Ready') { $code = Skip-BFPlan $ctx $plan }
    else {
        Show-BFPlan $ctx $plan
        Write-Host 'Type REPAIR to run these commands, or press Enter to cancel:' -NoNewline
        $answer = Read-Host
        $code = Invoke-BFPlan $ctx $plan -Word 'REPAIR' -Answer $answer
    }
} catch { $code = Write-BFFailure $ctx $_ }
finally { Close-BFContext $ctx }
Save-BFStepResult $ctx $code
exit $code
