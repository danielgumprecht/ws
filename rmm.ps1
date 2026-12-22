#  ws.gump.at/rmm - Remove N-able (N-central / N-sight RMM, Take Control, PME, Ecosystem Agent, Web Protection)
#  Run as Administrator: irm gump.at/rmm | iex
#
#  Only runs if ConnectWise Automate (service LTService) is installed, so a PC never ends up
#  without a remote management agent. Steps:
#    1. Try the silent uninstallers (MSI / Inno Setup) with a timeout
#    2. Disable and stop the services, kill the processes
#    3. Delete the services, scheduled tasks, Programs and Features entries and registry keys
#    4. Delete the program folders
#  Locked files are removed after a reboot: run the script again then.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$RequireCwa              = $true   # only remove N-able if ConnectWise Automate is installed
$UninstallTimeoutSeconds = 120     # per uninstaller; they often hang, the cleanup follows anyway
$LogDir                  = Join-Path $env:ProgramData "ws\logs"

$Processes = @(
    'PME.Agent', 'FileCacheServiceAgent', 'RequestHandlerAgent'
    'EcosystemAgent', 'EcosystemAgentMaintenance'
    'SolarWinds.MSP.Ecosystem.WindowsAgent', 'SolarWinds.MSP.Ecosystem.WindowsAgentMaint'
    'ASupSrvc', 'BASupSrvc', 'BASupSrvcCnfg', 'BASupSrvcUpdater'
    'TCLauncherHelper', 'TakeControlRDLdr', 'TakeControlRDViewer'
    'winagent', 'WebProtection', 'concentrator', 'Au_'
)

$Services = @(
    'PME.Agent.PmeService'
    'SolarWinds.MSP.CacheService', 'SolarWinds.MSP.RpcServerService'
    'SolarWinds.MSP.Ecosystem.WindowsAgent', 'SolarWinds.MSP.Ecosystem.WindowsAgentMaint'
    'EcosystemAgent', 'EcosystemAgentMaintenance'
    'BASupportExpressStandaloneService_LOGICnow', 'BASupportExpressSrvcUpdater_LOGICnow'
    'Advanced Monitoring Agent', 'Advanced Monitoring Agent Web Protection'
    'WebProtection', 'svcDrydock'
    'Windows Agent Service', 'Windows Agent Maintenance Service'   # N-central Windows Agent
)

$Folders = @(
    "${env:ProgramFiles}\Advanced Monitoring Agent Web Protection"
    "${env:ProgramFiles}\Advanced Monitoring Agent"
    "${env:ProgramFiles}\N-able"
    "${env:ProgramFiles}\N-able Technologies"
    "${env:ProgramFiles}\SolarWinds MSP"
    "${env:ProgramFiles(x86)}\Advanced Monitoring Agent GP"
    "${env:ProgramFiles(x86)}\Advanced Monitoring Agent"
    "${env:ProgramFiles(x86)}\Take Control Agent"
    "${env:ProgramFiles(x86)}\BeAnywhere Support Express"
    "${env:ProgramFiles(x86)}\MspPlatform"
    "${env:ProgramFiles(x86)}\N-able"
    "${env:ProgramFiles(x86)}\N-able Technologies"
    "${env:ProgramFiles(x86)}\SolarWinds MSP"
    "$env:ProgramData\AdvancedMonitoringAgentWebProtection"
    "$env:ProgramData\GetSupportService_Common_LOGICnow"
    "$env:ProgramData\GetSupportService_Common"
    "$env:ProgramData\GetSupportService_LOGICnow"
    "$env:ProgramData\GetSupportService"
    "$env:ProgramData\MspPlatform"
    "$env:ProgramData\MSPEcosystem"
    "$env:ProgramData\SolarWinds MSP"
    "$env:ProgramData\N-able"
    "$env:ProgramData\N-able Technologies"
)

$RegistryKeys = @(
    'HKLM:\SOFTWARE\N-able Technologies', 'HKLM:\SOFTWARE\WOW6432Node\N-able Technologies'
    'HKLM:\SOFTWARE\N-able',              'HKLM:\SOFTWARE\WOW6432Node\N-able'
    'HKLM:\SOFTWARE\SolarWinds MSP',      'HKLM:\SOFTWARE\WOW6432Node\SolarWinds MSP'
    'HKLM:\SOFTWARE\MspPlatform',         'HKLM:\SOFTWARE\WOW6432Node\MspPlatform'
)

