#  ws.gump.at/cleanup - System cleanup
#  Run as Administrator: irm ws.gump.at/cleanup | iex

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$TempFolderRetentionDays = 30          # C:\temp and C:\tmp: only delete files older than this
$DiskCleanupMaxMinutes   = 60          # Disk Cleanup (cleanmgr) can hang forever: stop it after this time
$SystemDrive = $env:SystemDrive        # e.g. "C:"
$LogDir      = Join-Path $env:ProgramData "ws\logs"

# --- Helper functions ---
$script:CleanupResults = New-Object System.Collections.Generic.List[object]
$script:FailedSteps    = New-Object System.Collections.Generic.List[string]

# Runs one step. An error only ends this step, the cleanup goes on with the next one.
# (Some errors ignore -ErrorAction SilentlyContinue and would end the whole script otherwise.)
function Invoke-Step {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Action)

    Write-Host $Name -ForegroundColor Cyan
    try { & $Action }
    catch {
        Write-Warning "$Name failed: $($_.Exception.Message)"
        $script:FailedSteps.Add("$Name $($_.Exception.Message)")
    }
}

function Get-FolderSize {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum).Sum
    if ($sum) { return [int64]$sum } else { return 0 }
}

function Add-CleanupResult {
    param([string]$Label, [int64]$Before, [int64]$After)
    # [int64]0: with a plain 0 Windows PowerShell 5.1 calculates in Int32 and fails above 2 GB
    $freed = [math]::Max([int64]0, $Before - $After)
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

    try {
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
            # One by one with try/catch: Windows PowerShell 5.1 throws on some links and junctions
            foreach ($Item in @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
                try { Remove-Item -LiteralPath $Item.FullName -Recurse -Force -ErrorAction SilentlyContinue }
                catch { Write-Host "  Skipped $($Item.FullName): $($_.Exception.Message)" -ForegroundColor DarkYellow }
            }
        }
        else {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    catch { Write-Host "  Skipped ${Path}: $($_.Exception.Message)" -ForegroundColor DarkYellow }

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
    Invoke-Step "Stopping Windows Update services and cleaning up the update download cache..." {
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
    }

    # --- Delivery Optimization cache ---
    Invoke-Step "Cleaning up the Delivery Optimization cache..." {
        $DoCachePath = "$env:windir\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"
        if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) {
            $doBefore = Get-FolderSize $DoCachePath
            Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue
            Add-CleanupResult -Label "Delivery Optimization cache" -Before $doBefore -After (Get-FolderSize $DoCachePath)
        }
        else {
            Write-Warning "Delete-DeliveryOptimizationCache is not available on this system, skipping."
        }
    }

    # --- System temp, logs and error reports ---
    Invoke-Step "Cleaning up system temp files, logs and error reports..." {
        Remove-CleanupItem -Path "$env:windir\Temp" -ContentOnly
        Remove-CleanupItem -Path "$env:ProgramData\Microsoft\Windows\WER\ReportArchive" -ContentOnly
        Remove-CleanupItem -Path "$env:ProgramData\Microsoft\Windows\WER\ReportQueue" -ContentOnly
        Remove-CleanupItem -Path "$env:ProgramData\Microsoft\Windows\WER\Temp" -ContentOnly

        # Old CBS logs (the active CBS.log is locked by Windows and stays)
        Get-ChildItem -Path "$env:windir\Logs\CBS" -Force -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like 'CbsPersist_*' -or $_.Extension -eq '.cab' } |
            ForEach-Object { Remove-CleanupItem -Path $_.FullName }
    }

    # --- Per user: temp, browser caches, Teams cache, crash dumps ---
    Invoke-Step "Cleaning up temp files and caches of all user profiles..." {
        $RunningApps = @(Get-Process -Name chrome, msedge, brave, firefox, Teams, ms-teams -ErrorAction SilentlyContinue |
                         Select-Object -ExpandProperty ProcessName -Unique)
        if ($RunningApps.Count -gt 0) {
            Write-Warning ("Still running: {0}. Files in use will be skipped - close these apps for a better result." -f ($RunningApps -join ', '))
        }

        $UserProfiles = Get-CimInstance -ClassName Win32_UserProfile -Filter "Special = FALSE" -ErrorAction SilentlyContinue |
                        Where-Object { $_.LocalPath -and (Test-Path -LiteralPath $_.LocalPath) } |
                        Select-Object -ExpandProperty LocalPath

        foreach ($ProfilePath in $UserProfiles) { Invoke-Step "  Profile: $ProfilePath" {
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
        } }
    }

    # --- Recycle bin (all drives) ---
    Invoke-Step "Emptying recycle bin..." {
        Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    }

    # --- Temp folders on the system drive: only old files, folder stays ---
    Invoke-Step "Cleaning up files older than $TempFolderRetentionDays days in $SystemDrive\temp and $SystemDrive\tmp..." {
        Remove-CleanupItem -Path "$SystemDrive\temp" -OlderThanDays $TempFolderRetentionDays
        Remove-CleanupItem -Path "$SystemDrive\tmp"  -OlderThanDays $TempFolderRetentionDays
    }

    # --- Other leftover folders on the system drive ---
    Invoke-Step "Cleaning up leftover folders on $SystemDrive..." {
        foreach ($Folder in @('Log Files', 'system.sav', 'OneDriveTemp', 'ProgramDataLogs', 'W11')) {
            Remove-CleanupItem -Path "$SystemDrive\$Folder"
        }
    }

    # --- Hide vendor/system folders on the system drive (cosmetic, does not protect them) ---
    Invoke-Step "Hiding vendor and system folders on $SystemDrive..." {
        foreach ($Folder in @('inetpub', 'PerfLogs', 'Intel', 'AMD')) {
            $FolderPath = "$SystemDrive\$Folder"
            if (Test-Path -LiteralPath $FolderPath) {
                try {
                    $Item = Get-Item -LiteralPath $FolderPath -Force -ErrorAction Stop
                    $Item.Attributes = $Item.Attributes -bor [System.IO.FileAttributes]::Hidden
                }
                catch { Write-Warning "Could not hide ${FolderPath}: $($_.Exception.Message)" }
            }
        }
    }

    # --- Vendor specific leftovers ---
    Invoke-Step "Cleaning up vendor-specific temporary files..." {
        foreach ($Folder in @('hpswsetup', 'nabletemp', 'SWSetup', 'compaq', 'hp')) {
            Remove-CleanupItem -Path "$SystemDrive\$Folder"
        }
    }

    # Some sessions (e.g. Remote Desktop servers) use a subfolder of Temp that was just deleted, DISM needs it
    New-Item -ItemType Directory -Path $env:TEMP -Force -ErrorAction SilentlyContinue | Out-Null

    # --- Windows integrated tools ---
    Invoke-Step "Running Disk Cleanup (cleanmgr), this can take a while..." {
        if (-not (Get-Command cleanmgr.exe -ErrorAction SilentlyContinue)) {
            Write-Warning "cleanmgr.exe is not available on this system (e.g. Server Core), skipping Disk Cleanup."
            return
        }

        # Select all categories for /sagerun:1
        Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches" | ForEach-Object {
            New-ItemProperty -Path $_.PSPath -Name "StateFlags0001" -Value 2 -PropertyType DWord -Force | Out-Null
        }

        # Only wait for (and stop) instances started here, cleanmgr can start a child process
        $OldIds = @(Get-Process -Name cleanmgr -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
        $Stopwatch  = [System.Diagnostics.Stopwatch]::StartNew()
        $NextStatus = 30
        Start-Process cleanmgr.exe -ArgumentList '/sagerun:1'
        Start-Sleep -Seconds 5
        while ($Running = @(Get-Process -Name cleanmgr -ErrorAction SilentlyContinue | Where-Object { $OldIds -notcontains $_.Id })) {
            if ($Stopwatch.Elapsed.TotalMinutes -ge $DiskCleanupMaxMinutes) {
                $Running | Stop-Process -Force -ErrorAction SilentlyContinue
                throw "Disk Cleanup did not finish within $DiskCleanupMaxMinutes minutes and was stopped."
            }
            if ($Stopwatch.Elapsed.TotalSeconds -ge $NextStatus) {
                Write-Host ("  Disk Cleanup is still running... {0:hh\:mm\:ss} elapsed" -f $Stopwatch.Elapsed)
                $NextStatus += 30
            }
            Start-Sleep -Seconds 5
        }
        Write-Host ("  Disk Cleanup finished after {0:hh\:mm\:ss}." -f $Stopwatch.Elapsed)
    }

    Invoke-Step "Cleaning up the component store (DISM)..." {
        DISM.exe /Online /Cleanup-Image /StartComponentCleanup /ResetBase
        if ($LASTEXITCODE -eq 3010) { Write-Warning "DISM needs a reboot to finish." }
        elseif ($LASTEXITCODE -ne 0) { throw ('DISM returned 0x{0:X8}. If updates are pending, reboot and run the cleanup again.' -f $LASTEXITCODE) }
    }

    # --- Summary ---
    if ($script:FailedSteps.Count -gt 0) {
        Write-Warning "System cleanup finished, but $($script:FailedSteps.Count) step(s) failed:"
        $script:FailedSteps | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
    }
    else { Write-Host "System cleanup completed!" -ForegroundColor Green }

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
