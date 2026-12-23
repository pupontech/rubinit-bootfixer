<#
  Stands in for every Windows program while BOOTFIX_TOOL_STUB points at a folder with a copy of this
  file. Answers from fixture.json next to it, keeps its state in the same folder and writes each
  call to calls.log. It starts no program.
#>
param([string]$Tool, [string[]]$Arguments, [string[]]$Script)
$dir = $PSScriptRoot
$fx = [IO.File]::ReadAllText("$dir\fixture.json") | ConvertFrom-Json
if ($null -eq $Arguments) { $Arguments = @() }
$line = $Tool + ' ' + $(if ($Script) { $Script -join '; ' } else { $Arguments -join ' ' })
[IO.File]::AppendAllText("$dir\calls.log", $line + "`r`n")
function Out-Result { param([int]$Code, $Lines) return @{ ExitCode = $Code; Output = @($Lines) } }
foreach ($f in @($fx.Fail)) { if ($f -and $line -like $f) { return (Out-Result 5 'stub: told to fail') } }

$bcd = "$dir\bcd.txt"
switch ($Tool) {
    'reg' {
        $key = $Arguments[1]
        if ($Arguments[0] -eq 'load') { [IO.File]::AppendAllText("$dir\hives.txt", $key + '|' + [IO.Path]::GetFileName($Arguments[2]) + "`r`n"); return (Out-Result 0 'The operation completed successfully.') }
        if ($Arguments[0] -ne 'query') { return (Out-Result 0 'The operation completed successfully.') }
        $look = $key
        if (Test-Path "$dir\hives.txt") { foreach ($h in [IO.File]::ReadAllLines("$dir\hives.txt")) { $p = $h.Split('|'); if ($key.StartsWith($p[0])) { $look = 'OFFLINE\' + $p[1] + $key.Substring($p[0].Length) } } }
        $hit = $fx.Reg.PSObject.Properties[$look]
        if (-not $hit) { return (Out-Result 1 'ERROR: The system was unable to find the specified registry key or value.') }
        $vals = @($hit.Value.PSObject.Properties)
        $i = [Array]::IndexOf($Arguments, '/v')
        if ($i -gt 0) { $vals = @($vals | Where-Object { $_.Name -eq $Arguments[$i + 1] }); if ($vals.Count -eq 0) { return (Out-Result 1 'ERROR') } }
        return (Out-Result 0 (@('', $key) + @($vals | ForEach-Object { '    ' + $_.Name + '    REG_DWORD    ' + $_.Value })))
    }
    'diskpart' {
        $d = $fx.Disk
        $gpt = $d.Style -eq 'GPT'
        $volHead = @('  Volume ###  Ltr  Label        Fs     Type        Size     Status     Info', '  ----------  ---  -----------  -----  ----------  -------  ---------  --------')
        $last = $Script[$Script.Length - 1]
        if ($last -eq 'detail disk') {
            return (Out-Result 0 @('', 'Microsoft DiskPart version 10.0.26100.1', 'On computer: MINWINPC', '', 'Volume 1 is the selected volume.', '',
                    '  Disk ###  Status         Size     Free     Dyn  Gpt', '  --------  -------------  -------  -------  ---  ---',
                    '  Disk 0    Online         3726 GB      0 B        *', ('* Disk {0}    Online          476 GB      0 B        {1}' -f $d.Number, $(if ($gpt) { '*' } else { ' ' })), '',
                    'Example NVMe 512GB', ('Disk ID: ' + $(if ($gpt) { '{4C05C4B0-7A11-4A5E-9C53-0123456789AB}' } else { '1A2B3C4D' })), 'Type   : NVMe', 'Status : Online', 'Path   : 0', 'Current Read-only State : No', '') + $volHead + @('* Volume 1     W   Windows      NTFS   Partition    475 GB  Healthy    ', ''))
        }
        if ($last -eq 'list partition') {
            $rows = @('', '  Partition ###  Type              Size     Offset', '  -------------  ----------------  -------  -------')
            foreach ($p in $d.Parts) { $rows += '  Partition {0}    Primary            100 MB  1024 KB' -f $p.N }
            return (Out-Result 0 ($rows + ''))
        }
        if ($last -eq 'detail partition') {
            $n = [int]($Script[1] -replace '\D', '')
            $p = @($d.Parts | Where-Object { $_.N -eq $n })[0]
            $o = @('', ('Partition ' + $n))
            if ($gpt) { $o += @(('Type    : ' + $p.Type), 'Hidden  : Yes', 'Required: No', 'Attrib  : 0X8000000000000000') }
            else { $o += @('Type  : 07', 'Hidden: No', ('Active: ' + $(if ($p.Active) { 'Yes' } else { 'No' }))) }
            return (Out-Result 0 ($o + 'Offset in Bytes: 1048576' + '' + $volHead + ('* Volume {0}     {1}   {2,-11}  NTFS   Partition    100 MB  Healthy    Hidden' -f $n, $(if ($p.Letter) { $p.Letter } else { ' ' }), 'SYSTEM') + ''))
        }
        return (Out-Result 0 'DiskPart successfully did it.')
    }
    'bcdedit' {
        if ($Arguments -contains '/enum') {
            if (-not (Test-Path $bcd)) { return (Out-Result 1 @('The boot configuration data store could not be opened.', 'The file or directory is corrupted and unreadable.')) }
            return (Out-Result 0 ([IO.File]::ReadAllLines($bcd)))
        }
        $i = [Array]::IndexOf($Arguments, '/deletevalue')
        if ($i -ge 0) {
            # Only from the named entry, as the real one does.
            $id = ''
            [IO.File]::WriteAllLines($bcd, [string[]]@(foreach ($l in [IO.File]::ReadAllLines($bcd)) {
                        if ($l -match '^(identifier|Bezeichner)\s+(\S+)') { $id = $Matches[2] }
                        if ($id -ne $Arguments[$i + 1] -or $l -notmatch ('^' + $Arguments[$i + 2] + '\s')) { $l }
                    }))
        }
        $i = [Array]::IndexOf($Arguments, '/default')
        if ($i -ge 0) { [IO.File]::WriteAllLines($bcd, [string[]]@([IO.File]::ReadAllLines($bcd) | ForEach-Object { $_ -replace '^(default\s+)\{.*$', ('${1}' + $Arguments[$i + 1]) })) }
        return (Out-Result 0 'The operation completed successfully.')
    }
    'bcdboot' {
        # Like the real one: a good store and boot manager on the system partition.
        Copy-Item "$dir\bcd-good.txt" $bcd -Force
        $root = $fx.Drives.($Arguments[2].Substring(0, 1)).Root
        foreach ($f in $(if ($Arguments[4] -eq 'UEFI') { 'EFI\Microsoft\Boot\BCD', 'EFI\Microsoft\Boot\bootmgfw.efi' } else { 'Boot\BCD', 'bootmgr' })) {
            $null = [IO.Directory]::CreateDirectory((Split-Path "$root\$f")); [IO.File]::WriteAllText("$root\$f", 'new')
        }
        return (Out-Result 0 'Boot files successfully created.')
    }
    'manage-bde' {
        if ($Arguments -contains '-ProtectionAsErrorLevel') { return (Out-Result $(if ($fx.Protected) { 0 } else { -1 }) '') }
        $l = $Arguments[1].Substring(0, 1)
        return (Out-Result 0 @("Volume ${l}: [Label Unknown]", '    Size:                 Unknown GB', ('    Lock Status:          ' + $(if (@($fx.Locked) -contains $l) { 'Locked' } else { 'Unlocked' }))))
    }
    'fsutil' { return (Out-Result 0 ('Volume - ' + $Arguments[2] + ' is ' + $(if ($fx.Dirty) { 'Dirty' } else { 'NOT Dirty' }))) }
    default { return (Out-Result 0 ('stub ' + $Tool)) }
}