# Programs and Features entries with one of these publishers are uninstalled / removed
$Publishers = '*N-able*', '*SolarWinds MSP*', '*LogicNow*', '*BeAnywhere*'

# --- Helper functions ---
$script:Results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param([string]$Type, [string]$Name, [string]$Result)
    $script:Results.Add([pscustomobject]@{ Type = $Type; Name = $Name; Result = $Result })
    Write-Host ("  [{0}] {1}" -f $Result, $Name)
}

# True if a path lies in one of the N-able folders
function Test-NableFolder {
    param([string]$Path)
    if (-not $Path) { return $false }
    $Path = $Path.Trim('"', ' ')
    foreach ($Folder in $Folders) { if ($Path -like "$Folder\*") { return $true } }
    return $false
}

function Get-NableUninstallEntries {
    $Roots = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
             'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    foreach ($Root in $Roots) {
        Get-ChildItem -LiteralPath $Root -ErrorAction SilentlyContinue | ForEach-Object {
            $Entry = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if (-not $Entry.DisplayName) { return }
            $Match = $false
            foreach ($Publisher in $Publishers) { if ($Entry.Publisher -like $Publisher) { $Match = $true } }
            if ($Match -or (Test-NableFolder $Entry.InstallLocation)) { $Entry }
        }
    }
}

# Runs an uninstaller and kills it after the timeout. Returns a result text.
function Invoke-Uninstaller {
    param([string]$FilePath, [string]$Arguments)

    $Process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -PassThru -WindowStyle Hidden -ErrorAction Stop
    if (-not $Process.WaitForExit($UninstallTimeoutSeconds * 1000)) {
        $Process | Stop-Process -Force -ErrorAction SilentlyContinue
        return "Timeout after $UninstallTimeoutSeconds s"
    }
    switch ($Process.ExitCode) {
        0       { 'Uninstalled' }
        1605    { 'Already uninstalled' }
        3010    { 'Uninstalled (reboot required)' }
        default { "Uninstaller exit code $($Process.ExitCode)" }
    }
}

# --- Start ---
if ($RequireCwa -and -not (Get-Service -Name 'LTService' -ErrorAction SilentlyContinue)) {
    Write-Host "ConnectWise Automate (LTService) not found. Stopping script, N-able stays installed." -ForegroundColor Red
    return
}

