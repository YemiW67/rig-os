<#
  phase0-check.ps1 - read-only readiness check before installing rig-os next to Windows.

  It changes nothing. Run it in Windows PowerShell:
      powershell -ExecutionPolicy Bypass -File .\windows\phase0-check.ps1
  A few checks (EFI partition, TPM) give more detail when run as Administrator.
#>

$ErrorActionPreference = 'SilentlyContinue'
$actions = New-Object System.Collections.Generic.List[string]

function Write-Check([string]$status, [string]$label, [string]$detail) {
    $color = 'Gray'
    if ($status -eq 'OK') { $color = 'Green' }
    if ($status -eq 'ACTION') { $color = 'Yellow' }
    if ($status -eq 'WARN') { $color = 'Red' }
    Write-Host ("[{0,-6}] {1,-22} {2}" -f $status, $label, $detail) -ForegroundColor $color
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Write-Host "rig-os Phase 0 check (read-only). Administrator: $isAdmin`n"

# 1. Firmware mode and Secure Boot
$fwType = $env:firmware_type
if ($fwType -eq 'UEFI') { Write-Check 'OK' 'Firmware mode' 'UEFI' }
elseif ($fwType) { Write-Check 'WARN' 'Firmware mode' $fwType; $actions.Add('Windows is not booted in UEFI mode; dual-boot with Secure Boot needs UEFI.') }
else { Write-Check 'INFO' 'Firmware mode' 'Could not read (if Secure Boot shows On below, this is UEFI)' }

$sb = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State').UEFISecureBootEnabled
if ($sb -eq 1) { Write-Check 'OK' 'Secure Boot' 'On (keep it on: anti-cheat and BitLocker depend on it)' }
elseif ($sb -eq 0) { Write-Check 'ACTION' 'Secure Boot' 'Off'; $actions.Add('Turn Secure Boot ON in the BIOS before installing Linux (and only after BitLocker is suspended).') }
else { Write-Check 'INFO' 'Secure Boot' 'Could not read state' }

# 2. BitLocker on C: (Windows shell property; works without admin)
$blMap = @{ 0 = 'Not encryptable / unknown'; 1 = 'On'; 2 = 'Off'; 3 = 'Encrypting'; 4 = 'Decrypting'; 5 = 'Suspended'; 6 = 'On (locked)'; 8 = 'Waiting for activation' }
$bl = (New-Object -ComObject Shell.Application).NameSpace('C:').Self.ExtendedProperty('System.Volume.BitLockerProtection')
$blText = $blMap[[int]$bl]
if ($null -eq $blText) { $blText = "Unknown value $bl" }
if ($bl -eq 2) { Write-Check 'OK' 'BitLocker (C:)' 'Off' }
elseif ($bl -eq 5) { Write-Check 'OK' 'BitLocker (C:)' 'Suspended' }
elseif ($bl -eq 1 -or $bl -eq 6 -or $bl -eq 8) {
    Write-Check 'ACTION' 'BitLocker (C:)' $blText
    $actions.Add('BitLocker is on: save the recovery key OFF this PC (https://account.microsoft.com/devices/recoverykey or "manage-bde -protectors -get C:" as admin), then suspend it right before installing.')
}
else { Write-Check 'INFO' 'BitLocker (C:)' $blText }

# 3. Fast Startup (hybrid shutdown locks the NTFS disk and can confuse dual-boot)
$fs = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power').HiberbootEnabled
if ($fs -eq 0) { Write-Check 'OK' 'Fast Startup' 'Off' }
else { Write-Check 'ACTION' 'Fast Startup' 'On'; $actions.Add('Turn off Fast Startup: Control Panel > Power Options > Choose what the power buttons do > untick "Turn on fast startup".') }

# 4. Memory speed vs. the kit's rating (EXPO)
$dimms = Get-CimInstance Win32_PhysicalMemory
$belowRating = $false
foreach ($d in $dimms) {
    $rated = $null
    if ($d.PartNumber -match '(\d{4})C\d{2}') { $rated = [int]$Matches[1] }
    $now = [int]$d.ConfiguredClockSpeed
    $gb = [math]::Round($d.Capacity / 1GB)
    if ($rated -and $now -lt $rated) {
        $belowRating = $true
        Write-Check 'ACTION' 'Memory' ("{0} {1}GB running {2} MT/s, kit rated {3}" -f $d.PartNumber.Trim(), $gb, $now, $rated)
    } else {
        Write-Check 'OK' 'Memory' ("{0} {1}GB running {2} MT/s" -f $d.PartNumber.Trim(), $gb, $now)
    }
}
if ($belowRating) {
    $actions.Add('Enable EXPO in the MSI BIOS (OC / Memory settings), then stress-test memory in Windows before going further.')
}

# 5. Disk space for Linux
$c = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
$sizeGB = [math]::Round($c.Size / 1GB); $freeGB = [math]::Round($c.FreeSpace / 1GB)
Write-Check 'INFO' 'C: drive' ("{0} GB total, {1} GB free" -f $sizeGB, $freeGB)
if ($freeGB -lt 1000) { $actions.Add("Only $freeGB GB free on C:. Plan the Linux size around what Windows can actually give up (Disk Management > Shrink Volume shows the maximum).") }
else { $actions.Add('Shrink C: in Disk Management (diskmgmt.msc > right-click C: > Shrink Volume) to leave unallocated space for Linux; 2.5-3 TB is the plan if space allows.') }

$esp = Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
if ($esp) {
    foreach ($e in $esp) {
        $espMB = [math]::Round($e.Size / 1MB)
        Write-Check 'INFO' 'EFI partition' ("Disk {0} partition {1}: {2} MB" -f $e.DiskNumber, $e.PartitionNumber, $espMB)
        if ($espMB -lt 500) { $actions.Add("The Windows EFI partition is only $espMB MB. In the Linux installer, create a separate 1 GiB EFI partition for Linux in the free space instead of reusing it.") }
    }
}
else { Write-Check 'INFO' 'EFI partition' 'Not visible (run as Administrator to see it)' }

# 6. TPM (needed by BitLocker and by Easy Anti-Cheat Linux v2)
$tpm = Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftTpm' -ClassName Win32_Tpm
if ($tpm) { Write-Check 'OK' 'TPM' ("Present, spec {0}" -f $tpm.SpecVersion) }
else { Write-Check 'INFO' 'TPM' 'Not readable (run as Administrator to check)' }

# 7. CPU virtualization (SVM) - IOMMU itself must be checked in the BIOS
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$hv = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
if ($cpu.VirtualizationFirmwareEnabled -or $hv) { Write-Check 'OK' 'CPU virtualization' 'Enabled in firmware' }
else { Write-Check 'INFO' 'CPU virtualization' 'Not reported as enabled; turn on SVM and IOMMU in the BIOS' }
$actions.Add('In the BIOS, confirm IOMMU is Enabled (not Auto) - Easy Anti-Cheat Linux v2 requires it.')

# 8. Clock (Linux keeps the hardware clock in UTC; Windows uses local time by default)
$rtu = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation').RealTimeIsUniversal
if ($rtu -eq 1) { Write-Check 'OK' 'Hardware clock' 'UTC' }
else { Write-Check 'INFO' 'Hardware clock' 'Local time (Windows default); the clock will drift between OSes after dual-boot' ; $actions.Add('Optional: set Windows to keep the hardware clock in UTC (see SETUP.md, Phase 0) so the two systems agree on the time.') }

# 9. GPUs
foreach ($g in Get-CimInstance Win32_VideoController) { Write-Check 'INFO' 'GPU' $g.Name }

Write-Host "`nTo do before installing Linux:" -ForegroundColor Cyan
$i = 1
foreach ($a in $actions) { Write-Host ("  {0}. {1}" -f $i, $a); $i++ }
Write-Host "  $i. Make a full backup of the drive (image backup to an external disk)."
