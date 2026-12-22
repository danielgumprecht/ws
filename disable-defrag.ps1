#  ws.gump.at/disable-defrag - Disable the scheduled drive optimization
#  Run as Administrator: irm ws.gump.at/disable-defrag | iex
#  Note: on SSDs this task also runs TRIM.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

try {
    Disable-ScheduledTask -TaskPath '\Microsoft\Windows\Defrag\' -TaskName 'ScheduledDefrag' -ErrorAction Stop | Out-Null
    Write-Host "ws.gump.at/disable-defrag: Scheduled drive optimization disabled." -ForegroundColor Green
}
catch { Write-Warning "Could not disable the task: $($_.Exception.Message)" }