New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("rmm_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "CWA service exists. Removing N-able..." -ForegroundColor Cyan
    Write-Host "Log file: $LogFile"

    # --- 1. Silent uninstallers ---
    Write-Host "Trying the silent uninstallers..." -ForegroundColor Cyan
    foreach ($Entry in @(Get-NableUninstallEntries)) {
        $Result = 'No silent uninstaller'
        try {
            # msiexec check first: the GUID match must be the last -match, it fills $Matches
            if ($Entry.UninstallString -match 'msiexec' -and $Entry.UninstallString -match '\{[0-9A-Fa-f\-]{36}\}') {
                $Result = Invoke-Uninstaller 'msiexec.exe' "/x $($Matches[0]) /qn /norestart"
            }
            elseif ($Entry.QuietUninstallString) {
                # "C:\path\unins000.exe" /SILENT  ->  file and arguments
                if ($Entry.QuietUninstallString -match '^\s*"([^"]+)"\s*(.*)$' -or $Entry.QuietUninstallString -match '^\s*(\S+)\s*(.*)$') {
                    if (Test-Path -LiteralPath $Matches[1]) { $Result = Invoke-Uninstaller $Matches[1] $Matches[2] }
                    else { $Result = 'Uninstaller missing' }
                }
            }
            elseif ($Entry.UninstallString -match 'unins\d+\.exe') {
                # Inno Setup
                $Exe = ($Entry.UninstallString -replace '"', '').Trim()
                $Exe = $Exe.Substring(0, $Exe.ToLower().IndexOf('.exe') + 4)
                if (Test-Path -LiteralPath $Exe) { $Result = Invoke-Uninstaller $Exe '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
                else { $Result = 'Uninstaller missing' }
            }
        }
        catch { $Result = "Failed: $($_.Exception.Message)" }
        Add-Result 'Uninstall' $Entry.DisplayName $Result
    }

    # Services: fixed list plus every service whose program lies in an N-able folder
    $AllServices = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue)
    $NableServices = @($AllServices | Where-Object {
        $Services -contains $_.Name -or $Services -contains $_.DisplayName -or (Test-NableFolder (($_.PathName -split '\.exe', 2)[0] + '.exe'))
    })

    # --- 2. Disable and stop services, kill processes ---
    Write-Host "Disabling and stopping N-able services and processes..." -ForegroundColor Cyan
    foreach ($Service in $NableServices) {
        # Disable first, otherwise the recovery options start them again
        Set-Service -Name $Service.Name -StartupType Disabled -ErrorAction SilentlyContinue
        Stop-Service -Name $Service.Name -Force -NoWait -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 5

    Get-Process -ErrorAction SilentlyContinue |
        Where-Object { $Processes -contains $_.Name -or (Test-NableFolder $_.Path) } |
        ForEach-Object {
            $Proc = $_   # in catch, $_ is the error
            try   { Stop-Process -Id $Proc.Id -Force -ErrorAction Stop; Add-Result 'Process' $Proc.Name 'Killed' }
            catch { Add-Result 'Process' $Proc.Name "Failed: $($_.Exception.Message)" }
        }

    # --- 3. Services, scheduled tasks, Programs and Features, registry ---
    Write-Host "Deleting services..." -ForegroundColor Cyan
    foreach ($Service in $NableServices) {
        $Output = & sc.exe delete "$($Service.Name)" 2>&1
        switch ($LASTEXITCODE) {
            0       { Add-Result 'Service' $Service.Name 'Deleted' }
            1072    { Add-Result 'Service' $Service.Name 'Marked for deletion (reboot)' }
            default { Add-Result 'Service' $Service.Name "Failed: $(($Output | Out-String).Trim())" }
        }
    }

    Write-Host "Deleting scheduled tasks..." -ForegroundColor Cyan
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.Actions | Where-Object { Test-NableFolder $_.Execute } } |
        ForEach-Object {
            $Task = $_   # in catch, $_ is the error
            try   { Unregister-ScheduledTask -InputObject $Task -Confirm:$false -ErrorAction Stop; Add-Result 'Task' "$($Task.TaskPath)$($Task.TaskName)" 'Deleted' }
            catch { Add-Result 'Task' "$($Task.TaskPath)$($Task.TaskName)" "Failed: $($_.Exception.Message)" }
        }

    Write-Host "Removing leftover Programs and Features entries and registry keys..." -ForegroundColor Cyan
    foreach ($Entry in @(Get-NableUninstallEntries)) {
        Remove-Item -LiteralPath $Entry.PSPath -Recurse -Force -ErrorAction SilentlyContinue
        Add-Result 'Programs entry' $Entry.DisplayName $(if (Test-Path -LiteralPath $Entry.PSPath) { 'Failed' } else { 'Removed' })
    }
    foreach ($Key in $RegistryKeys | Where-Object { Test-Path -LiteralPath $_ }) {
        Remove-Item -LiteralPath $Key -Recurse -Force -ErrorAction SilentlyContinue
        Add-Result 'Registry' $Key $(if (Test-Path -LiteralPath $Key) { 'Failed' } else { 'Removed' })
    }

    # --- 4. Folders ---
    Write-Host "Removing N-able install locations..." -ForegroundColor Cyan
    $RebootRequired = $false
    foreach ($Folder in $Folders | Where-Object { Test-Path -LiteralPath $_ }) {
        Remove-Item -LiteralPath $Folder -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $Folder) {
            Add-Result 'Folder' $Folder 'Still exists (locked)'
            $RebootRequired = $true
        }
        else { Add-Result 'Folder' $Folder 'Removed' }
    }

    # --- Summary ---
    Write-Host ""
    if (-not $script:Results.Count) {
        Write-Host "No N-able components found." -ForegroundColor Green
    }
    else {
        $script:Results | Group-Object Type | ForEach-Object {
            Write-Host ("{0,-15} {1}" -f $_.Name, (($_.Group | Group-Object Result | ForEach-Object { "$($_.Count)x $($_.Name)" }) -join ', '))
        }
    }

    if ($RebootRequired -or ($script:Results | Where-Object Result -like '*reboot*')) {
        Write-Warning "Some files are still locked. Reboot and run the script again to finish the removal."
    }
    else {
        Write-Host "N-able removal completed." -ForegroundColor Green
    }
}
finally {
    Stop-Transcript | Out-Null
}
