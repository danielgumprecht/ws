#  ws.gump.at/rdpnla - Disable Network Level Authentication (NLA) for Remote Desktop
#  Run as Administrator: irm ws.gump.at/rdpnla | iex
#  Only use this if clients can't connect with NLA enabled: the logon screen is then
#  reachable without signing in first, and TLS is negotiated instead of required.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

$RdpTcp = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp"

try {
    Set-ItemProperty -Path $RdpTcp -Name "UserAuthentication" -Value 0 -Type DWord -ErrorAction Stop
    Set-ItemProperty -Path $RdpTcp -Name "SecurityLayer" -Value 1 -Type DWord -ErrorAction Stop
    Write-Host "ws.gump.at/rdpnla: Network Level Authentication for Remote Desktop disabled." -ForegroundColor Green
}
catch { Write-Warning "Could not change the Remote Desktop settings: $($_.Exception.Message)" }
