#  ws.gump.at/cleanup - System cleanup
#  Run as Administrator: irm gump.at/cleanup | iex

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$TempFolderRetentionDays = 30          # C:\temp and C:\tmp: only delete files older than this
$SystemDrive = $env:SystemDrive        # e.g. "C:"
$LogDir      = Join-Path $env:ProgramData "ws\logs"

# --- Helper functions ---
$script:CleanupResults = New-Object System.Collections.Generic.List[object]

function Get-FolderSize {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum).Sum
    if ($sum) { return [int64]$sum } else { return 0 }
}

function Add-CleanupResult {
    param([string]$Label, [int64]$Before, [int64]$After)
    $freed = [math]::Max(0, $Before - $After)
    $script:CleanupResults.Add([pscustomobject]@{ Path = $Label; FreedMB = [math]::Round($freed / 1MB, 1) })
    if ($freed -gt 0) {
        Write-Host ("  {0,10:N1} MB  {1}" -f ($freed / 1MB), $Label)
    }
}

# Removes a path (or only its content) and records how much space was freed.
#   -ContentOnly    : keep the folder itself, delete everything inside
#   -OlderThanDays  : only delete files whose LastWriteTime AND CreationTime are older than X days
#                     (implies -ContentOnly; empty old subfolders are removed afterwards)
function Remove-CleanupItem {
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$ContentOnly,
        [int]$OlderThanDays = 0
    )

    if (-not (Test-Path -LiteralPath $Path)) { return }

    $before = Get-FolderSize $Path

    if ($OlderThanDays -gt 0) {
        $cutoff = (Get-Date).AddDays(-$OlderThanDays)

        # CreationTime is checked too: a file copied recently keeps its old LastWriteTime
        Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -lt $cutoff -and $_.CreationTime -lt $cutoff } |
            Remove-Item -Force -ErrorAction SilentlyContinue

        # Remove empty subfolders (deepest first) that are older than the cutoff
        Get-ChildItem -LiteralPath $Path -Recurse -Force -Directory -ErrorAction SilentlyContinue |
            Sort-Object { $_.FullName.Length } -Descending |
            Where-Object {
                $_.CreationTime -lt $cutoff -and
                -not (Get-ChildItem -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue | Select-Object -First 1)
            } |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }
    elseif ($ContentOnly) {
        Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }
    else {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
    }

    Add-CleanupResult -Label $Path -Before $before -After (Get-FolderSize $Path)
}

# Finds cache folders of Chromium based browsers / WebView2 apps below a "User Data" folder.
# Covers all profiles (Default, Profile 1, Profile 2, Guest Profile, WV2Profile_*, ...).
$ChromiumCacheFolderNames = @(
    'Cache', 'Code Cache', 'GPUCache', 'CacheStorage', 'ScriptCache',
    'ShaderCache', 'GrShaderCache', 'GraphiteDawnCache', 'DawnCache', 'DawnGraphiteCache', 'DawnWebGPUCache'
)

function Get-ChromiumCacheFolders {
    param([string]$UserDataPath)
    if (-not (Test-Path -LiteralPath $UserDataPath)) { return @() }
    Get-ChildItem -LiteralPath $UserDataPath -Recurse -Depth 2 -Force -Directory -ErrorAction SilentlyContinue |
        Where-Object { $ChromiumCacheFolderNames -contains $_.Name } |
        Select-Object -ExpandProperty FullName
}

