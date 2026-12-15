<#
.SYNOPSIS
  Writes a bootable image (ISO or IMG) byte for byte to a USB stick and verifies it.

.DESCRIPTION
  rig-os helper for SETUP.md, Phase 2: makes the Bazzite installer stick without a third-party tool.
  It refuses anything that is not on the USB bus or that Windows boots from, checks the stick is big
  enough, wipes it, writes the image in 4 MiB blocks (the first block last, so Windows cannot mount
  the new partitions while data is still being written), then reads the whole stick back and compares
  its SHA-256 with the image's. Needs administrator rights: run from a normal PowerShell and it
  re-launches itself elevated (one UAC prompt). Progress goes to the console and to -Log.

.EXAMPLE
  Get-Disk | Where-Object BusType -eq USB            # find the stick's disk number
  .\windows\write-usb.ps1 -DiskNumber 1 -Image "$env:USERPROFILE\Downloads\bazzite-nvidia-open-stable-amd64.iso"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][int]$DiskNumber,
    [Parameter(Mandatory = $true)][string]$Image,
    [string]$ExpectedSha256 = '',
    [string]$Log = '',
    [switch]$Elevated
)

$ErrorActionPreference = 'Stop'
$Image = (Resolve-Path -LiteralPath $Image).Path
if (-not $Log) { $Log = Join-Path (Split-Path -Parent $Image) 'write-usb.log' }

function Write-Log([string]$Message) {
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    Write-Host $line
    Add-Content -LiteralPath $Log -Value $line -Encoding utf8
}

$identity = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Writing a disk needs administrator rights: answer Yes to the Windows prompt.'
    $list = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath),
              '-DiskNumber', "$DiskNumber", '-Image', ('"{0}"' -f $Image), '-Log', ('"{0}"' -f $Log), '-Elevated')
    if ($ExpectedSha256) { $list += @('-ExpectedSha256', $ExpectedSha256) }
    $child = Start-Process -FilePath 'powershell.exe' -ArgumentList $list -Verb RunAs -PassThru -Wait
    exit $child.ExitCode
}

$Host.UI.RawUI.WindowTitle = 'rig-os: writing the USB stick'
$block = 4MB

