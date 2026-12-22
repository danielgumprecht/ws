#  ws.gump.at/svc - Disable unneeded Windows services, asks per topic first
#  Run as Administrator: irm ws.gump.at/svc | iex
#
#  - Asks for every topic whether it is needed. Only services of topics that are not
#    needed are disabled. Enter = the answer in capitals ([Y/n] = yes).
#  - Before anything is changed, the current start type of each service is saved to
#    ProgramData\ws\services. Run the script again and choose "Restore" to undo.
#  - Services that Windows itself, the network, updates, Defender, sound or the
#    ws.gump.at scripts (file sharing, network discovery, RDP) need are not in the list.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$BackupDir = Join-Path $env:ProgramData "ws\services"
$LogDir    = Join-Path $env:ProgramData "ws\logs"

# Topics: Question, default answer (Needed) and the services that are disabled if NOT needed.
# Topics with Ask = $false are never needed on a business PC and are disabled without asking.
$Topics = @(
    [pscustomobject]@{ Ask = $false; Question = 'Legacy and demo services (retail demo, parental controls, AllJoyn, media sharing, Insider program)'
        Needed = $false; Services = 'RetailDemo', 'WpcMonSvc', 'AJRouter', 'WMPNetworkSvc', 'wisvc' }

    [pscustomobject]@{ Ask = $true; Question = 'Send diagnostic data and error reports to Microsoft?'
        Needed = $false; Services = 'DiagTrack', 'dmwappushservice', 'WerSvc', 'diagnosticshub.standardcollector.service' }

    [pscustomobject]@{ Ask = $true; Question = 'Printing? (also needed for PDF printers like PDFCreator and Microsoft Print to PDF)'
        Needed = $true;  Services = 'Spooler', 'PrintNotify' }

    [pscustomobject]@{ Ask = $true; Question = 'Fax?'
        Needed = $false; Services = 'Fax' }

    [pscustomobject]@{ Ask = $true; Question = 'Scanner or webcam with WIA (scanning from Windows / Paint / Word)?'
        Needed = $true;  Services = 'stisvc' }

    [pscustomobject]@{ Ask = $true; Question = 'Bluetooth (headsets, mice, keyboards)?'
        Needed = $true;  Services = 'bthserv', 'BTAGService', 'BthAvctpSvc' }

    [pscustomobject]@{ Ask = $true; Question = 'Remote Desktop TO this PC (connecting from another PC to this one)?'
        Needed = $true;  Services = 'TermService', 'SessionEnv', 'UmRdpService' }

    [pscustomobject]@{ Ask = $true; Question = 'Smart cards and NFC (card readers, e-card, YubiKey with smart card, NFC payments)?'
        Needed = $true;  Services = 'SCardSvr', 'ScDeviceEnum', 'SCPolicySvc', 'SEMgrSvc' }

    [pscustomobject]@{ Ask = $true; Question = 'Fingerprint or face recognition (Windows Hello)?'
        Needed = $true;  Services = 'WbioSrvc' }

    [pscustomobject]@{ Ask = $true; Question = 'Location (maps, automatic time zone, weather)?'
        Needed = $false; Services = 'lfsvc', 'MapsBroker' }

    [pscustomobject]@{ Ask = $true; Question = 'Mobile broadband with a SIM card (LTE / 5G in the laptop) or phone calls via the PC?'
        Needed = $false; Services = 'WwanSvc', 'PhoneSvc' }

    [pscustomobject]@{ Ask = $true; Question = 'Sensors of laptops and tablets (auto rotation, automatic brightness)?'
        Needed = $true;  Services = 'SensorService', 'SensrSvc', 'SensorDataService' }

    [pscustomobject]@{ Ask = $true; Question = 'Xbox, Game Bar, mixed reality / VR?'
        Needed = $false; Services = 'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc', 'MixedRealityOpenXRSvc', 'spectrum' }

    [pscustomobject]@{ Ask = $true; Question = 'Offline files (folder redirection / offline copies of network folders in a domain)?'
        Needed = $false; Services = 'CscService' }

    [pscustomobject]@{ Ask = $true; Question = 'Windows Search index? (fast search in Start, Explorer and OUTLOOK - without it Outlook search is very slow)'
        Needed = $true;  Services = 'WSearch' }
)

# --- Helper functions ---

# Asks a yes/no question, Enter returns the default
function Read-YesNo {
    param([string]$Question, [bool]$Default)

    $Hint = if ($Default) { '[Y/n]' } else { '[y/N]' }
    while ($true) {
        $Answer = (Read-Host "$Question $Hint").Trim().ToLower()
        if (-not $Answer) { return $Default }
        if ($Answer -in 'y', 'yes', 'j', 'ja') { return $true }
        if ($Answer -in 'n', 'no', 'nein') { return $false }
        Write-Host "  Please answer y (yes) or n (no)." -ForegroundColor Yellow
    }
}

