#  ws.gump.at/basic - Machine wide base settings
#  Run as Administrator: irm ws.gump.at/basic | iex

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$LogDir = Join-Path $env:ProgramData "ws\logs"

# Well known SIDs and firewall group IDs, independent of the Windows display language
$SidEveryone           = 'S-1-1-0'       # "Jeder" / "Everyone"
$SidRemoteDesktopUsers = 'S-1-5-32-555'  # "Remotedesktopbenutzer" / "Remote Desktop Users"
$FirewallGroups = [ordered]@{
    'Remote Desktop'           = '@FirewallAPI.dll,-28752'
    'Network Discovery'        = '@FirewallAPI.dll,-32752'
    'File and Printer Sharing' = '@FirewallAPI.dll,-28502'
}

# Preinstalled apps that are removed for all users and for new user profiles.
# Edit this list to keep an app. Work apps (Teams for work = MSTeams, Outlook, Quick Assist, Snipping Tool, ...) are not listed.
$RemoveApps = @(
    'Microsoft.BingNews'                  # News
    'Microsoft.BingWeather'               # Weather
    'Microsoft.BingSearch'                # Bing search app
    'Microsoft.GetHelp'                   # Get Help
    'Microsoft.Getstarted'                # Tips
    'Microsoft.MicrosoftSolitaireCollection'
    'Microsoft.WindowsFeedbackHub'        # Feedback Hub
    'Microsoft.549981C3F5F10'             # Cortana
    'Microsoft.Copilot'                   # Copilot app
    'Microsoft.MicrosoftOfficeHub'        # "Microsoft 365 (Office)" ad / launcher app, not Office itself
    'MicrosoftTeams'                      # Teams (free / personal), not Teams for work
    'Clipchamp.Clipchamp'                 # Clipchamp video editor
)

# --- Helper functions ---
$script:Steps = New-Object System.Collections.Generic.List[object]

# Runs one step, stops it on the first error and records the result for the summary
function Invoke-Step {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Action)

    Write-Host "ws.gump.at/basic: $Name" -ForegroundColor Cyan
    try {
        $ErrorActionPreference = 'Stop'
        & $Action
        $script:Steps.Add([pscustomobject]@{ Step = $Name; Result = 'OK' })
    }
    catch {
        Write-Warning "$Name failed: $($_.Exception.Message)"
        $script:Steps.Add([pscustomobject]@{ Step = $Name; Result = "Failed: $($_.Exception.Message)" })
    }
}

# Sets one or more values of a key: Set-RegValue <key> @{ Name = Value; ... } (REG_DWORD unless another type is given)
function Set-RegValue {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][hashtable]$Values,
        [string]$Type = 'DWord'
    )

    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    foreach ($Name in $Values.Keys) {
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Values[$Name] -PropertyType $Type -Force | Out-Null
    }
}

# Removes apps for all users and their provisioned packages (otherwise new user profiles get them again)
function Remove-App {
    param([Parameter(Mandatory)][string[]]$Names)

    # Read only once, this query takes several seconds
    $Provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Continue)
    $NotRemoved  = @()

    foreach ($Name in $Names) {
        try {
            Get-AppxPackage -Name $Name -AllUsers | Remove-AppxPackage -AllUsers
            $Provisioned | Where-Object DisplayName -eq $Name | Remove-AppxProvisionedPackage -Online | Out-Null
        }
        catch { $NotRemoved += "$Name ($($_.Exception.Message))" }   # continue with the next app
    }
    if ($NotRemoved) { throw "Not removed: $($NotRemoved -join '; ')" }
}

# Runs a native program and throws if its exit code is not 0
function Invoke-Native {
    param([Parameter(Mandatory)][scriptblock]$Command)

    # In Windows PowerShell 5.1 stderr output of native programs would throw with 'Stop'
    $ErrorActionPreference = 'Continue'
    $Output = & $Command 2>&1
    if ($LASTEXITCODE -ne 0) { throw "$("$Command".Trim()) returned $LASTEXITCODE. $(($Output | Out-String).Trim())" }
}

