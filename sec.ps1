#  ws.gump.at/sec - Security hardening for Windows clients and servers
#  Run as Administrator: irm https://gump.at/sec | iex
#
#  Every changed registry value is written to the log with its old value (ProgramData\ws\logs).
#  Remote Desktop settings are not touched. Reboot afterwards.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Settings ---
$LogDir = Join-Path $env:ProgramData "ws\logs"

# Requires signed SMB connections. Off by default: old NAS devices and scanners often can't do it.
$RequireSmbSigning = $false

# Defender attack surface reduction rules (block)
$AsrRules = [ordered]@{
    'Credential theft from lsass.exe'          = '9e6c4e1f-7d60-472f-ba1a-a39ef669e4b2'
    'Executable content from mail and webmail' = 'be9ba2d9-53ea-4cdc-84e5-9b1eeee46550'
    'Persistence through WMI events'           = 'e6db77e5-3df2-4cf1-b95a-636979351e5b'
}

# --- Helper functions ---
$script:Steps = New-Object System.Collections.Generic.List[object]

# Runs one step, stops it on the first error and records the result for the summary.
# A step can return a text (e.g. why it was skipped), which is shown instead of "OK".
function Invoke-Step {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][scriptblock]$Action)

    Write-Host "ws.gump.at/sec: $Name" -ForegroundColor Cyan
    try {
        $ErrorActionPreference = 'Stop'
        $Note = & $Action | Where-Object { $_ -is [string] } | Select-Object -Last 1
        $Result = if ($Note) { $Note } else { 'OK' }
    }
    catch {
        Write-Warning "$Name failed: $($_.Exception.Message)"
        $Result = "Failed: $($_.Exception.Message)"
    }
    $script:Steps.Add([pscustomobject]@{ Step = $Name; Result = $Result })
}

# Creates the key if needed, sets a REG_DWORD value and logs the change
function Set-RegDword {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][int]$Value)

    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    $Old = (Get-ItemProperty -LiteralPath $Path -ErrorAction SilentlyContinue).$Name
    if ($null -ne $Old -and $Old -eq $Value) { return }

    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType DWord -Force | Out-Null
    Write-Host ("  {0}\{1}: {2} -> {3}" -f $Path, $Name, $(if ($null -eq $Old) { 'not set' } else { $Old }), $Value)
}

