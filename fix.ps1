#  ws.gump.at/fix - Check and repair the file system and Windows system files
#  Run as Administrator: irm gump.at/fix | iex
#
#  1. chkdsk /scan   - online check of the system drive (no reboot)
#  2. DISM           - repairs the component store, which SFC uses as its source.
#                      If Windows Update can't deliver the files (0x800F081F), a mounted
#                      Windows ISO of the same version is used as the source.
#  3. SFC /scannow   - repairs system files; run again if it repaired something
#  Order DISM -> SFC as recommended by Microsoft: SFC can't repair anything from a damaged store.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$LogDir       = Join-Path $env:ProgramData "ws\logs"
$MaxSfcRuns   = 3                     # SFC sometimes needs more than one run to repair everything
$CbsLog       = "$env:windir\Logs\CBS\CBS.log"
$DismLog      = "$env:windir\Logs\DISM\dism.log"

# --- Helper functions ---
$script:Results = New-Object System.Collections.Generic.List[object]

function Add-Result {
    param([string]$Check, [string]$Result)
    $script:Results.Add([pscustomobject]@{ Check = $Check; Result = $Result })
}

# Runs a native program in this console and returns its exit code.
# Not piped: progress displays stay intact and SFC's Unicode output is not garbled.
function Invoke-Tool {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$Arguments)
    $Process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    return $Process.ExitCode
}

# Counts the SFC entries in CBS.log written since $Since ("[SR] ..." lines)
function Get-SfcSummary {
    param([datetime]$Since)

    $Summary = [pscustomobject]@{ Repaired = 0; CannotRepair = 0 }
    if (-not (Test-Path -LiteralPath $CbsLog)) { return $Summary }

    Get-Content -LiteralPath $CbsLog -ErrorAction SilentlyContinue |
        Where-Object { $_ -like '*`[SR`]*' } |
        ForEach-Object {
            # Lines start with "yyyy-MM-dd HH:mm:ss,"
            $Time = [datetime]::MinValue
            if ([datetime]::TryParseExact($_.Substring(0, [math]::Min(19, $_.Length)), 'yyyy-MM-dd HH:mm:ss', $null, 'None', [ref]$Time) -and $Time -ge $Since) {
                if ($_ -like '*Cannot repair member file*') { $Summary.CannotRepair++ }
                elseif ($_ -like '*Repairing corrupted file*' -or $_ -like '*Repaired file*') { $Summary.Repaired++ }
            }
        }
    return $Summary
}

# Finds install.wim / install.esd of a mounted Windows ISO with the same edition as this PC
# and returns it as a DISM source ("wim:D:\sources\install.wim:6")
function Find-RepairSource {
    $EditionId = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID

    foreach ($Root in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue).Root) {
        foreach ($File in 'install.wim', 'install.esd') {
            $Image = Join-Path $Root "sources\$File"
            if (-not (Test-Path -LiteralPath $Image)) { continue }

            foreach ($Index in (Get-WindowsImage -ImagePath $Image -ErrorAction SilentlyContinue).ImageIndex) {
                $Info = Get-WindowsImage -ImagePath $Image -Index $Index -ErrorAction SilentlyContinue
                if ($Info.EditionId -eq $EditionId) {
                    Write-Host "  Repair source: $Image, index $Index ($($Info.ImageName), $($Info.Version))"
                    return '{0}:{1}:{2}' -f $File.Split('.')[1], $Image, $Index
                }
            }
        }
    }
}

# --- Start ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("fix_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "Executing system checks. This may take some time..." -ForegroundColor Cyan
    Write-Host "Log file: $LogFile"
    $RebootRequired = $false

    # --- 1. chkdsk ---
    Write-Host "Checking the file system of $env:SystemDrive (chkdsk /scan)..." -ForegroundColor Cyan
    $Code = Invoke-Tool chkdsk.exe $env:SystemDrive, '/scan', '/perf'
    switch ($Code) {
        0       { Add-Result 'chkdsk' 'No errors found' }
        1       { Add-Result 'chkdsk' 'Errors found and fixed' }
        2       { Add-Result 'chkdsk' 'Cleanup done' }
        3       { Add-Result 'chkdsk' "Errors found that need a repair offline: run 'chkdsk $env:SystemDrive /spotfix' and reboot" }
        default { Add-Result 'chkdsk' "Exit code $Code" }
    }

    # --- 2. DISM ---
    Write-Host "Repairing the component store (DISM /RestoreHealth)..." -ForegroundColor Cyan
    $Code = Invoke-Tool dism.exe '/Online', '/Cleanup-Image', '/RestoreHealth'

    # 0x800F081F / 0x800F0906 / 0x800F0907: source files could not be found / downloaded
    $SourceErrors = @(0x800F081F, 0x800F0906, 0x800F0907)
    if ($SourceErrors -contains $Code) {
        Write-Warning "DISM could not get the repair files from Windows Update. Looking for a mounted Windows ISO..."
        $Source = Find-RepairSource
        if ($Source) {
            $Code = Invoke-Tool dism.exe '/Online', '/Cleanup-Image', '/RestoreHealth', "/Source:$Source", '/LimitAccess'
        }
        else {
            Write-Warning "No matching Windows ISO mounted. Mount an ISO of the same Windows version, edition and language and run the script again."
        }
    }

    switch ($Code) {
        0       { Add-Result 'DISM' 'Component store is healthy / repaired' }
        3010    { Add-Result 'DISM' 'Repaired, reboot required'; $RebootRequired = $true }
        default { Add-Result 'DISM' ("Failed with 0x{0:X8}, see {1}" -f $Code, $DismLog) }
    }

    # --- 3. SFC ---
    for ($Run = 1; $Run -le $MaxSfcRuns; $Run++) {
        Write-Host "Checking system files (SFC /scannow, run $Run)..." -ForegroundColor Cyan
        $Start = Get-Date
        $null = Invoke-Tool sfc.exe '/scannow'
        $Sfc = Get-SfcSummary -Since $Start.AddSeconds(-1)

        if ($Sfc.CannotRepair -gt 0) {
            $Result = "$($Sfc.CannotRepair) file(s) could not be repaired, see $CbsLog"
        }
        elseif ($Sfc.Repaired -gt 0) {
            $Result = "$($Sfc.Repaired) file(s) repaired"
            $RebootRequired = $true
        }
        else {
            $Result = 'No integrity violations found'
        }
        Add-Result "SFC (run $Run)" $Result

        # Only run again if something was repaired in this run, but not everything
        if (-not ($Sfc.Repaired -gt 0 -and $Sfc.CannotRepair -gt 0)) { break }
    }

    # --- Summary ---
    Write-Host ""
    Write-Host "System check complete." -ForegroundColor Green
    $script:Results | Format-Table -AutoSize -Wrap | Out-Host

    if ($RebootRequired) {
        Write-Warning "Please reboot to complete the repairs."
    }
}
finally {
    Stop-Transcript | Out-Null
}
