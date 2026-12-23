<#
  Step 2 - rebuild the boot files and the boot configuration (bcdboot).
  -Anyway: also when the check finds nothing wrong with them.
  Prints the exact commands, asks, then runs them. Exit: 0 done or not needed, 3 not approved,
  4 cannot be done here, 2 failed. Windows PowerShell 5.1, pure ASCII, no BOM.
#>
param([string]$Target = '', [string]$RunDir = '', [switch]$Anyway)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'BootFix.Core.psm1') -Force
$ctx = $null; $code = Get-BFExitCode Failed
try {
    $ctx = New-BFContext -Name 'rebuild-boot' -ToolRoot (Split-Path -Parent $PSScriptRoot)
    Set-BFTarget $ctx $Target
    Set-BFRunFolder $ctx $RunDir
    $plan = New-BFRebuildPlan $ctx -Anyway:$Anyway
    if ($plan.Status -ne 'Ready') { $code = Skip-BFPlan $ctx $plan }
    else {
        Show-BFPlan $ctx $plan
        Write-Host 'Type REBUILD to run these commands, or press Enter to cancel:' -NoNewline
        $answer = Read-Host
        $code = Invoke-BFPlan $ctx $plan -Word 'REBUILD' -Answer $answer
    }
} catch { $code = Write-BFFailure $ctx $_ }
finally { Close-BFContext $ctx }
Save-BFStepResult $ctx $code
exit $code
