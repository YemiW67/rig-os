<#
.SYNOPSIS
  Makes a full Windows system-image backup (C: plus the EFI and recovery partitions) onto an external drive.

.DESCRIPTION
  rig-os helper for SETUP.md, Phase 0: the backup to make before shrinking C: and installing Linux.
  Uses Windows's own image backup (wbadmin), which Windows recovery media can restore to bare metal.
  Give it an existing NTFS drive letter with -TargetDrive, or -FormatDisk <number> to initialize and
  format an empty external disk first (that ERASES the disk; it refuses anything that is not on the
  USB bus or that Windows boots from). Needs administrator rights: it re-launches itself elevated
  (one UAC prompt). Takes one to three hours over USB 3; progress goes to the console and to -Log.

.EXAMPLE
  Get-Disk | Where-Object BusType -eq USB                 # find the external disk's number
  .\windows\backup-windows-image.ps1 -FormatDisk 2        # wipe it, format NTFS, back up onto it
  .\windows\backup-windows-image.ps1 -TargetDrive E       # back up onto an NTFS drive that already has room
#>
[CmdletBinding()]
param(
    [int]$FormatDisk = -1,
    [string]$TargetDrive = '',
    [string]$Label = 'RIG-BACKUP',
    [string]$Log = '',
    [switch]$Elevated
)

$ErrorActionPreference = 'Stop'
if ($FormatDisk -lt 0 -and -not $TargetDrive) { throw 'Give -FormatDisk <disk number> or -TargetDrive <letter>.' }
if (-not $Log) { $Log = Join-Path $env:USERPROFILE 'Documents\rig-os-backup.log' }

function Write-Log([string]$Message) {
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    Write-Host $line
    Add-Content -LiteralPath $Log -Value $line -Encoding utf8
}

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'A system image backup needs administrator rights: answer Yes to the Windows prompt.'
    $list = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath),
              '-FormatDisk', "$FormatDisk", '-Label', ('"{0}"' -f $Label), '-Log', ('"{0}"' -f $Log), '-Elevated')
    if ($TargetDrive) { $list += @('-TargetDrive', $TargetDrive) }
    $child = Start-Process -FilePath 'powershell.exe' -ArgumentList $list -Verb RunAs -PassThru -Wait
    exit $child.ExitCode
}

$Host.UI.RawUI.WindowTitle = 'rig-os: Windows system image backup'

try {
    if ($FormatDisk -ge 0) {
        $disk = Get-Disk -Number $FormatDisk
        Write-Log ('Preparing disk {0} "{1}", {2:N0} GB, bus {3}, {4}' -f $disk.Number, $disk.FriendlyName, ($disk.Size / 1GB), $disk.BusType, $disk.PartitionStyle)
        if ($disk.BusType -ne 'USB') { throw ('Disk {0} is on the {1} bus, not USB. Refusing to format it.' -f $FormatDisk, $disk.BusType) }
        if ($disk.IsBoot -or $disk.IsSystem) { throw ('Disk {0} is a boot or system disk. Refusing.' -f $FormatDisk) }
        if ($disk.PartitionStyle -ne 'RAW') {
            Write-Log 'Disk already has a partition table; wiping it first'
            Clear-Disk -Number $FormatDisk -RemoveData -RemoveOEM -Confirm:$false
        }
        Initialize-Disk -Number $FormatDisk -PartitionStyle GPT
        $part = New-Partition -DiskNumber $FormatDisk -UseMaximumSize -AssignDriveLetter
        Start-Sleep -Seconds 2
        [void](Format-Volume -DriveLetter $part.DriveLetter -FileSystem NTFS -NewFileSystemLabel $Label -Confirm:$false)
        $TargetDrive = [string]$part.DriveLetter
        Write-Log ('Formatted as NTFS "{0}", drive letter {1}:' -f $Label, $TargetDrive)
    }

    $TargetDrive = $TargetDrive.TrimEnd(':', '\')
    $vol = Get-Volume -DriveLetter $TargetDrive
    $sys = Get-Volume -DriveLetter C
    $used = $sys.Size - $sys.SizeRemaining
    Write-Log ('Target {0}: "{1}" {2}, {3:N0} GB free. C: has {4:N0} GB in use.' -f $TargetDrive, $vol.FileSystemLabel, $vol.FileSystem, ($vol.SizeRemaining / 1GB), ($used / 1GB))
    if ($vol.FileSystem -ne 'NTFS') { throw ('{0}: is {1}; the image backup needs an NTFS drive.' -f $TargetDrive, $vol.FileSystem) }
    if ($vol.SizeRemaining -lt $used * 1.1) { throw ('{0}: does not have room: {1:N0} GB free for a {2:N0} GB image.' -f $TargetDrive, ($vol.SizeRemaining / 1GB), ($used / 1GB)) }
    if ((Get-Partition -DriveLetter $TargetDrive).DiskNumber -eq (Get-Partition -DriveLetter C).DiskNumber) { throw 'The target is on the same physical disk as Windows. Use a different drive.' }

    Write-Log 'Starting the system image backup (C: plus the boot, EFI and recovery partitions). This takes a while; keep the drive plugged in.'
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $last = ''
    & wbadmin.exe start backup ('-backupTarget:{0}:' -f $TargetDrive) -include:C: -allCritical -quiet 2>&1 | ForEach-Object {
        $text = ([string]$_).Trim()
        if ($text -and $text -ne $last) { Write-Log $text; $last = $text }
    }
    $code = $LASTEXITCODE
    Write-Log ('wbadmin finished with exit code {0} after {1:N0} minutes' -f $code, $watch.Elapsed.TotalMinutes)
    if ($code -ne 0) { throw ('wbadmin reported exit code {0}; see the lines above.' -f $code) }

    $folder = Join-Path ('{0}:\' -f $TargetDrive) 'WindowsImageBackup'
    $size = (Get-ChildItem -LiteralPath $folder -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    Write-Log ('Backup stored in {0} ({1:N0} GB)' -f $folder, ($size / 1GB))
    $versions = & wbadmin.exe get versions ('-backupTarget:{0}:' -f $TargetDrive) 2>&1 | Out-String
    Write-Log ($versions.Trim() -replace "\s+", ' ')
    Write-Log 'RESULT: OK'
    exit 0
} catch {
    Write-Log ('RESULT: FAILED  {0}' -f $_.Exception.Message)
    exit 1
}
