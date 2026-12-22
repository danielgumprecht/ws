#  ws.gump.at/upgrade - In-place upgrade of Windows from a mounted ISO (keeps apps and files)
#  Run as Administrator: irm ws.gump.at/upgrade | iex
#
#  1. Mount the Windows ISO (double click). The script finds setup.exe in the current
#     folder or on any mounted drive by itself.
#  2. Starts setup with: /auto upgrade /dynamicupdate disable /showoobe none /eula accept
#     /compat ignorewarning
#  3. Shows setupact.log live until setup ends, then the result and, on failure, the
#     meaning of the error code and the end of setuperr.log.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$SetupArguments = @(
    '/auto', 'upgrade'            # keep apps and files
    '/dynamicupdate', 'disable'   # no downloads during setup (a common cause of failures); run Windows Update afterwards
    '/showoobe', 'none'
    '/eula', 'accept'
    '/compat', 'ignorewarning'    # dismissible compatibility warnings don't stop the unattended upgrade
)
$PantherDir = Join-Path $env:SystemDrive '$WINDOWS.~BT\Sources\Panther'
$SetupProcessNames = 'setup', 'setupprep', 'SetupHost'

# Well known setup result codes
$SetupErrors = @{
    '0xC1900101' = 'A driver caused the rollback. Update or remove drivers (graphics, storage, network, antivirus).'
    '0xC1900107' = 'Cleanup of a previous upgrade is pending. Reboot and run the upgrade again.'
    '0xC1900200' = 'The PC does not meet the minimum requirements (CPU, TPM, Secure Boot).'
    '0xC1900202' = 'The PC does not meet the minimum requirements (CPU, TPM, Secure Boot).'
    '0xC1900204' = 'Keeping apps and files is not possible: the ISO has a different language, edition or architecture than the installed Windows.'
    '0xC1900208' = 'An incompatible app blocks the upgrade (often antivirus or VPN software). Uninstall it and try again.'
    '0xC190020E' = 'Not enough free disk space.'
    '0x80070070' = 'Not enough free disk space.'
    '0xC1800118' = 'A previous feature update is still pending. Reboot, install Windows Update and try again.'
}

# --- Helper functions ---

# Finds setup.exe of a Windows installation media: current folder first, then all drives
function Find-WindowsSetup {
    $Candidates = @((Get-Location).Path) +
                  @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | ForEach-Object { $_.Root })

    foreach ($Folder in $Candidates) {
        $Setup = Join-Path $Folder 'setup.exe'
        $Media = (Test-Path -LiteralPath (Join-Path $Folder 'sources\install.wim')) -or
                 (Test-Path -LiteralPath (Join-Path $Folder 'sources\install.esd'))
        if ($Media -and (Test-Path -LiteralPath $Setup)) { return $Setup }
    }
}

# Returns the languages of the installation media from sources\lang.ini (e.g. "de-de")
function Get-MediaLanguages {
    param([string]$MediaRoot)

    $LangIni = Join-Path $MediaRoot 'sources\lang.ini'
    if (-not (Test-Path -LiteralPath $LangIni)) { return @() }

    $InSection = $false
    foreach ($Line in Get-Content -LiteralPath $LangIni) {
        if ($Line -match '^\s*\[(.+)\]') { $InSection = $Matches[1] -eq 'Available UI Languages'; continue }
        if ($InSection -and $Line -match '^\s*([a-z]{2}-[a-z]{2})\s*=') { $Matches[1].ToLower() }
    }
}

# Prints the lines added to a log file since the last call (the file is still written by setup)
function Show-NewLogLines {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        $Stream = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
        try {
            # Setup restarts the log in a new phase: start from the beginning again
            if ($Stream.Length -lt $script:LogPosition) { $script:LogPosition = 0 }
            # On the first call only show the last 20 KB
            if ($script:LogPosition -eq 0 -and $Stream.Length -gt 20KB) { $script:LogPosition = $Stream.Length - 20KB }

            $null = $Stream.Seek($script:LogPosition, 'Begin')
            $Reader = New-Object System.IO.StreamReader($Stream)
            $Text = $Reader.ReadToEnd()
            $script:LogPosition = $Stream.Position
            if ($Text) { Write-Host $Text.TrimEnd() -ForegroundColor DarkGray }
        }
        finally { $Stream.Dispose() }
    }
    catch { }   # locked for a moment, try again next time
}