try {
    $disk = Get-Disk -Number $DiskNumber
    $img = Get-Item -LiteralPath $Image
    Write-Log ('Image : {0} ({1:N0} bytes)' -f $img.Name, $img.Length)
    Write-Log ('Target: disk {0} "{1}", {2:N1} GB, bus {3}, {4}' -f $disk.Number, $disk.FriendlyName, ($disk.Size / 1GB), $disk.BusType, $disk.PartitionStyle)
    if ($disk.BusType -ne 'USB') { throw ('Disk {0} is on the {1} bus, not USB. Refusing.' -f $DiskNumber, $disk.BusType) }
    if ($disk.IsBoot -or $disk.IsSystem) { throw ('Disk {0} is a boot or system disk. Refusing.' -f $DiskNumber) }
    if ($disk.Size -lt $img.Length) { throw ('The stick holds {0:N0} bytes but the image is {1:N0} bytes. Too small.' -f $disk.Size, $img.Length) }

    Write-Log 'Wiping the partitions on the stick...'
    Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | ForEach-Object {
        Remove-PartitionAccessPath -DiskNumber $DiskNumber -PartitionNumber $_.PartitionNumber -AccessPath ('{0}:\' -f $_.DriveLetter) -ErrorAction SilentlyContinue
    }
    try {
        Clear-Disk -Number $DiskNumber -RemoveData -RemoveOEM -Confirm:$false
    } catch {
        Write-Log ('Clear-Disk failed ({0}); using diskpart clean instead' -f $_.Exception.Message)
        $out = ("select disk {0}`nclean`nexit`n" -f $DiskNumber) | diskpart | Out-String
        Write-Log ($out.Trim() -replace "\s+", ' ')
    }
    Set-Disk -Number $DiskNumber -IsReadOnly $false -ErrorAction SilentlyContinue
    Set-Disk -Number $DiskNumber -IsOffline $false -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    $device = '\\.\PhysicalDrive{0}' -f $DiskNumber
    $src = [System.IO.File]::Open($Image, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
    $dst = New-Object System.IO.FileStream($device, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite, $block, [System.IO.FileOptions]::WriteThrough)
    $buf = New-Object byte[] $block
    $first = New-Object byte[] $block
    $total = $img.Length
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $nextReport = 256MB

    # Keep the first block (partition table) for the end.
    $firstLen = $src.Read($first, 0, $block)
    if ($firstLen % 4096 -ne 0) { $pad = 4096 - ($firstLen % 4096); [Array]::Clear($first, $firstLen, $pad); $firstLen += $pad }
    $written = $firstLen
    if ($firstLen -lt $total) { [void]$dst.Seek($firstLen, [System.IO.SeekOrigin]::Begin) }
    Write-Log ('Writing {0:N0} MB in 4 MiB blocks...' -f ($total / 1MB))
    while ($true) {
        $n = $src.Read($buf, 0, $block)
        if ($n -le 0) { break }
        if ($n % 4096 -ne 0) { $pad = 4096 - ($n % 4096); [Array]::Clear($buf, $n, $pad); $n += $pad }
        $dst.Write($buf, 0, $n)
        $written += $n
        if ($written -ge $nextReport) {
            Write-Log ('  {0:N0} of {1:N0} MB written ({2:N0} MB/s)' -f ($written / 1MB), ($total / 1MB), ($written / 1MB / $watch.Elapsed.TotalSeconds))
            $nextReport += 256MB
        }
    }
    $dst.Flush($true)
    [void]$dst.Seek(0, [System.IO.SeekOrigin]::Begin)
    $dst.Write($first, 0, $firstLen)
    $dst.Flush($true)
    $dst.Dispose(); $src.Dispose()
    Write-Log ('Write finished: {0:N0} MB in {1:N0} s' -f ($written / 1MB), $watch.Elapsed.TotalSeconds)

    Write-Log 'Reading the stick back to verify every byte...'
    $rd = New-Object System.IO.FileStream($device, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite, $block, [System.IO.FileOptions]::None)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $remaining = [long]$total
    $watch.Restart()
    $nextReport = 512MB
    $read = [long]0
    while ($remaining -gt 0) {
        $toRead = [int][Math]::Min([long]$block, [long]([Math]::Ceiling($remaining / 4096.0) * 4096))
        $n = $rd.Read($buf, 0, $toRead)
        if ($n -le 0) { throw 'Short read from the stick during verification' }
        $use = [int][Math]::Min([long]$n, $remaining)
        [void]$sha.TransformBlock($buf, 0, $use, $null, 0)
        $remaining -= $use
        $read += $use
        if ($read -ge $nextReport) {
            Write-Log ('  {0:N0} of {1:N0} MB verified ({2:N0} MB/s)' -f ($read / 1MB), ($total / 1MB), ($read / 1MB / $watch.Elapsed.TotalSeconds))
            $nextReport += 512MB
        }
    }
    [void]$sha.TransformFinalBlock($buf, 0, 0)
    $actual = ([BitConverter]::ToString($sha.Hash)).Replace('-', '').ToLower()
    $rd.Dispose()

    if (-not $ExpectedSha256) {
        Write-Log 'Hashing the image file for comparison...'
        $ExpectedSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $Image).Hash
    }
    if ($actual -ne $ExpectedSha256.ToLower()) {
        throw ('Verification FAILED: the stick reads back as {0}, the image is {1}' -f $actual, $ExpectedSha256.ToLower())
    }
    Write-Log ('Verification OK: the stick matches the image, SHA-256 {0}' -f $actual)

    Update-Disk -Number $DiskNumber -ErrorAction SilentlyContinue
    $parts = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue
    Write-Log ('Windows now sees {0} partition(s) on the stick. Click Cancel if it offers to format one.' -f (($parts | Measure-Object).Count))
    Write-Log 'RESULT: OK'
    exit 0
} catch {
    Write-Log ('RESULT: FAILED  {0}' -f $_.Exception.Message)
    exit 1
}
