#  ws.gump.at/adprofile - Remove the profile path (roaming profile) from all Active Directory users
#  Run as Administrator on a domain controller: irm ws.gump.at/adprofile | iex
#  Lists the affected users, saves a backup and asks before anything is changed.
#  Not changed: home folders, Remote Desktop profile paths, group policies and the profile folders themselves.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$LogDir    = Join-Path $env:ProgramData "ws\logs"
$BackupDir = Join-Path $env:ProgramData "ws\adprofile"   # not in Windows\Temp, cleanup.ps1 empties that folder

if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
    Write-Warning "The ActiveDirectory module is missing. Run this script on a domain controller or install the RSAT AD tools."
    return
}

# --- Start ---
New-Item -ItemType Directory -Path $LogDir, $BackupDir -Force | Out-Null
$Stamp   = Get-Date -Format 'yyyyMMdd_HHmmss'
$LogFile = Join-Path $LogDir "adprofile_$Stamp.log"
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Import-Module ActiveDirectory -ErrorAction Stop

    # Always the same domain controller, otherwise the final check could read old data from another one
    $Server = [string](Get-ADDomainController -Discover -Writable -ErrorAction Stop).HostName
    Write-Host "ws.gump.at/adprofile: Reading users with a profile path from $Server..." -ForegroundColor Cyan

    $Users = @(Get-ADUser -Server $Server -Filter 'profilePath -like "*"' -Properties profilePath -ErrorAction Stop | Sort-Object SamAccountName)
    if ($Users.Count -eq 0) {
        Write-Host "ws.gump.at/adprofile: No user has a profile path, nothing to do." -ForegroundColor Green
        return
    }
    $Users | Format-Table SamAccountName, Enabled, profilePath -AutoSize | Out-Host

    # --- Backup, read back to make sure it is complete ---
    $Backup = Join-Path $BackupDir "profilepath_$Stamp.csv"
    $Users | Select-Object SamAccountName, ObjectGUID, DistinguishedName, profilePath |
        Export-Csv -LiteralPath $Backup -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
    if (@(Import-Csv -LiteralPath $Backup).Count -ne $Users.Count) { throw "The backup $Backup is incomplete." }
    Write-Host "Backup: $Backup ($($Users.Count) users)"

    # --- Confirmation ---
    $Answer = ''
    try   { $Answer = "$(Read-Host "Remove the profile path from these $($Users.Count) users? [y/N]")".Trim() }
    catch { Write-Warning "No interactive input possible." }
    if ($Answer -notmatch '^(y|yes|j|ja)$') {
        Write-Host "ws.gump.at/adprofile: Nothing was changed." -ForegroundColor Yellow
        return
    }

    # --- Remove ---
    foreach ($User in $Users) {
        try {
            Set-ADUser -Server $Server -Identity $User.ObjectGUID -Clear profilePath -ErrorAction Stop
            Write-Host "  Removed: $($User.SamAccountName)"
        }
        catch { Write-Warning "$($User.SamAccountName): $($_.Exception.Message)" }
    }

    # --- Final check ---
    $Left = @(Get-ADUser -Server $Server -Filter 'profilePath -like "*"' -Properties profilePath -ErrorAction Stop)
    if ($Left) {
        Write-Warning "$($Left.Count) users still have a profile path:"
        $Left | ForEach-Object { Write-Host "  $($_.SamAccountName) -> $($_.profilePath)" -ForegroundColor Yellow }
    }
    else { Write-Host "ws.gump.at/adprofile: Profile path removed from all $($Users.Count) users." -ForegroundColor Green }

    Write-Host "To undo, run:"
    Write-Host "  Import-Csv '$Backup' | ForEach-Object { Set-ADUser -Server '$Server' -Identity `$_.ObjectGUID -Replace @{ profilePath = `$_.profilePath } }"
}
catch { Write-Warning "ws.gump.at/adprofile stopped: $($_.Exception.Message)" }
finally { Stop-Transcript | Out-Null }