# --- Checks ---
$SetupExe = Find-WindowsSetup
if (-not $SetupExe) {
    Write-Warning "No Windows installation media found. Mount the Windows ISO (double click) and run the script again."
    return
}
$MediaRoot = Split-Path $SetupExe -Parent

$MediaVersion = (Get-Item -LiteralPath (Join-Path $MediaRoot 'sources\setuphost.exe') -ErrorAction SilentlyContinue).VersionInfo.ProductVersion
$Os = Get-CimInstance Win32_OperatingSystem
$CurrentVersion = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).DisplayVersion

Write-Host "Installed:  $($Os.Caption) $CurrentVersion (build $($Os.BuildNumber))"
Write-Host "Media:      $MediaRoot (setup version $MediaVersion)"

# Keeping apps and files needs the same language on the media and the installed Windows
$MediaLanguages = @(Get-MediaLanguages -MediaRoot $MediaRoot)
$InstalledUiLanguage = ([System.Globalization.CultureInfo]::InstalledUICulture).Name.ToLower()
if ($MediaLanguages -and $MediaLanguages -notcontains $InstalledUiLanguage) {
    Write-Warning (("The ISO language ({0}) does not match the installed Windows language ({1}). " -f ($MediaLanguages -join ', '), $InstalledUiLanguage) +
                   "Setup will not be able to keep apps and files (0xC1900204). Use an ISO in the language $InstalledUiLanguage.")
}

$FreeGB = [math]::Round((Get-PSDrive ($env:SystemDrive.TrimEnd(':'))).Free / 1GB, 1)
if ($FreeGB -lt 25) {
    Write-Warning "Only $FreeGB GB free on $env:SystemDrive. The upgrade needs about 25 GB; run ws.gump.at/cleanup first."
}

if (Get-Process -Name $SetupProcessNames -ErrorAction SilentlyContinue) {
    Write-Warning "Windows Setup is already running. Wait until it has finished or close it first."
    return
}

# --- Start ---
Write-Host "Starting Windows upgrade process. This may take some time, please be patient." -ForegroundColor Cyan
Write-Host "$SetupExe $($SetupArguments -join ' ')"

$StartTime = Get-Date
$script:LogPosition = 0
$SetupActLog = Join-Path $PantherDir 'setupact.log'
$SetupErrLog = Join-Path $PantherDir 'setuperr.log'

$Process = Start-Process -FilePath $SetupExe -ArgumentList $SetupArguments -PassThru
$null = $Process.Handle   # keeps the handle, otherwise ExitCode stays empty after the process has ended
Write-Host "Upgrade process initiated. Please follow any on-screen prompts and do not interrupt the process." -ForegroundColor Green
Write-Host "Log: $SetupActLog (only shown once setup has written it)" -ForegroundColor Cyan

# setup.exe hands over to setupprep.exe / SetupHost.exe: wait until none of them runs anymore
do {
    Start-Sleep -Seconds 5
    # Only a log written during this run, not one left over from an earlier attempt
    if ((Test-Path -LiteralPath $SetupActLog) -and (Get-Item -LiteralPath $SetupActLog).LastWriteTime -gt $StartTime) {
        Show-NewLogLines -Path $SetupActLog
    }
} while (-not $Process.HasExited -or (Get-Process -Name $SetupProcessNames -ErrorAction SilentlyContinue))

# --- Result ---
$ExitCode = '0x{0:X8}' -f $Process.ExitCode
Write-Host ""
if ($Process.ExitCode -eq 0) {
    Write-Host "Setup has finished the first phase (exit code $ExitCode). Windows restarts to complete the upgrade." -ForegroundColor Green
}
else {
    Write-Warning "Setup ended with exit code $ExitCode."
    if ($SetupErrors.ContainsKey($ExitCode)) {
        Write-Warning $SetupErrors[$ExitCode]
    }

    if ((Test-Path -LiteralPath $SetupErrLog) -and (Get-Item -LiteralPath $SetupErrLog).LastWriteTime -gt $StartTime) {
        Write-Host "Last lines of $($SetupErrLog):" -ForegroundColor Cyan
        Get-Content -LiteralPath $SetupErrLog -Tail 30 | Out-Host
    }
    Write-Host "For a detailed analysis run SetupDiag: https://go.microsoft.com/fwlink/?linkid=870142" -ForegroundColor Cyan
}
