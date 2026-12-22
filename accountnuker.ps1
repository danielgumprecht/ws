#  ws.gump.at/accountnuker - Remove all Microsoft 365 / Office / work & school sign-ins of the current user
#
#  Run: irm ws.gump.at/accountnuker | iex
#  Run in the context of the AFFECTED USER (normal PowerShell, no "Run as different user").
#  Running elevated is fine as long as it is the same user that is logged on.
#
#  Steps (based on Microsoft's "Reset Microsoft 365 Apps activation state" guidance):
#   1. Close Office / Teams / OneDrive
#   2. Sign out all WAM accounts (Web Account Manager - the accounts Windows apps use for sign-in)
#   3. Clear Office identity / licensing caches (renamed to *.old-<timestamp> as a backup)
#   4. Clear Office identity registry key
#   5. Remove Office / Teams / OneDrive entries from Credential Manager
#   6. Show work or school (Workplace Join) status
#
#  The Windows logon account itself (local or Microsoft account) is NOT changed.

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$OfficeClientId = "d3590ed6-52b3-4102-aeff-aad2292ab01c"   # Microsoft Office app id, as used by Microsoft's signoutofwamaccounts.ps1

Write-Host "Microsoft account cleanup for the current user..." -ForegroundColor Cyan

# --- 0. Make sure we run as the logged on user ---
$RunAsUser     = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$LoggedOnUser  = (Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue).UserName

Write-Host "Running as: $RunAsUser"
if ($LoggedOnUser -and ($LoggedOnUser -ne $RunAsUser)) {
    Write-Warning "The logged on user is '$LoggedOnUser', but this script runs as '$RunAsUser'."
    Write-Warning "Only the accounts of '$RunAsUser' would be removed. Please run the script as '$LoggedOnUser' (without 'Run as different user')."
    $answer = Read-Host "Continue anyway for '$RunAsUser'? (y/n)"
    if ($answer -notmatch '^(y|yes|j|ja)$') { Write-Host "Aborted." -ForegroundColor Yellow; return }
}

# --- 1. Close apps that hold the tokens ---
$AppProcesses = @('WINWORD', 'EXCEL', 'POWERPNT', 'OUTLOOK', 'olk', 'ONENOTE', 'MSACCESS', 'MSPUB', 'VISIO', 'WINPROJ',
                  'lync', 'Teams', 'ms-teams', 'OneDrive')
$Running = @(Get-Process -Name $AppProcesses -ErrorAction SilentlyContinue)

if ($Running.Count -gt 0) {
    $Names = ($Running | Select-Object -ExpandProperty ProcessName -Unique) -join ', '
    Write-Warning "These apps are still running: $Names"
    $answer = Read-Host "Close them now? Unsaved work will be lost! (y/n)"
    if ($answer -notmatch '^(y|yes|j|ja)$') { Write-Host "Aborted. Please close the apps and run the script again." -ForegroundColor Yellow; return }

    $Running | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
}

# --- 2. Sign out all WAM accounts ---
Write-Host "Signing out all accounts from Web Account Manager (WAM)..." -ForegroundColor Cyan

$WamSignOutDone = $false

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    Write-Warning "WAM sign-out needs Windows PowerShell 5.1 (powershell.exe), not PowerShell 7. Falling back to clearing the token cache."
}
else {
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime

        $AsTaskOperation = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        } | Select-Object -First 1
        $AsTaskAction = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and -not $_.IsGenericMethod
        } | Select-Object -First 1

        function Wait-WinRtOperation($Operation, [Type]$ResultType) {
            $task = $AsTaskOperation.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
            if (-not $task.Wait(30000)) { throw "Timeout while waiting for WAM." }
            $task.Result
        }
        function Wait-WinRtAction($Action) {
            $task = $AsTaskAction.Invoke($null, @($Action))
            if (-not $task.Wait(30000)) { throw "Timeout while waiting for WAM." }
        }

        $WamManager     = [Windows.Security.Authentication.Web.Core.WebAuthenticationCoreManager, Windows, ContentType = WindowsRuntime]
        $ApiInformation = [Windows.Foundation.Metadata.ApiInformation, Windows, ContentType = WindowsRuntime]
        $ProviderType   = [Windows.Security.Credentials.WebAccountProvider, Windows, ContentType = WindowsRuntime]
        $AccountsType   = [Windows.Security.Authentication.Web.Core.FindAllAccountsResult, Windows, ContentType = WindowsRuntime]

        if (-not $ApiInformation::IsMethodPresent("Windows.Security.Authentication.Web.Core.WebAuthenticationCoreManager", "FindAllAccountsAsync")) {
            throw "This Windows version does not support FindAllAccountsAsync."
        }

        # organizations = work or school (Entra ID), consumers = personal Microsoft accounts
        foreach ($Authority in @('organizations', 'consumers')) {
            try {
                $Provider = Wait-WinRtOperation ($WamManager::FindAccountProviderAsync("https://login.microsoft.com", $Authority)) $ProviderType
                if (-not $Provider) { Write-Host "  [$Authority] no account provider found."; continue }

                $Result = Wait-WinRtOperation ($WamManager::FindAllAccountsAsync($Provider, $OfficeClientId)) $AccountsType
                if ($Result.Status -ne 'Success') {
                    Write-Host "  [$Authority] accounts could not be listed (status: $($Result.Status))." -ForegroundColor Yellow
                    continue
                }

                if ($Result.Accounts.Count -eq 0) { Write-Host "  [$Authority] no accounts found." }

                foreach ($Account in $Result.Accounts) {
                    try {
                        Wait-WinRtAction ($Account.SignOutAsync($OfficeClientId))
                        Write-Host "  [$Authority] signed out: $($Account.UserName)" -ForegroundColor Green
                    }
                    catch {
                        Write-Warning "  [$Authority] could not sign out $($Account.UserName): $($_.Exception.Message)"
                    }
                }
            }
            catch {
                Write-Warning "  [$Authority] WAM error: $($_.Exception.Message)"
            }
        }
        $WamSignOutDone = $true
    }
    catch {
        Write-Warning "WAM sign-out not possible: $($_.Exception.Message). Falling back to clearing the token cache."
    }
}

