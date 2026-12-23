<#
  Step 5 - let the Windows NVMe and AHCI drivers load at startup, and optionally add a driver folder
  (stop code 0x7B after a change between RAID/VMD and AHCI; recovery environment only).
  Prints the exact commands, asks, then runs them. Exit: 0 done or not needed, 3 not approved,
  4 cannot be done here, 2 failed. Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param([string]$Target = '', [string]$RunDir = '', [string]$DriverFolder = '')
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'BootFix.Core.psm1') -Force
$ctx = $null; $code = Get-BFExitCode Failed
try {
    $ctx = New-BFContext -Name 'storage-drivers' -ToolRoot (Split-Path -Parent $PSScriptRoot)
    Set-BFTarget $ctx $Target
    Set-BFRunFolder $ctx $RunDir
    $plan = New-BFStoragePlan $ctx -DriverFolder $DriverFolder
    if ($plan.Status -ne 'Ready') { $code = Skip-BFPlan $ctx $plan }
    else {
        Show-BFPlan $ctx $plan
        Write-Host 'Type DRIVERS to run these commands, or press Enter to cancel:' -NoNewline
        $answer = Read-Host
        $code = Invoke-BFPlan $ctx $plan -Word 'DRIVERS' -Answer $answer
    }
} catch { $code = Write-BFFailure $ctx $_ }
finally { Close-BFContext $ctx }
Save-BFStepResult $ctx $code
exit $code