# --- Start ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("cleanup_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "Starting system cleanup..." -ForegroundColor Cyan
    Write-Host "Log file: $LogFile"

    $DriveName = $SystemDrive.TrimEnd(':')
    $before = (Get-PSDrive $DriveName).Free

    # --- Windows Update cache ---
    Write-Host "Stopping Windows Update services and cleaning up the update download cache..." -ForegroundColor Cyan

    $UpdateServices = @('wuauserv', 'bits', 'CryptSvc')
    $RunningUpdateServices = @(Get-Service -Name $UpdateServices -ErrorAction SilentlyContinue |
                               Where-Object Status -eq 'Running' |
                               Select-Object -ExpandProperty Name)
    try {
        Stop-Service -Name $UpdateServices -Force -ErrorAction Stop
        Remove-CleanupItem -Path "$env:windir\SoftwareDistribution\Download" -ContentOnly
    }
    catch {
        Write-Warning "Could not stop the Windows Update services, skipping the update cache: $($_.Exception.Message)"
    }
    finally {
        Write-Host "Starting Windows Update services again..." -ForegroundColor Cyan
        foreach ($svc in $RunningUpdateServices) {
            Start-Service -Name $svc -ErrorAction SilentlyContinue
        }
    }

    # --- Delivery Optimization cache ---
    Write-Host "Cleaning up the Delivery Optimization cache..." -ForegroundColor Cyan

    $DoCachePath = "$env:windir\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"
    if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
        $doBefore = Get-FolderSize $DoCachePath
        Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue
        Add-CleanupResult -Label "Delivery Optimization cache" -Before $doBefore -After (Get-FolderSize $DoCachePath)
    }
    else {
        Write-Warning "Delete-DeliveryOptimizationCache is not available on this system, skipping."
    }

    # --- System temp, logs and error reports ---
    Write-Host "Cleaning up system temp files, logs and error reports..." -ForegroundColor Cyan

    Remove-CleanupItem -Path "$env:windir\Temp" -ContentOnly
    Remove-CleanupItem -Path "$env:ProgramData\Microsoft\Windows\WER\ReportArchive" -ContentOnly
    Remove-CleanupItem -Path "$env:ProgramData\Microsoft\Windows\WER\ReportQueue" -ContentOnly
    Remove-CleanupItem -Path "$env:ProgramData\Microsoft\Windows\WER\Temp" -ContentOnly

    # Old CBS logs (the active CBS.log is locked by Windows and stays)
    Get-ChildItem -Path "$env:windir\Logs\CBS" -Force -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'CbsPersist_*' -or $_.Extension -eq '.cab' } |
        ForEach-Object { Remove-CleanupItem -Path $_.FullName }

    # --- Per user: temp, browser caches, Teams cache, crash dumps ---
    Write-Host "Cleaning up temp files and caches of all user profiles..." -ForegroundColor Cyan

    $RunningApps = @(Get-Process -Name chrome, msedge, brave, firefox, Teams, ms-teams -ErrorAction SilentlyContinue |
                     Select-Object -ExpandProperty ProcessName -Unique)
    if ($RunningApps.Count -gt 0) {
        Write-Warning ("Still running: {0}. Files in use will be skipped - close these apps for a better result." -f ($RunningApps -join ', '))
    }

    $UserProfiles = Get-CimInstance -ClassName Win32_UserProfile -Filter "Special = FALSE" -ErrorAction SilentlyContinue |
                    Where-Object { $_.LocalPath -and (Test-Path -LiteralPath $_.LocalPath) } |
                    Select-Object -ExpandProperty LocalPath

    foreach ($ProfilePath in $UserProfiles) {
        Write-Host "  Profile: $ProfilePath" -ForegroundColor DarkCyan
        $Local   = Join-Path $ProfilePath "AppData\Local"
        $Roaming = Join-Path $ProfilePath "AppData\Roaming"

        # Temp, crash dumps and error reports
        Remove-CleanupItem -Path "$Local\Temp" -ContentOnly
        Remove-CleanupItem -Path "$Local\CrashDumps" -ContentOnly
        Remove-CleanupItem -Path "$Local\Microsoft\Windows\WER" -ContentOnly

        # Chromium based browsers (all profiles)
        $ChromiumUserData = @(
            "$Local\Google\Chrome\User Data",
            "$Local\Microsoft\Edge\User Data",
            "$Local\BraveSoftware\Brave-Browser\User Data"
        )
        foreach ($UserData in $ChromiumUserData) {
            foreach ($CacheDir in (Get-ChromiumCacheFolders $UserData)) {
                Remove-CleanupItem -Path $CacheDir -ContentOnly
            }
        }

        # Firefox (cache lives in Local, profile data in Roaming stays untouched)
        Get-ChildItem -LiteralPath "$Local\Mozilla\Firefox\Profiles" -Directory -Force -ErrorAction SilentlyContinue |
            ForEach-Object {
                Remove-CleanupItem -Path (Join-Path $_.FullName "cache2") -ContentOnly
                Remove-CleanupItem -Path (Join-Path $_.FullName "startupCache") -ContentOnly
                Remove-CleanupItem -Path (Join-Path $_.FullName "thumbnails") -ContentOnly
            }

        # Microsoft Teams classic
        foreach ($TeamsDir in @('Cache', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage', 'tmp')) {
            Remove-CleanupItem -Path "$Roaming\Microsoft\Teams\$TeamsDir" -ContentOnly
        }

        # New Microsoft Teams (WebView2 caches only, sign-in and settings stay)
        foreach ($CacheDir in (Get-ChromiumCacheFolders "$Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView")) {
            Remove-CleanupItem -Path $CacheDir -ContentOnly
        }
    }

    # --- Recycle bin (ask first) ---
    $answer = 'n'
    try {
        $answer = Read-Host "Empty the recycle bin of ALL users on ALL drives? (y/n)"
    }
    catch {
        Write-Warning "No interactive input possible, recycle bin is NOT emptied."
    }
    if ($answer -match '^(y|yes|j|ja)$') {
        Write-Host "Emptying recycle bin..." -ForegroundColor Cyan
        Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    }
    else {
        Write-Host "Recycle bin is kept." -ForegroundColor Yellow
    }

    # --- Temp folders on the system drive: only old files, folder stays ---
    Write-Host "Cleaning up files older than $TempFolderRetentionDays days in $SystemDrive\temp and $SystemDrive\tmp..." -ForegroundColor Cyan

    Remove-CleanupItem -Path "$SystemDrive\temp" -OlderThanDays $TempFolderRetentionDays
    Remove-CleanupItem -Path "$SystemDrive\tmp"  -OlderThanDays $TempFolderRetentionDays

    # --- Other leftover folders on the system drive ---
    Write-Host "Cleaning up leftover folders on $SystemDrive..." -ForegroundColor Cyan

    foreach ($Folder in @('Log Files', 'system.sav', 'OneDriveTemp', 'ProgramDataLogs', 'W11')) {
        Remove-CleanupItem -Path "$SystemDrive\$Folder"
    }

    # --- Hide vendor/system folders on the system drive (cosmetic, does not protect them) ---
    Write-Host "Hiding vendor and system folders on $SystemDrive..." -ForegroundColor Cyan

    foreach ($Folder in @('inetpub', 'PerfLogs', 'Intel', 'AMD')) {
        $FolderPath = "$SystemDrive\$Folder"
        if (Test-Path -LiteralPath $FolderPath) {
            $Item = Get-Item -LiteralPath $FolderPath -Force
            $Item.Attributes = $Item.Attributes -bor [System.IO.FileAttributes]::Hidden
        }
    }

    # --- Vendor specific leftovers ---
    Write-Host "Cleaning up vendor-specific temporary files..." -ForegroundColor Cyan

    foreach ($Folder in @('hpswsetup', 'nabletemp', 'SWSetup', 'compaq', 'hp')) {
        Remove-CleanupItem -Path "$SystemDrive\$Folder"
    }

    # --- Windows integrated tools ---
    Write-Host "Windows Integrated Tools" -ForegroundColor Green

    $Path = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches"

    Get-ChildItem $Path | ForEach-Object {
        New-ItemProperty `
            -Path $_.PsPath `
            -Name "StateFlags0001" `
            -Value 2 `
            -PropertyType DWord `
            -Force | Out-Null
    }

    if (Get-Command cleanmgr.exe -ErrorAction SilentlyContinue) {
        Write-Host "Running Disk Cleanup (cleanmgr), this can take a while..." -ForegroundColor Cyan
        $Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        Start-Process cleanmgr.exe -ArgumentList '/sagerun:1' | Out-Null
        Start-Sleep -Seconds 5
        # Wait for all cleanmgr processes (it can start a child process) and show a status every 30 seconds
        while (Get-Process -Name cleanmgr -ErrorAction SilentlyContinue) {
            Start-Sleep -Seconds 30
            if (Get-Process -Name cleanmgr -ErrorAction SilentlyContinue) {
                Write-Host ("  Disk Cleanup is still running... {0:hh\:mm\:ss} elapsed" -f $Stopwatch.Elapsed)
            }
        }
        Write-Host ("Disk Cleanup finished after {0:hh\:mm\:ss}." -f $Stopwatch.Elapsed) -ForegroundColor Cyan
    }
    else {
        Write-Warning "cleanmgr.exe is not available on this system (e.g. Server Core), skipping Disk Cleanup."
    }

    DISM /Online /Cleanup-Image /StartComponentCleanup /ResetBase

    # --- Summary ---
    Write-Host "System cleanup completed!" -ForegroundColor Green

    $Freed = $script:CleanupResults | Where-Object FreedMB -gt 0 | Sort-Object FreedMB -Descending
    if ($Freed) {
        Write-Host "Freed per path (without Disk Cleanup / DISM / recycle bin):" -ForegroundColor Cyan
        $Freed | Format-Table -AutoSize | Out-Host
    }

    '{0:N2} GB freed up on {1}' -f (((Get-PSDrive $DriveName).Free - $before) / 1GB), $SystemDrive
}
finally {
    Stop-Transcript | Out-Null
}