# --- 3. Clear identity / licensing caches (renamed as backup) ---
Write-Host "Clearing Office identity and licensing caches..." -ForegroundColor Cyan

$paths = @(
    "$env:LOCALAPPDATA\Microsoft\OneAuth",
    "$env:LOCALAPPDATA\Microsoft\IdentityCache",
    "$env:LOCALAPPDATA\Microsoft\Office\16.0\Licensing",
    "$env:LOCALAPPDATA\Microsoft\Office\Licenses"
)
# The WAM token cache is only touched directly if the clean sign-out above was not possible
if (-not $WamSignOutDone) {
    $paths += "$env:LOCALAPPDATA\Packages\Microsoft.AAD.BrokerPlugin_cw5n1h2txyewy\AC\TokenBroker"
}

foreach ($p in $paths) {
    if (Test-Path -LiteralPath $p) {
        try {
            Rename-Item -LiteralPath $p -NewName ("{0}.old-{1}" -f (Split-Path $p -Leaf), $stamp) -Force -ErrorAction Stop
            Write-Host "  renamed: $p -> *.old-$stamp" -ForegroundColor Green
        }
        catch {
            Write-Warning "  could not rename $p (still in use?): $($_.Exception.Message)"
        }
    }
}

# --- 4. Office identity registry ---
Write-Host "Clearing Office identity registry..." -ForegroundColor Cyan

$IdentityKey = "HKCU:\Software\Microsoft\Office\16.0\Common\Identity"
if (Test-Path $IdentityKey) {
    Remove-Item $IdentityKey -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "  removed: $IdentityKey" -ForegroundColor Green
}

# --- 5. Credential Manager ---
Write-Host "Removing Office / Teams / OneDrive entries from Credential Manager..." -ForegroundColor Cyan

# Matched against the part after "target=", independent of the Windows display language
$CredentialPatterns = @('^MicrosoftOffice\d+_Data:', '^msteams', '^Microsoft_OC\d*', '^OneDrive Cached Credential')

$Targets = cmdkey /list | ForEach-Object {
    if ($_ -match '(\S+:target=(.+?))\s*$') {
        [pscustomobject]@{ Full = $Matches[1]; Name = $Matches[2] }
    }
}

$RemovedCredentials = 0
foreach ($t in $Targets) {
    foreach ($pattern in $CredentialPatterns) {
        if ($t.Name -match $pattern) {
            cmdkey /delete:"$($t.Full)" | Out-Null
            Write-Host "  removed: $($t.Name)" -ForegroundColor Green
            $RemovedCredentials++
            break
        }
    }
}
if ($RemovedCredentials -eq 0) { Write-Host "  no matching entries found." }

# --- 6. Work or school account (Workplace Join) status ---
$WorkplaceJoined = (dsregcmd /status 2>$null) -match 'WorkplaceJoined\s*:\s*YES'
if ($WorkplaceJoined) {
    Write-Warning "A work or school account is still registered on this device (WorkplaceJoined)."
    Write-Warning "Remove it under Settings > Accounts > Access work or school > Disconnect."
}

Write-Host "Done. Please sign out of Windows and back in (or restart) before signing in to Office again." -ForegroundColor Green