# --- Start ---
New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
$LogFile = Join-Path $LogDir ("sec_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date))
Start-Transcript -Path $LogFile -Force | Out-Null

try {
    Write-Host "Log file: $LogFile"
    $Build    = [Environment]::OSVersion.Version.Build
    $IsClient = (Get-CimInstance Win32_OperatingSystem).ProductType -eq 1

    # --- Network protocols ---
    Invoke-Step "Disabling SSL 2.0, SSL 3.0, TLS 1.0 and TLS 1.1." {
        $Protocols = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols'
        foreach ($Protocol in 'SSL 2.0', 'SSL 3.0', 'TLS 1.0', 'TLS 1.1') {
            foreach ($Role in 'Server', 'Client') {
                $Key = "$Protocols\$Protocol\$Role"
                Set-RegDword $Key 'Enabled' 0
                Set-RegDword $Key 'DisabledByDefault' 1
                # The old version of this script created subkeys instead of values, without any effect
                foreach ($Wrong in 'Enabled', 'DisabledByDefault') {
                    if (Test-Path -LiteralPath "$Key\$Wrong") { Remove-Item -LiteralPath "$Key\$Wrong" -Recurse -Force }
                }
            }
        }
        # Older .NET programs use TLS 1.2 as well, otherwise they could no longer connect
        foreach ($Root in 'HKLM:\SOFTWARE\Microsoft\.NETFramework', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\.NETFramework') {
            foreach ($Version in 'v2.0.50727', 'v4.0.30319') {
                Set-RegDword "$Root\$Version" 'SchUseStrongCrypto' 1
                Set-RegDword "$Root\$Version" 'SystemDefaultTlsVersions' 1
            }
        }
    }

    Invoke-Step "Disabling SMB 1." {
        Set-SmbServerConfiguration -EnableSMB1Protocol $false -Force
        # Also removes the SMB 1 client. "Disabled" also covers "DisabledWithPayloadRemoved"
        $Feature = Get-WindowsOptionalFeature -Online -FeatureName 'SMB1Protocol' -ErrorAction SilentlyContinue
        if ($Feature -and "$($Feature.State)" -notlike 'Disabled*') {
            Disable-WindowsOptionalFeature -Online -FeatureName 'SMB1Protocol' -NoRestart -WarningAction SilentlyContinue | Out-Null
        }
    }

    Invoke-Step "Blocking SMB guest access without a password." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation' 'AllowInsecureGuestAuth' 0
        Set-RegDword 'HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters' 'AllowInsecureGuestAuth' 0
    }

    if ($RequireSmbSigning) {
        Invoke-Step "Requiring SMB signing." {
            Set-SmbServerConfiguration -RequireSecuritySignature $true -Force
            Set-SmbClientConfiguration -RequireSecuritySignature $true -Force
        }
    }

    Invoke-Step "Disabling LLMNR (name spoofing in the local network)." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' 'EnableMulticast' 0
    }

    # --- Passwords and sign-in ---
    Invoke-Step "Protecting passwords: NTLMv2 only, no LM hashes, no WDigest, no network logon with empty password." {
        $Lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
        Set-RegDword $Lsa 'LmCompatibilityLevel' 5       # refuse LM and NTLMv1
        Set-RegDword $Lsa 'NoLMHash' 1
        Set-RegDword $Lsa 'LimitBlankPasswordUse' 1      # accounts without a password only at the PC itself
        Set-RegDword $Lsa 'RestrictAnonymousSAM' 1
        Set-RegDword 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\WDigest' 'UseLogonCredential' 0
    }

    Invoke-Step "Enabling LSA protection." {
        # 2 = without UEFI lock, so it can be turned off again. Only known since Windows 11 22H2.
        if ($Build -lt 22621) { return "Skipped: needs Windows 11 22H2 or newer" }
        $Lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
        if ((Get-ItemProperty -LiteralPath $Lsa).RunAsPPL -eq 1) { return "OK (already enabled with UEFI lock)" }
        Set-RegDword $Lsa 'RunAsPPL' 2
    }

    Invoke-Step "Making sure User Account Control (UAC) is on." {
        $Policies = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
        Set-RegDword $Policies 'EnableLUA' 1
        Set-RegDword $Policies 'PromptOnSecureDesktop' 1
    }

    # --- Attack surface ---
    Invoke-Step "Disabling AutoRun for all drives." {
        $Explorer = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
        Set-RegDword $Explorer 'NoDriveTypeAutoRun' 255
        Set-RegDword $Explorer 'NoAutorun' 1
    }

    Invoke-Step "Disabling Windows Remote Assistance." {
        Set-RegDword 'HKLM:\SYSTEM\CurrentControlSet\Control\Remote Assistance' 'fAllowToGetHelp' 0
    }

    Invoke-Step "Only administrators can install printer drivers." {
        Set-RegDword 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint' 'RestrictDriverInstallationToAdministrators' 1
    }

    Invoke-Step "Removing PowerShell 2.0 (bypasses the logging and virus scan of newer versions)." {
        $Feature = Get-WindowsOptionalFeature -Online -FeatureName 'MicrosoftWindowsPowerShellV2Root' -ErrorAction SilentlyContinue
        if ($Feature -and "$($Feature.State)" -notlike 'Disabled*') {
            Disable-WindowsOptionalFeature -Online -FeatureName 'MicrosoftWindowsPowerShellV2Root' -NoRestart -WarningAction SilentlyContinue | Out-Null
        }
    }

    # --- Protection features ---
    Invoke-Step "Enabling SmartScreen for apps and downloads." {
        $System = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
        Set-RegDword $System 'EnableSmartScreen' 1
        New-ItemProperty -LiteralPath $System -Name 'ShellSmartScreenLevel' -Value 'Warn' -PropertyType String -Force | Out-Null
    }

    Invoke-Step "Enabling the Windows Firewall for all networks." {
        # On servers a firewall that was turned off on purpose could cut off running services
        if (-not $IsClient) {
            $Off = @(Get-NetFirewallProfile | Where-Object { "$($_.Enabled)" -ne 'True' })
            if ($Off) { return "Skipped on servers, please check: firewall is off for $($Off.Name -join ', ')" }
            return
        }
        Set-NetFirewallProfile -All -Enabled True
    }

    Invoke-Step "Microsoft Defender: unwanted apps, network protection, attack surface rules." {
        $Status = Get-MpComputerStatus -ErrorAction SilentlyContinue
        if (-not $Status -or -not $Status.AntivirusEnabled -or "$($Status.AMRunningMode)" -ne 'Normal') {
            return "Skipped: Defender is not the active antivirus"
        }
        Set-MpPreference -PUAProtection Enabled
        Set-MpPreference -EnableNetworkProtection Enabled
        foreach ($Rule in $AsrRules.Keys) {
            Add-MpPreference -AttackSurfaceReductionRules_Ids $AsrRules[$Rule] -AttackSurfaceReductionRules_Actions Enabled
            Write-Host "  Block: $Rule"
        }
    }

    # --- Summary ---
    Write-Host ""
    # No table: the long step names would push the result out of a narrow window
    foreach ($Step in $script:Steps) {
        $Color = if ($Step.Result -like 'OK*') { 'Green' } elseif ($Step.Result -like 'Failed*') { 'Red' } else { 'Yellow' }
        Write-Host "  [$($Step.Result)] $($Step.Step)" -ForegroundColor $Color
    }

    $Failed = @($script:Steps | Where-Object Result -like 'Failed*')
    if ($Failed) { Write-Warning "$($Failed.Count) of $($script:Steps.Count) steps failed, see the list above." }
    else { Write-Host "ws.gump.at/sec: Security settings applied." -ForegroundColor Green }
    Write-Warning "Please reboot, some settings (TLS, SMB 1, LSA protection) only take effect afterwards."
}
finally {
    Stop-Transcript | Out-Null
}
