<#
  Step 7 - chkdsk /f (recovery environment only).
  -Anyway: also when the volume is not marked for a check.
  Prints the exact commands, asks, then runs them. Exit: 0 done or not needed, 3 not approved,
  4 cannot be done here, 2 failed. Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param([string]$Target = '', [string]$RunDir = '', [switch]$Anyway)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'BootFix.Core.psm1') -Force
$ctx = $null; $code = Get-BFExitCode Failed
try {
    $ctx = New-BFContext -Name 'check-disk' -ToolRoot (Split-Path -Parent $PSScriptRoot)
    Set-BFTarget $ctx $Target
    Set-BFRunFolder $ctx $RunDir
    # A current folder on the volume would keep chkdsk from locking it.
    [Environment]::CurrentDirectory = [Environment]::SystemDirectory
    $plan = New-BFDiskPlan $ctx -Anyway:$Anyway
    if ($plan.Status -ne 'Ready') { $code = Skip-BFPlan $ctx $plan }
    else {
        Show-BFPlan $ctx $plan
        Write-Host 'Type CHECK to run these commands, or press Enter to cancel:' -NoNewline
        $answer = Read-Host
        $code = Invoke-BFPlan $ctx $plan -Word 'CHECK' -Answer $answer
    }
} catch { $code = Write-BFFailure $ctx $_ }
finally { Close-BFContext $ctx }
Save-BFStepResult $ctx $code
exit $code
