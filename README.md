# Rubinit BootFixer

Rubinit BootFixer checks why a Windows 10 or 11 PC will not start and repairs the common causes: missing or
damaged boot files, a broken BCD, a stuck Safe Mode flag, a half-installed update, missing system
files, and disabled NVMe/AHCI storage drivers behind stop code 0x7B.

It checks first and changes nothing on its own. Every repair prints the exact commands, backs up
what it is about to touch, and waits for you to type a confirmation word before running. It never
formats or repartitions a disk.

## Where it runs

| Environment | Interface |
| --- | --- |
| Stock WinRE command prompt (no PowerShell) | Plain command menu: rebuild boot files, remove Safe Mode flags, undo a pending update |
| WinPE USB stick with PowerShell and .NET | Full 8-step window, or text mode if WPF cannot load |
| Running Windows or Safe Mode | Full 8-step window on the running OS only (update revert, storage drivers, and disk check require recovery) |

Start `BootFix.cmd`. It detects the environment and picks the right front end. Flags: `--text`
forces text mode; `--cmd` forces the plain command menu.

## Screenshots

The window follows the Windows light/dark app theme. Below are captures rendered from
`gui/MainWindow.xaml`, `gui/Gui.Core.psm1`, and `gui/steps.json` (the run view and confirmation
dialog show example preview text).

| Start screen (light) | Start screen (dark) |
| --- | --- |
| ![Rubinit BootFixer start screen, light theme](docs/screenshots/gui-start-light.png) | ![Rubinit BootFixer start screen, dark theme](docs/screenshots/gui-start-dark.png) |

| Run view (example) | Confirmation dialog (example) |
| --- | --- |
| ![Rubinit BootFixer run view](docs/screenshots/gui-run-light.png) | ![Rubinit BootFixer confirmation dialog](docs/screenshots/gui-dialog-light.png) |

## How to run it

Unzip the whole `rubinit-bootfixer` folder onto a USB stick.

### From recovery

1. Boot from Windows install media and press `Shift+F10`, or go to Troubleshoot, Advanced options,
   Command Prompt.