# --- Start ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("basic_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "Log file: $LogFile"

    Invoke-Step "Setting Windows language to de-AT." {
        Set-WinSystemLocale de-AT
        Set-WinUILanguageOverride -Language de-AT
    }

    Invoke-Step "Enabling Local Admin and disabling W10 and W11 accounts." {
        # The built-in Administrator always has a SID ending in -500, even when renamed
        Get-LocalUser | Where-Object { $_.SID.Value -like 'S-1-5-21-*-500' } | Enable-LocalUser
        Get-LocalUser -Name 'W10', 'W11' -ErrorAction SilentlyContinue | Disable-LocalUser
        Get-LocalUser | Set-LocalUser -PasswordNeverExpires $true
    }

    Invoke-Step "Setting Network Location Awareness (NLA) service to Delayed Start." {
        Invoke-Native { sc.exe config NlaSvc start= delayed-auto }
    }

    Invoke-Step "Enabling Firewall rules for Remote Desktop, Network Discovery, and File and Printer Sharing." {
        foreach ($Group in $FirewallGroups.Values) {
            # -ErrorAction is needed here: this module ignores the $ErrorActionPreference of the script
            Enable-NetFirewallRule -Group $Group -ErrorAction Stop
        }
    }

    Invoke-Step "Adding 'Jeder' to Remote Desktop Users group." {
        # No Get-LocalGroupMember check: it fails on groups with orphaned or Entra ID members
        try   { Add-LocalGroupMember -SID $SidRemoteDesktopUsers -Member $SidEveryone }
        catch [Microsoft.PowerShell.Commands.MemberExistsException] { }
    }

    Invoke-Step "Privacy adjustments: Disabling telemetry, feedback and consumer features." {
        $DataCollection = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'
        Set-RegValue $DataCollection @{
            AllowTelemetry                 = 0
            DisableOneSettingsDownloads    = 1
            DoNotShowFeedbackNotifications = 1
            LimitDiagnosticLogCollection   = 1
            LimitDumpCollection            = 1
        }

        # Advertising ID
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' @{ DisabledByGroupPolicy = 1 }

        # Customer Experience Improvement Program and application telemetry / inventory
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\SQMClient\Windows' @{ CEIPEnable = 0 }
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppCompat' @{
            AITEnable        = 0
            DisableInventory = 1
        }

        # Crash reports are no longer sent to Microsoft (events are still written to the event log)
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Error Reporting' @{ Disabled = 1 }

        # Activity history (timeline) and clipboard sync across devices
        $System = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
        Set-RegValue $System @{
            EnableActivityFeed        = 0
            PublishUserActivities     = 0
            UploadUserActivities      = 0
            AllowCrossDeviceClipboard = 0
        }

        # Typing and handwriting data
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\InputPersonalization' @{ AllowInputPersonalization = 0 }
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\TabletPC' @{ PreventHandwritingDataSharing = 1 }
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\HandwritingErrorReports' @{ PreventHandwritingErrorReports = 1 }

        # No privacy settings screen at the first sign-in of new users
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' @{ DisablePrivacyExperience = 1 }
    }

    Invoke-Step "Disabling tips, suggestions and automatically installed apps." {
        $CloudContent = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'
        Set-RegValue $CloudContent @{
            DisableWindowsConsumerFeatures     = 1
            DisableSoftLanding                 = 1
            DisableCloudOptimizedContent       = 1
            DisableConsumerAccountStateContent = 1
        }

        # Teams chat icon on the taskbar (3 = hidden)
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Chat' @{ ChatIcon = 3 }

        # Game Bar / Game DVR popups
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' @{ AllowGameDVR = 0 }
    }

    Invoke-Step "Disabling Copilot and Recall." {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' @{ TurnOffWindowsCopilot = 1 }
        $WindowsAI = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI'
        Set-RegValue $WindowsAI @{
            DisableAIDataAnalysis = 1   # no Recall snapshots
            AllowRecallEnablement = 0   # Recall can't be turned on
        }
    }

    Invoke-Step "Adjusting Microsoft Edge settings." {
        # Note: Edge shows "Your browser is managed by your organization" once policies are set
        $Edge = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
        Set-RegValue $Edge @{
            HideFirstRunExperience                        = 1
            DiagnosticData                                = 0
            PersonalizationReportingEnabled               = 0
            ShowRecommendationsEnabled                    = 0
            SpotlightExperiencesAndRecommendationsEnabled = 0
            EdgeShoppingAssistantEnabled                  = 0
            ShowMicrosoftRewards                          = 0
            NewTabPageContentEnabled                      = 0   # no MSN news feed on the new tab page
            NewTabPageHideDefaultTopSites                 = 1   # no sponsored tiles on the new tab page
        }
    }

    Invoke-Step "Removing preinstalled apps: $($RemoveApps.Count) apps." {
        Remove-App $RemoveApps
    }

    Invoke-Step "Adjusting search settings." {
        $Search = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
        Set-RegValue $Search @{
            AllowCloudSearch         = 0
            AllowCortana             = 0
            AllowCortanaAboveLock    = 0
            AllowSearchToUseLocation = 0
            ConnectedSearchUseWeb    = 0
            DisableWebSearch         = 1
        }
    }

    Invoke-Step "Adjusting Explorer settings." {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer' @{ DisableSearchBoxSuggestions = 1 }
    }

    Invoke-Step "Enabling Remote Desktop." {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' @{ fDenyTSConnections = 0 }
    }

    Invoke-Step "Disabling Widgets." {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' @{ AllowNewsAndInterests = 0 }
        Get-Process -Name '*Widget*' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

        Remove-App 'Microsoft.WidgetsPlatformRuntime', 'MicrosoftWindows.Client.WebExperience'
    }

    Invoke-Step "Disabling hibernation and fast startup." {
        Set-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' @{ HiberbootEnabled = 0 }
        # Fails on VMs without hibernation support, that's fine
        try { Invoke-Native { powercfg.exe /hibernate off } } catch { }
    }

    Invoke-Step "Disabling the logon background image." {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' @{ DisableLogonBackgroundImage = 1 }
    }

    Invoke-Step "Disabling lock screen." {
        Set-RegValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' @{ NoLockScreen = 1 }
    }

    Invoke-Step "Setting power button action to shutdown." {
        Invoke-Native { powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_BUTTONS PBUTTONACTION 3 }
        Invoke-Native { powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_BUTTONS PBUTTONACTION 3 }
        # Without this the new values only apply after the next change of the power plan
        Invoke-Native { powercfg.exe /setactive SCHEME_CURRENT }
    }

    Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue

    # --- Summary ---
    $Failed = @($script:Steps | Where-Object Result -ne 'OK')
    if ($Failed) {
        Write-Warning "$($Failed.Count) of $($script:Steps.Count) steps failed:"
        # No table: the long step names would push the result out of a narrow window
        $Failed | ForEach-Object { Write-Host "  $($_.Step) $($_.Result)" -ForegroundColor Yellow }
    }
    else {
        Write-Host "ws.gump.at/basic: All $($script:Steps.Count) steps completed." -ForegroundColor Green
    }
    Write-Host "Some settings (language, fast startup) take effect after a reboot."
}
finally {
    Stop-Transcript | Out-Null
}
