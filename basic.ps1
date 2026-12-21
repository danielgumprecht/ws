#  ws.gump.at/basic - Machine wide base settings
#  Run as Administrator: irm gump.at/basic | iex

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$LogDir = Join-Path $env:ProgramData "ws\logs"

# Well known SIDs and firewall group IDs, independent of the Windows display language
$SidEveryone          = 'S-1-1-0'        # "Jeder" / "Everyone"
$SidRemoteDesktopUsers = 'S-1-5-32-555'  # "Remotedesktopbenutzer" / "Remote Desktop Users"
$FirewallGroups = [ordered]@{
    'Remote Desktop'            = '@FirewallAPI.dll,-28752'
    'Network Discovery'         = '@FirewallAPI.dll,-32752'
    'File and Printer Sharing'  = '@FirewallAPI.dll,-28502'
}
# Fallback, if a group ID is not found (German display names)
$FirewallGroupFallback = @{
    'Remote Desktop'            = 'Remotedesktop'
    'Network Discovery'         = 'Netzwerkerkennung'
    'File and Printer Sharing'  = 'Datei- und Druckerfreigabe'
}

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

# Creates the key if needed and sets a REG_DWORD value
# (New-ItemProperty without -PropertyType creates REG_SZ, which some policies ignore)
function Set-RegDword {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][int]$Value)

    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType DWord -Force | Out-Null
}

# Runs a native program and throws if its exit code is not 0
function Invoke-Native {
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$Arguments, [switch]$IgnoreExitCode)

    # In Windows PowerShell 5.1 stderr output of native programs would throw with 'Stop'
    $ErrorActionPreference = 'Continue'
    $output = & $FilePath @Arguments 2>&1
    if ($LASTEXITCODE -ne 0 -and -not $IgnoreExitCode) {
        throw "$FilePath $($Arguments -join ' ') returned $LASTEXITCODE. $(($output | Out-String).Trim())"
    }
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
        foreach ($User in 'W10', 'W11') {
            Get-LocalUser -Name $User -ErrorAction SilentlyContinue | Disable-LocalUser
        }
        Get-LocalUser | ForEach-Object { Set-LocalUser -InputObject $_ -PasswordNeverExpires $true -ErrorAction SilentlyContinue }
    }

    Invoke-Step "Setting Network Location Awareness (NLA) service to Delayed Start." {
        Invoke-Native sc.exe 'config', 'NlaSvc', 'start=', 'delayed-auto'
    }

    Invoke-Step "Enabling Firewall rules for Remote Desktop, Network Discovery, and File and Printer Sharing." {
        foreach ($Group in $FirewallGroups.Keys) {
            $Rules = @(Get-NetFirewallRule -Group $FirewallGroups[$Group] -ErrorAction SilentlyContinue)
            if (-not $Rules) {
                $Rules = @(Get-NetFirewallRule -DisplayGroup $FirewallGroupFallback[$Group] -ErrorAction SilentlyContinue)
            }
            if (-not $Rules) { throw "Firewall group '$Group' not found." }
            $Rules | Enable-NetFirewallRule
        }
    }

    Invoke-Step "Adding 'Jeder' to Remote Desktop Users group." {
        # No Get-LocalGroupMember check: it fails on groups with orphaned or Entra ID members
        try   { Add-LocalGroupMember -SID $SidRemoteDesktopUsers -Member $SidEveryone }
        catch [Microsoft.PowerShell.Commands.MemberExistsException] { }
    }

    Invoke-Step "Privacy adjustments: Disabling telemetry, feedback and consumer features." {
        $DataCollection = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'
        Set-RegDword $DataCollection 'AllowTelemetry' 0
        Set-RegDword $DataCollection 'DisableOneSettingsDownloads' 1
        Set-RegDword $DataCollection 'DoNotShowFeedbackNotifications' 1

        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
    }

    Invoke-Step "Adjusting search settings." {
        $Search = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
        Set-RegDword $Search 'AllowCloudSearch' 0
        Set-RegDword $Search 'AllowCortana' 0
        Set-RegDword $Search 'AllowCortanaAboveLock' 0
        Set-RegDword $Search 'AllowSearchToUseLocation' 0
        Set-RegDword $Search 'ConnectedSearchUseWeb' 0
        Set-RegDword $Search 'DisableWebSearch' 1
    }

    Invoke-Step "Adjusting Explorer settings." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
    }

    Invoke-Step "Enabling Remote Desktop." {
        Set-RegDword 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' 'fDenyTSConnections' 0
    }

    Invoke-Step "Disabling Widgets." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
        # 0 = not allowed (this was set to 1 before, which allowed Widgets again)
        Set-RegDword 'HKLM:\SOFTWARE\Microsoft\PolicyManager\default\NewsAndInterests\AllowNewsAndInterests' 'value' 0

        Get-Process -Name '*Widget*' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

        foreach ($Package in 'Microsoft.WidgetsPlatformRuntime', 'MicrosoftWindows.Client.WebExperience') {
            Get-AppxPackage -Name $Package -AllUsers -ErrorAction SilentlyContinue |
                Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue
            # Also remove the provisioned package, otherwise new user profiles get Widgets again
            Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
                Where-Object DisplayName -eq $Package |
                Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Out-Null
        }
    }

    Invoke-Step "Disabling hibernation and fast startup." {
        Set-RegDword 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0
        # Not available on VMs without hibernation support: ignore the exit code there
        Invoke-Native powercfg.exe '/hibernate', 'off' -IgnoreExitCode
    }

    Invoke-Step "Disabling the logon background image." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'DisableLogonBackgroundImage' 1
    }

    Invoke-Step "Disabling lock screen." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' 'NoLockScreen' 1
    }

    Invoke-Step "Setting power button action to shutdown." {
        Invoke-Native powercfg.exe '/setacvalueindex', 'SCHEME_CURRENT', 'SUB_BUTTONS', 'PBUTTONACTION', '3'
        Invoke-Native powercfg.exe '/setdcvalueindex', 'SCHEME_CURRENT', 'SUB_BUTTONS', 'PBUTTONACTION', '3'
        # Without this the new values only apply after the next change of the power plan
        Invoke-Native powercfg.exe '/setactive', 'SCHEME_CURRENT'
    }

    Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue

    # --- Summary ---
    $Failed = @($script:Steps | Where-Object Result -ne 'OK')
    if ($Failed) {
        Write-Warning "$($Failed.Count) of $($script:Steps.Count) steps failed:"
        $Failed | Format-Table -AutoSize -Wrap | Out-Host
    }
    else {
        Write-Host "ws.gump.at/basic: All $($script:Steps.Count) steps completed." -ForegroundColor Green
    }
    Write-Host "Some settings (language, fast startup) take effect after a reboot."
}
finally {
    Stop-Transcript | Out-Null
}
