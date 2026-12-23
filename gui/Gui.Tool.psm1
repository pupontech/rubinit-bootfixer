<#
  Gui.Tool.psm1 - BootFix's only hook. The run folder belongs on the drive of the Windows being
  repaired, and only step 1 knows which one that is. So the engine creates it, prints it, and the
  front end takes it over here. No WPF types, no repair logic.
  Windows PowerShell 5.1, pure ASCII, no BOM.
#>
Set-StrictMode -Version 2.0

Register-GuiHook -Name 'After:AdoptRunFolder' -Script {
    param($Session, $Action, $ExitCode)
    $Session.RunRoot = [string]$Session.Vars['RunDir']
    if (-not $Session.RunRoot -or -not (Test-Path -LiteralPath $Session.RunRoot)) {
        return @{ Status = 'Failed'; Message = 'The check did not report a run folder.'; Stop = $true }
    }
}