2. Find the USB stick letter (letters shift in recovery): try `dir D:\`, `dir E:\`, and so on.
3. Run `E:\rubinit-bootfixer\BootFix.cmd`.

Boot the USB stick in the same mode as the installed Windows: UEFI for a GPT disk, legacy/BIOS for
an MBR disk. Rubinit BootFixer refuses to rebuild boot files when they do not match.

### From Windows or Safe Mode

Double-click `BootFix.cmd` and approve the administrator prompt. If the window fails to open, run
`BootFix.cmd --text`.

### Locked BitLocker drives

Unlock the drive yourself in Command Prompt, then run Rubinit BootFixer again:

    manage-bde -unlock D: -RecoveryPassword <recovery-key>

Rubinit BootFixer never asks for or stores a BitLocker key. Have the key ready before repairing boot files,
since Windows may ask for it on the next boot.

## Steps

| Step | Action | Backup |
| --- | --- | --- |
| 1 Diagnose | Checks firmware mode, disk layout, boot files, BCD, core start files, `pending.xml`, boot log, storage drivers, BitLocker lock state, and dirty flag. Temporarily assigns a drive letter to the hidden system partition. | None |
| 2 Rebuild boot files | Runs `bcdboot`, plus `bootsect /nt60 /mbr` on BIOS PCs when available. | BCD |
| 3 Fix boot flags | Clears `safeboot` and `safebootalternateshell`, and restores Windows as default when WinRE is default. | BCD |
| 4 Undo pending update | Runs `dism /RevertPendingActions` (recovery only). | `pending.xml` |
| 5 Storage drivers | Resets `stornvme` and `storahci` `Start` to `0`, clears `StartOverride`, and can inject an INF driver folder via DISM (recovery only). | `SYSTEM` hive and logs |
| 6 System files | Runs `sfc /scannow`, plus DISM `RestoreHealth` if requested. | None |
| 7 Disk check | Runs `chkdsk /f` (recovery only). | None (cannot be undone) |
| 8 Diagnose again | Repeats step 1 after repairs. | None |

"Diagnose only" runs step 1. "Boot repair" runs steps 1, 2, 3, and 8. "Full repair" runs steps 1
through 8.

Steps that find nothing to change exit without prompting.

## Logs and backups

Each run writes to `BootFix\<date-time>\` on the Windows drive. If that drive is not writable, logs
fall back to `BootFix-runs\<date-time>\` next to `BootFix.cmd`, or `%TEMP%\BootFix\`.

Key files to attach if something fails:
- `diagnose.log`, `diagnose-after.log`, `rebuild-boot.log`, `fix-boot-flags.log`, `revert-updates.log`,
  `storage-drivers.log`, `system-files.log`, `check-disk.log`:
  per-step transcript with environment details (PS version, OS build, UI culture, code pages, drive
  scan), every external command, resolved exe path, stdout/stderr, exit code, duration, and full
  exception stack on failure.
- `<step>.json` and `findings.json` / `report.txt`: structured step results and findings.
- `gui-console.log` and `gui-error.log` (window mode), or `console.log` (text mode).
- `bootfix-minimal.log` (plain command menu): written to `%TEMP%\` during read-only checks and
  copied into `BootFix\backup-<n>\` once you approve a repair.
- Startup crashes before a run folder exists go to `BootFix-runs\bootfix-crash-*.log` or
  `%TEMP%\BootFix\`.

### Restoring a backup

- To restore a BCD from step 2 or 3, copy `BCD-file-*.bak` back over `\EFI\Microsoft\Boot\BCD`
  (UEFI) or `\Boot\BCD` (BIOS) on the system partition. Inside a running Windows you can run
  `bcdedit /import <path>\BCD-export-*.bak`.
- To restore a SYSTEM hive from step 5, boot into recovery and copy `SYSTEM.bak` (plus
  `SYSTEM.LOG1.bak` and `SYSTEM.LOG2.bak` if present) back over `\Windows\System32\config\`.

## Tested scope and limits

Tested in VMware Workstation guests (English Windows 10 Enterprise LTSC 2021 eval and Windows 11
Pro, Hiren's WinPE build 22621.2428, and stock Windows installer WinRE):

- UEFI/GPT and legacy BIOS/MBR boot repair, missing EFI directory, and corrupted 21-byte BCD
- Stuck Safe Mode removal, `stornvme` disabled (real stop code `0x7B`), and offline SFC restoring
  renamed `hal.dll`
- Dual-disk isolation (Win11 `C:` + Win10 `D:`)
- Locked and unlocked BitLocker detection (fixed in this release for WinPE reporting locked drives
  as `Ready` with a blank `Format`)
- Cancellation (`exit 3`) across repair scripts and the plain command menu
- Pending servicing rollback (Win11 WSL feature) and real cumulative-update rollback (Win10
  `KB5008212`, `pending.xml` cleared, rolled back from `19044.1415` to `19044.1288`, booted to
  desktop; CBS logged `0x80004005` on reverted startup completion)

Not tested:
- Physical hardware, OEM UEFI boot menus, or vendor RAID/VMD controllers
- Non-English Windows or non-English WinPE (for example Hebrew). Running from an English recovery
  USB against a non-English install avoids most locale issues. Inside a non-English environment,
  three checks still rely on English tool text: `manage-bde` lock fallback (numeric
  `FVE_E_LOCKED_VOLUME` still works), `diskpart` MBR `Active: Yes` (skipped when the `Storage`
  module is present), and `fsutil dirty query`. `BootFix-Minimal.cmd` falls back to manual
  partition selection when `diskpart` output is not English.
- UAC prompt interaction by hand

Known behavior:
- `bcdboot /s` does not create a new UEFI "Windows Boot Manager" NVRAM entry. If the PC skips the
  repaired disk, select the disk in the firmware boot menu.
- Rebuilding boot files resets custom boot entry settings. If automatic recovery is missing
  afterwards, run `reagentc /enable` in Windows.
- A damaged registry hive is reported, not repaired.

## Automated tests

The test suites need no administrator rights and touch no real boot settings, registry keys, or
disks (`Test-Cmd.ps1` temporarily maps spare drive letters with `subst`).

    powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Core.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-Cmd.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File tests\gui\Test-Gui.ps1

## Credit

Inspired by [eltonaguiar/BOOTFIXPREMIUM_GITHUB](https://github.com/eltonaguiar/BOOTFIXPREMIUM_GITHUB),
rebuilt from scratch with no code kept from it.

## License

Apache License 2.0. See [LICENSE](LICENSE).
