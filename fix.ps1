#  ws.gump.at/fix - Check and repair the file system and Windows system files
#  Run as Administrator: irm ws.gump.at/fix | iex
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
    param([string]$Check, [string]$Result, [switch]$Problem)
    $script:Results.Add([pscustomobject]@{ Check = $Check; Result = $Result; Problem = [bool]$Problem })
}

# Runs a native program in this console and returns its exit code.
# Not piped: progress displays stay intact and SFC's Unicode output is not garbled.
function Invoke-Tool {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$Arguments)
    $Process = Start-Process -FilePath $FilePath -ArgumentList $Arguments -NoNewWindow -Wait -PassThru
    return $Process.ExitCode
}

# Reads the SFC entries ("[SR] ...") written to CBS.log since $Since.
# Entries = 0 means that SFC did not check anything (or the log can't be read).
function Get-SfcSummary {
    param([datetime]$Since)

    $Entries  = 0
    $Repaired = @{}
    $Failed   = @{}   # hashtables: SFC logs the same file several times
    # CBS.log can be moved to CbsPersist_*.log while SFC is running
    $Files = @(Get-ChildItem -Path (Join-Path (Split-Path $CbsLog) '*.log') -ErrorAction SilentlyContinue |
               # CBS.log always: Windows updates the time stamp of an open file with a delay
               Where-Object { $_.Name -eq (Split-Path $CbsLog -Leaf) -or ($_.Name -like 'CbsPersist_*' -and $_.LastWriteTime -ge $Since) })

    foreach ($File in $Files) {
        try {
            # Windows still has the log open: allow shared access
            $Stream = [System.IO.File]::Open($File.FullName, 'Open', 'Read', 'ReadWrite, Delete')
            try {
                $Reader = New-Object System.IO.StreamReader($Stream)
                while ($null -ne ($Line = $Reader.ReadLine())) {
                    $Pos = $Line.IndexOf('[SR]')
                    if ($Pos -lt 19) { continue }

                    # Lines start with "yyyy-MM-dd HH:mm:ss,"
                    $Time = [datetime]::MinValue
                    if (-not [datetime]::TryParseExact($Line.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture, 'None', [ref]$Time)) { continue }
                    if ($Time -lt $Since) { continue }

                    $Entries++
                    $Text = $Line.Substring($Pos)
                    if ($Text -like '*Cannot repair member file*') { $Failed[$Text] = $true }
                    elseif ($Text -like '*Repairing corrupted file*' -or $Text -like '*Repaired file*') { $Repaired[$Text] = $true }
                }
            }
            finally { $Stream.Dispose() }
        }
        catch { Write-Warning "Could not read $($File.FullName): $($_.Exception.Message)" }
    }
    return [pscustomobject]@{ Entries = $Entries; Repaired = $Repaired.Count; CannotRepair = $Failed.Count }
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
        2       { Add-Result 'chkdsk' 'No errors found, minor cleanup possible' }
        3       { Add-Result 'chkdsk' "Drive could not be checked or errors were not fixed. See the chkdsk output above; to repair run 'chkdsk $env:SystemDrive /spotfix' and reboot" -Problem }
        default { Add-Result 'chkdsk' "Unknown exit code $Code, see the chkdsk output above" -Problem }
    }

    # --- 2. DISM ---
    Write-Host "Repairing the component store (DISM /RestoreHealth)..." -ForegroundColor Cyan
    $Code = Invoke-Tool dism.exe '/Online', '/Cleanup-Image', '/RestoreHealth'

    # 0x800F081F / 0x800F0906 / 0x800F0907 / 0x800F0915: source files could not be found / downloaded
    $SourceErrors = @(0x800F081F, 0x800F0906, 0x800F0907, 0x800F0915)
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
        default { Add-Result 'DISM' ("Failed with 0x{0:X8}, see {1}" -f $Code, $DismLog) -Problem }
    }

    # --- 3. SFC ---
    for ($Run = 1; $Run -le $MaxSfcRuns; $Run++) {
        Write-Host "Checking system files (SFC /scannow, run $Run)..." -ForegroundColor Cyan
        # The log only has full seconds: the pause keeps the entries of two runs apart
        Start-Sleep -Seconds 2
        $Start = Get-Date
        $Code  = Invoke-Tool sfc.exe '/scannow'
        $Sfc   = Get-SfcSummary -Since $Start.AddSeconds(-1)
        $Problem = $true

        if ($Sfc.CannotRepair -gt 0) {
            $Result = "$($Sfc.CannotRepair) file(s) could not be repaired, see $CbsLog"
        }
        elseif ($Sfc.Entries -eq 0) {
            # Never report "no violations" without proof that SFC really checked something
            $Result = "No result: SFC did not run or its log can't be read (exit code $Code). See the SFC output above, reboot and try again"
        }
        elseif ($Sfc.Repaired -gt 0) {
            $Result = "$($Sfc.Repaired) file(s) repaired"
            $RebootRequired = $true
            $Problem = $false
        }
        elseif ($Code -ne 0) {
            $Result = "SFC ended with exit code $Code, the check may be incomplete. See the SFC output above"
        }
        else {
            $Result = 'No integrity violations found'
            $Problem = $false
        }

        # Only run again if something was repaired in this run, but not everything
        $RunAgain = $Sfc.Repaired -gt 0 -and $Sfc.CannotRepair -gt 0 -and $Run -lt $MaxSfcRuns
        # A problem only counts if it is still there after the last run
        Add-Result "SFC (run $Run)" $Result -Problem:($Problem -and -not $RunAgain)
        if (-not $RunAgain) { break }
    }

    # --- Summary ---
    Write-Host ""
    $script:Results | Format-Table Check, Result -AutoSize -Wrap | Out-Host

    if ($script:Results | Where-Object Problem) {
        Write-Warning "System check finished, but there are open problems (see the table above)."
    }
    else {
        Write-Host "System check complete, no open problems." -ForegroundColor Green
    }

    if ($RebootRequired) {
        Write-Warning "Please reboot to complete the repairs."
    }
}
finally {
    Stop-Transcript | Out-Null
}