# Start type as sc.exe expects it, read from the registry (Set-Service can't show "delayed")
function Get-StartType {
    param([string]$Name)

    $Key = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$Name" -ErrorAction SilentlyContinue
    switch ($Key.Start) {
        0 { 'boot' }
        1 { 'system' }
        2 { if ($Key.DelayedAutostart -eq 1) { 'delayed-auto' } else { 'auto' } }
        3 { 'demand' }
        4 { 'disabled' }
    }
}

function Set-StartType {
    param([string]$Name, [string]$StartType)

    $Output = & sc.exe config "$Name" start= $StartType 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($Output | Out-String).Trim() }
}

# --- Start ---
New-Item -ItemType Directory -Path $BackupDir, $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("svc_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "ws.gump.at/svc: Disable unneeded Windows services." -ForegroundColor Cyan
    Write-Host "Log file: $LogFile"

    # --- Restore ---
    # Newest backup first: if a service is in several backups, the oldest (original) start type wins
    $Backups = @(Get-ChildItem -LiteralPath $BackupDir -Filter 'services_*.csv' -ErrorAction SilentlyContinue |
                 Sort-Object Name -Descending)
    if ($Backups) {
        Write-Host ""
        Write-Host "Backups of earlier runs exist: $($Backups.Name -join ', ')"
        if (Read-YesNo "Restore the original start types of these services instead?" $false) {
            foreach ($Backup in $Backups) {
                foreach ($Entry in Import-Csv -LiteralPath $Backup.FullName) {
                    try {
                        Set-StartType $Entry.Name $Entry.StartType
                        Write-Host "  [Restored: $($Entry.StartType)] $($Entry.Name)"
                    }
                    catch { Write-Warning "$($Entry.Name): $($_.Exception.Message)" }
                }
                # Keep the file for reference, but don't offer it again
                Rename-Item -LiteralPath $Backup.FullName -NewName ($Backup.Name + '.restored')
            }
            Write-Host "Restore completed. Reboot to start the services again." -ForegroundColor Green
            return
        }
    }

    # --- Questions ---
    Write-Host ""
    Write-Host "Answer for each topic whether it is needed on this PC. Enter = default (capital letter)." -ForegroundColor Cyan
    $ToDisable = New-Object System.Collections.Generic.List[object]

    foreach ($Topic in $Topics) {
        $Needed = if ($Topic.Ask) { Read-YesNo $Topic.Question $Topic.Needed } else { $false }
        if ($Needed) { continue }

        foreach ($Name in $Topic.Services) {
            $Service = Get-Service -Name $Name -ErrorAction SilentlyContinue
            if (-not $Service) { continue }   # not on this Windows edition / version
            $ToDisable.Add([pscustomobject]@{
                Name        = $Service.Name
                DisplayName = $Service.DisplayName
                StartType   = Get-StartType $Service.Name
                Topic       = $Topic.Question
            })
        }
    }

    $ToDisable = @($ToDisable | Where-Object StartType -ne 'disabled')
    if (-not $ToDisable) {
        Write-Host "Nothing to do: all services of the unneeded topics are already disabled." -ForegroundColor Green
        return
    }

    # --- Confirmation ---
    Write-Host ""
    Write-Host "These services will be disabled:" -ForegroundColor Cyan
    $ToDisable | Format-Table Name, DisplayName, @{ n = 'Current'; e = { $_.StartType } } -AutoSize | Out-Host
    if (-not (Read-YesNo "Disable these $($ToDisable.Count) services now?" $true)) {
        Write-Host "Cancelled, nothing was changed."
        return
    }

    # --- Backup and disable ---
    $BackupFile = Join-Path $BackupDir ("services_{0:yyyyMMdd_HHmmss}.csv" -f (Get-Date))
    $ToDisable | Select-Object Name, StartType | Export-Csv -LiteralPath $BackupFile -NoTypeInformation
    Write-Host "Backup of the current start types: $BackupFile"

    $Failed = 0
    foreach ($Service in $ToDisable) {
        try {
            Set-StartType $Service.Name 'disabled'
            Stop-Service -Name $Service.Name -Force -ErrorAction SilentlyContinue
            Write-Host "  [Disabled] $($Service.Name) - $($Service.DisplayName)"
        }
        catch {
            $Failed++
            Write-Warning "$($Service.Name): $($_.Exception.Message)"
        }
    }

    Write-Host ""
    Write-Host ("ws.gump.at/svc: {0} service(s) disabled, {1} failed." -f ($ToDisable.Count - $Failed), $Failed) -ForegroundColor Green
    Write-Host "To undo: run the script again and choose Restore."
}
finally {
    Stop-Transcript | Out-Null
}
