#  ws.gump.at/lang - Set the Windows language to de-AT
#  Run with or without admin rights: irm ws.gump.at/lang | iex
#  Without admin rights only the language of the current user is set, not the system locale.

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$IsAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

try {
    Write-Host "ws.gump.at/lang: Setting language and keyboard of '$env:USERNAME' to de-AT." -ForegroundColor Cyan
    Set-WinUILanguageOverride -Language de-AT -ErrorAction Stop
    Set-WinUserLanguageList de-AT -Force -ErrorAction Stop

    if ($IsAdmin) {
        Write-Host "ws.gump.at/lang: Setting the system locale to de-AT." -ForegroundColor Cyan
        Set-WinSystemLocale de-AT -ErrorAction Stop
    }
    else { Write-Warning "No admin rights: the system locale was not changed." }

    Write-Host "ws.gump.at/lang: Done. Sign out and in again (system locale: reboot)." -ForegroundColor Green
}
catch { Write-Warning "Could not set the language: $($_.Exception.Message)" }
