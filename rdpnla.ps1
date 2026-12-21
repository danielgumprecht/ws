#  ws.gump.at/rdpnla - Disable Network Level Authentication (NLA) for Remote Desktop
#  Run as Administrator: irm gump.at/rdpnla | iex
#  Only use this if clients can't connect with NLA enabled: the logon screen is then
#  reachable without signing in first, and RDP security is used instead of TLS.

$RdpTcp = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp"

Write-Host "ws.gump.at/rdpnla: Disabling Network Level Authentication for Remote Desktop." -ForegroundColor Cyan
Set-ItemProperty -Path $RdpTcp -Name "UserAuthentication" -Value 0 -Type DWord
Set-ItemProperty -Path $RdpTcp -Name "SecurityLayer" -Value 1 -Type DWord
