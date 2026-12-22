#  ws.gump.at/wdt - Windows Deployment Tool: install the basic programs on a new PC
#  Run as Administrator: irm ws.gump.at/wdt | iex

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$Programs = @(
    '7zip.7zip'
    'Google.Chrome'
    'Mozilla.Firefox'
    'Adobe.Acrobat.Reader.64-bit'
    'pdfforge.PDFCreator'
    'VideoLAN.VLC'
    'AdoptOpenJDK.OpenJDK.8'
    'AdoptOpenJDK.OpenJDK.11'
    'Fortinet.FortiClientVPN'
)
$Failed = @()

# --- Programs ---
if (Get-Command winget.exe -ErrorAction SilentlyContinue) {
    foreach ($Id in $Programs) {
        Write-Host "ws.gump.at/wdt: Installing $Id..." -ForegroundColor Cyan
        winget.exe install -e --silent --accept-source-agreements --accept-package-agreements --id $Id
        # 0x8A15002B = already installed, no newer version available
        if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 0x8A15002B) {
            $Failed += '{0} (0x{1:X8})' -f $Id, $LASTEXITCODE
        }
    }
}
else { $Failed += 'All programs: winget not found, update "App Installer" in the Microsoft Store' }

# --- TeamViewer QuickSupport on the public desktop ---
Write-Host "ws.gump.at/wdt: Downloading TeamViewer QuickSupport..." -ForegroundColor Cyan
try {
    Start-BitsTransfer -Source "https://customdesignservice.teamviewer.com/download/windows/v15/m4pd3bk/TeamViewerQS.exe" -Destination "$env:PUBLIC\Desktop\TeamViewerQS.exe" -ErrorAction Stop
}
catch { $Failed += "TeamViewerQS: $($_.Exception.Message)" }

# --- .NET Framework 3.5 ---
Write-Host "ws.gump.at/wdt: Enabling .NET Framework 3.5..." -ForegroundColor Cyan
try { Enable-WindowsOptionalFeature -Online -FeatureName "NetFx3" -All -NoRestart -ErrorAction Stop | Out-Null }
catch { $Failed += "NetFx3: $($_.Exception.Message)" }

Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue

# --- Summary ---
if ($Failed) {
    Write-Warning "ws.gump.at/wdt: Finished, but these items failed:"
    $Failed | ForEach-Object { Write-Host "  $_" -ForegroundColor Yellow }
}
else { Write-Host "ws.gump.at/wdt: All programs installed." -ForegroundColor Green }
