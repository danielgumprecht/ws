#  ws.gump.at/pnp - Remove ghost devices and old, unused drivers
#  Run as Administrator: irm ws.gump.at/pnp | iex
#
#  1. Removes PnP devices that are no longer present (ghost devices, e.g. old USB devices,
#     old network adapters, devices of a previous mainboard). Windows reinstalls them
#     automatically when the hardware is connected again.
#  2. Removes the OneNote printers.
#  3. Removes older versions of third party drivers from the driver store when a newer
#     version of the same driver is installed. Drivers that are still used by a device
#     are never deleted (pnputil refuses that without /force, which is never used here).

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$DryRun              = $false                  # $true: only show what would be removed
$RemoveGhostDevices  = $true
$RemoveOldDrivers    = $true
$PrinterNamePatterns = @('*OneNote*')          # printers (and their PnP devices) to remove
$KeepDriverClasses   = @('Printer')            # never delete drivers of these classes (print spooler keeps its own references)
$LogDir              = Join-Path $env:ProgramData "ws\logs"

# --- Helper functions ---
$script:Results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param([string]$Type, [string]$Name, [string]$Status)
    $script:Results.Add([pscustomobject]@{ Type = $Type; Name = $Name; Status = $Status })
}

# Runs pnputil, hides its output on success and returns a status text.
# Exit code 3010 = success, reboot required.
function Invoke-PnpUtil {
    param([Parameter(Mandatory)][string[]]$Arguments)

    if ($DryRun) { return 'DryRun' }

    $output = & pnputil.exe @Arguments 2>&1
    switch ($LASTEXITCODE) {
        0       { return 'Removed' }
        3010    { $script:RebootRequired = $true; return 'Removed (reboot required)' }
        default {
            Write-Host ($output | Out-String).Trim() -ForegroundColor DarkGray
            return "Failed ($LASTEXITCODE)"
        }
    }
}

function Remove-Device {
    param([Parameter(Mandatory)]$Device, [string]$Type = 'Device')

    $name   = if ($Device.FriendlyName) { $Device.FriendlyName } else { $Device.InstanceId }
    $status = Invoke-PnpUtil -Arguments '/remove-device', $Device.InstanceId
    Write-Host ("  [{0}] {1} ({2})" -f $status, $name, $Device.Class)
    Add-Result -Type $Type -Name $name -Status $status
}

# --- Start ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("pnp_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "Starting device and driver cleanup..." -ForegroundColor Cyan
    Write-Host "Log file: $LogFile"
    if ($DryRun) { Write-Host "DRY RUN: nothing will be removed." -ForegroundColor Yellow }

    $script:RebootRequired = $false

    # pnputil /remove-device exists since Windows 10 2004 (build 19041)
    $Build = [Environment]::OSVersion.Version.Build
    $CanRemoveDevices = $Build -ge 19041
    if (-not $CanRemoveDevices) {
        Write-Warning "pnputil /remove-device needs Windows 10 2004 / Server 2022 or newer (this is build $Build). Skipping device removal."
    }

    # --- OneNote printers ---
    Write-Host "Removing printers: $($PrinterNamePatterns -join ', ')" -ForegroundColor Cyan

    foreach ($Pattern in $PrinterNamePatterns) {
        foreach ($Printer in @(Get-Printer -Name $Pattern -ErrorAction SilentlyContinue)) {
            $status = 'DryRun'
            if (-not $DryRun) {
                try   { Remove-Printer -InputObject $Printer -ErrorAction Stop; $status = 'Removed' }
                catch { $status = "Failed: $($_.Exception.Message)" }
            }
            Write-Host ("  [{0}] {1}" -f $status, $Printer.Name)
            Add-Result -Type 'Printer' -Name $Printer.Name -Status $status
        }

        # Leftover print queue devices (also the ghost ones)
        if ($CanRemoveDevices) {
            Get-PnpDevice -Class PrintQueue -ErrorAction SilentlyContinue |
                Where-Object { $_.FriendlyName -like $Pattern } |
                ForEach-Object { Remove-Device -Device $_ -Type 'PrintQueue' }
        }
    }

    # --- Ghost devices ---
    if ($RemoveGhostDevices -and $CanRemoveDevices) {
        Write-Host "Removing non-present PnP devices..." -ForegroundColor Cyan

        $GhostDevices = @(Get-PnpDevice -ErrorAction SilentlyContinue |
                          Where-Object { -not $_.Present } |
                          Sort-Object Class, FriendlyName)

        Write-Host "  Found $($GhostDevices.Count) non-present devices."
        foreach ($Device in $GhostDevices) {
            Remove-Device -Device $Device -Type 'GhostDevice'
        }
    }

    # --- Old driver versions in the driver store ---
    if ($RemoveOldDrivers) {
        Write-Host "Searching for old driver versions in the driver store..." -ForegroundColor Cyan

        # Read after the device removal, so drivers that were only used by ghost devices count as unused.
        # Get-WindowsDriver returns objects, independent of the system language (pnputil /enum-drivers is not).
        $UsedInfs = @{}
        Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue |
            Where-Object InfName |
            ForEach-Object { $UsedInfs[$_.InfName.ToLower()] = $true }

        $Drivers = @(Get-WindowsDriver -Online -ErrorAction SilentlyContinue)

        # Same driver = same original inf name, provider and class
        $Groups = $Drivers |
            Where-Object { $KeepDriverClasses -notcontains $_.ClassName } |
            Group-Object { '{0}|{1}|{2}' -f (Split-Path $_.OriginalFileName -Leaf), $_.ProviderName, $_.ClassName } |
            Where-Object Count -gt 1

        foreach ($Group in $Groups) {
            $Sorted = @($Group.Group | Sort-Object `
                @{ Expression = { try { [version]$_.Version } catch { [version]'0.0' } }; Descending = $true },
                @{ Expression = { $_.Date }; Descending = $true })

            $Newest = $Sorted[0]
            foreach ($Old in ($Sorted | Select-Object -Skip 1)) {
                $name = '{0} {1} ({2}, {3} -> newest {4})' -f $Old.ProviderName, (Split-Path $Old.OriginalFileName -Leaf),
                        $Old.Driver, $Old.Version, $Newest.Version

                if ($UsedInfs.ContainsKey($Old.Driver.ToLower())) {
                    $status = 'Skipped (in use)'
                }
                else {
                    # No /force: pnputil refuses to delete a driver that is still in use
                    $status = Invoke-PnpUtil -Arguments '/delete-driver', $Old.Driver
                }
                Write-Host ("  [{0}] {1}" -f $status, $name)
                Add-Result -Type 'Driver' -Name $name -Status $status
            }
        }

        if (-not $Groups) { Write-Host "  No old driver versions found." }
    }

    # --- Summary ---
    Write-Host "Device and driver cleanup completed!" -ForegroundColor Green

    if ($script:Results.Count) {
        $script:Results |
            Group-Object Type, { ($_.Status -split '[ :(]')[0] } |
            Sort-Object Name |
            Select-Object @{ n = 'Type / Status'; e = { $_.Name } }, Count |
            Format-Table -AutoSize | Out-Host

        $Failed = $script:Results | Where-Object Status -like 'Failed*'
        if ($Failed) {
            Write-Warning "$(@($Failed).Count) item(s) could not be removed, see the log: $LogFile"
        }
    }
    else {
        Write-Host "Nothing to remove."
    }

    if ($script:RebootRequired) {
        Write-Warning "A reboot is required to finish the cleanup."
    }
}
finally {
    Stop-Transcript | Out-Null
}
