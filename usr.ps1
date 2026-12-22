#  ws.gump.at/usr - User settings (only HKCU, no admin rights needed)
#  Run as the user, NOT as Administrator: irm ws.gump.at/usr | iex

# --- Elevation hint ---
# HKCU belongs to the account PowerShell runs as. Started "as Administrator" with another
# admin account, the settings would end up in that admin's profile instead of the user's.
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if ($currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "Running as Administrator: settings are applied to the account '$env:USERNAME' only. Run this script without admin rights as the user it is meant for."
}

# --- Settings ---
$LogDir = Join-Path $env:LOCALAPPDATA "ws\logs"

# --- Helper functions ---
$script:Steps = New-Object System.Collections.Generic.List[object]

# Runs one step, stops it on the first error and records the result for the summary
function Invoke-Step {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Action)

    Write-Host "ws.gump.at/usr: $Name" -ForegroundColor Cyan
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

# --- Start ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("usr_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "Log file: $LogFile"

    Invoke-Step "Setting UI and keyboard language to de-AT." {
        Set-WinUserLanguageList de-AT -Force
    }

    Invoke-Step "Disabling suggested content, tips and silently installed apps." {
        # Setting the values instead of deleting the key: Windows recreates a deleted
        # ContentDeliveryManager key with its defaults, which turns the ads on again.
        $Cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
        foreach ($Name in @(
            'ContentDeliveryAllowed'
            'FeatureManagementEnabled'
            'OemPreInstalledAppsEnabled'
            'PreInstalledAppsEnabled'
            'PreInstalledAppsEverEnabled'
            'SilentInstalledAppsEnabled'        # apps installed automatically (Candy Crush, ...)
            'SoftLandingEnabled'                # tips
            'SubscribedContentEnabled'
            'SystemPaneSuggestionsEnabled'      # suggestions in Start
            'RotatingLockScreenEnabled'         # Windows Spotlight on the lock screen
            'RotatingLockScreenOverlayEnabled'  # fun facts and tips on the lock screen
            'SubscribedContent-310093Enabled'   # Windows welcome experience after updates
            'SubscribedContent-338387Enabled'   # lock screen facts and tips
            'SubscribedContent-338388Enabled'   # suggestions in Start
            'SubscribedContent-338389Enabled'   # tips and suggestions when using Windows
            'SubscribedContent-338393Enabled'   # suggested content in Settings
            'SubscribedContent-353694Enabled'   # suggested content in Settings
            'SubscribedContent-353696Enabled'   # suggested content in Settings
            'SubscribedContent-353698Enabled'   # suggestions in the timeline
        )) {
            Set-RegValue $Cdm @{ $Name = 0 }
        }

        # "Let's finish setting up your device" screen
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' @{ ScoobeSystemSettingEnabled = 0 }
    }

    Invoke-Step "Adjusting Start menu and taskbar." {
        $Advanced = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
        Set-RegValue $Advanced @{
            Start_IrisRecommendations  = 0   # tips, shortcuts and new apps in "Recommended"
            Start_AccountNotifications = 0   # Microsoft account notifications in Start
            ShowCopilotButton          = 0
        }
        Set-RegValue "$Advanced\TaskbarDeveloperSettings" @{ TaskbarEndTask = 1 }   # "End task" in the taskbar right click menu
    }

    Invoke-Step "Privacy: advertising ID, tailored experiences, app tracking, language list." {
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' @{ Enabled = 0 }
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' @{ TailoredExperiencesWithDiagnosticDataEnabled = 0 }
        # Websites can't read the language list
        Set-RegValue 'HKCU:\Control Panel\International\User Profile' @{ HttpAcceptLanguageOptOut = 1 }
        # Windows doesn't track app launches (used for "Most used" in Start)
        Set-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' @{ Start_TrackProgs = 0 }
        # Never ask for feedback
        Set-RegValue 'HKCU:\Software\Microsoft\Siuf\Rules' @{ NumberOfSIUFInPeriod = 0 }
        Set-RegValue 'HKCU:\Software\Microsoft\Siuf\Rules' @{ PeriodInNanoSeconds = 0 } -Type QWord
    }

    Invoke-Step "Privacy: inking and typing personalization." {
        Set-RegValue 'HKCU:\Software\Microsoft\InputPersonalization' @{
            RestrictImplicitInkCollection  = 1
            RestrictImplicitTextCollection = 1
        }
        Set-RegValue 'HKCU:\Software\Microsoft\InputPersonalization\TrainedDataStore' @{ HarvestContacts = 0 }
        Set-RegValue 'HKCU:\Software\Microsoft\Personalization\Settings' @{ AcceptedPrivacyPolicy = 0 }
    }

    Invoke-Step "Adjusting Windows Search." {
        $Search = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search'
        Set-RegValue $Search @{
            AllowCortana             = 0
            CortanaConsent           = 0
            BingSearchEnabled        = 0
            AllowSearchToUseLocation = 0
            DeviceHistoryEnabled     = 0
            HistoryViewEnabled       = 0
            SearchboxTaskbarMode     = 0   # hide the search box on the taskbar
        }

        $SearchSettings = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings'
        Set-RegValue $SearchSettings @{
            IsDynamicSearchBoxEnabled    = 0   # search highlights
            IsDeviceSearchHistoryEnabled = 0
            IsMSACloudSearchEnabled      = 0   # personal Microsoft account content
        }
    }

    Invoke-Step "Adjusting Explorer: classic context menu, file extensions, This PC." {
        # Classic right click menu on Windows 11
        $ClassicMenu = 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
        New-Item -Path $ClassicMenu -Value '' -Force | Out-Null

        $Advanced = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
        Set-RegValue $Advanced @{
            Hidden                        = 2   # don't show hidden files
            LaunchTo                      = 1   # open Explorer on "This PC"
            HideFileExt                   = 0   # show file extensions
            ShowSyncProviderNotifications = 0   # OneDrive / Microsoft 365 ads in Explorer
        }
    }

    Invoke-Step "Disabling transparency, dark theme for Windows, light theme for apps." {
        $Personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
        Set-RegValue $Personalize @{
            EnableTransparency   = 0
            SystemUsesLightTheme = 0
            AppsUseLightTheme    = 1
        }
    }

    Invoke-Step "Disabling mouse acceleration." {
        # All three values are needed ("Enhance pointer precision" off), they are strings
        $Mouse = 'HKCU:\Control Panel\Mouse'
        Set-RegValue $Mouse @{
            MouseSpeed      = '0'
            MouseThreshold1 = '0'
            MouseThreshold2 = '0'
        } -Type String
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
        Write-Host "ws.gump.at/usr: All $($script:Steps.Count) steps completed." -ForegroundColor Green
    }
    Write-Host "Some settings (language, mouse, search) take effect after signing out and in again."
}
finally {
    Stop-Transcript | Out-Null
}
