#  ws.gump.at/ssh - Install and start the OpenSSH server
#  Run as Administrator: irm ws.gump.at/ssh | iex

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

try {
    # Already present on Windows Server 2025, otherwise it is downloaded from Windows Update
    if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) {
        Write-Host "ws.gump.at/ssh: Installing the OpenSSH server..." -ForegroundColor Cyan
        Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction Stop | Out-Null
    }

    Set-Service -Name sshd -StartupType Automatic -ErrorAction Stop
    Start-Service -Name sshd -ErrorAction Stop

    # A second run would fail with "already exists"
    if (-not (Get-NetFirewallRule -Name sshd -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name sshd -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -ErrorAction Stop | Out-Null
    }
    Write-Host "ws.gump.at/ssh: OpenSSH server is running on port 22." -ForegroundColor Green
}
catch { Write-Warning "OpenSSH server could not be set up: $($_.Exception.Message)" }
