<#
.SYNOPSIS
  Shrinks C: to leave unallocated space for Linux (SETUP.md, Phase 0).
.DESCRIPTION
  Keeps every file; only the empty end of C: is given up. Asks Windows for the smallest size it allows
  (unmovable files can limit it) and never goes below that. Needs administrator rights: re-launches
  itself elevated (one UAC prompt). Logs to Documents\rig-os-shrink.log.
.EXAMPLE
  .\windows\shrink-c.ps1 -LinuxTB 2.5     # free 2.5 TB (TiB) for Linux, or as much as Windows allows
#>
param([switch]$Elevated, [double]$LinuxTB = 2.5)
$ErrorActionPreference = 'Stop'
$Log = Join-Path $env:USERPROFILE 'Documents\rig-os-shrink.log'
function Write-Log([string]$m) { $l = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $m; Write-Host $l; Add-Content -LiteralPath $Log -Value $l -Encoding utf8 }
$id = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $id.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Resizing C: needs administrator rights: answer Yes to the Windows prompt.'
    $child = Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"{0}"' -f $PSCommandPath),'-LinuxTB',"$LinuxTB",'-Elevated') -Verb RunAs -PassThru -Wait
    exit $child.ExitCode
}
$Host.UI.RawUI.WindowTitle = 'rig-os: shrinking C:'
try {
    $p = Get-Partition -DriveLetter C
    $disk = Get-Disk -Number $p.DiskNumber
    $sup = Get-PartitionSupportedSize -DriveLetter C
    $linux = [long]($LinuxTB * 1TB)
    $want = [long]($p.Size - $linux)
    Write-Log ('C: is {0:N0} GB on disk {1} ({2:N0} GB). Smallest size Windows allows now: {3:N0} GB.' -f ($p.Size/1GB), $disk.Number, ($disk.Size/1GB), ($sup.SizeMin/1GB))
    if ($want -lt $sup.SizeMin) {
        $want = [long]([math]::Ceiling($sup.SizeMin / 1GB) + 32) * 1GB
        Write-Log ('Unmovable files limit the shrink; using {0:N0} GB for C: instead.' -f ($want/1GB))
    }
    $want = [long]([math]::Floor($want / 1MB) * 1MB)
    Write-Log ('Shrinking C: to {0:N0} GB, freeing {1:N0} GB for Linux...' -f ($want/1GB), (($p.Size-$want)/1GB))
    Resize-Partition -DriveLetter C -Size $want
    Start-Sleep -Seconds 2
    $p2 = Get-Partition -DriveLetter C
    $usedByParts = (Get-Partition -DiskNumber $disk.Number | Measure-Object Size -Sum).Sum
    $free = $disk.Size - $usedByParts
    Write-Log ('Done. C: is now {0:N0} GB; unallocated space on the disk: {1:N0} GB.' -f ($p2.Size/1GB), ($free/1GB))
    $v = Get-Volume -DriveLetter C
    Write-Log ('C: health {0}, {1:N0} GB free inside it.' -f $v.HealthStatus, ($v.SizeRemaining/1GB))
    Write-Log 'RESULT: OK'; exit 0
} catch { Write-Log ('RESULT: FAILED  {0}' -f $_.Exception.Message); exit 1 }
