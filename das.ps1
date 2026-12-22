#  ws.gump.at/das - Disable all autostart applications (user and system)
#  Run as Administrator for user AND system entries: irm ws.gump.at/das | iex
#  Without admin rights only the entries of the current user are disabled.
#
#  Entries are DISABLED, not deleted, exactly like Task Manager > Startup apps does it,
#  so every app can be enabled again there. Covered:
#    - Run keys (HKCU, HKLM, HKLM 32 bit)
#    - Startup folders (user and all users)
#    - Store apps with a startup task (e.g. Teams, Spotify) of the current user

# --- Settings ---
# Entries that stay enabled (value or file names, wildcards allowed)
$KeepNames = @(
    'SecurityHealth'     # Windows Security tray icon
)

$StartupApproved = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'

# --- Helper functions ---
$script:Results = New-Object System.Collections.Generic.List[object]

function Test-Keep {
    param([string]$Name)
    foreach ($Pattern in $KeepNames) { if ($Name -like $Pattern) { return $true } }
    return $false
}

# Marks one entry as disabled in a StartupApproved key (first byte 3 = disabled, then the time as FILETIME)
function Disable-StartupEntry {
    param([string]$ApprovedKey, [string]$Name, [string]$Source)

    if (Test-Keep $Name) {
        $script:Results.Add([pscustomobject]@{ Name = $Name; Source = $Source; Result = 'Kept' })
        return
    }

    $Current = (Get-ItemProperty -LiteralPath $ApprovedKey -Name $Name -ErrorAction SilentlyContinue).$Name
    if ($Current -is [byte[]] -and $Current.Length -gt 0 -and ($Current[0] -band 1)) {
        $script:Results.Add([pscustomobject]@{ Name = $Name; Source = $Source; Result = 'Already disabled' })
        return
    }

    try {
        if (-not (Test-Path -LiteralPath $ApprovedKey)) { New-Item -Path $ApprovedKey -Force | Out-Null }
        [byte[]]$Value = @(3, 0, 0, 0) + [BitConverter]::GetBytes((Get-Date).ToFileTimeUtc())
        New-ItemProperty -LiteralPath $ApprovedKey -Name $Name -Value $Value -PropertyType Binary -Force -ErrorAction Stop | Out-Null
        $Result = 'Disabled'
    }
    catch { $Result = "Failed: $($_.Exception.Message)" }
    $script:Results.Add([pscustomobject]@{ Name = $Name; Source = $Source; Result = $Result })
}

# All value names of a Run key (without the default value)
function Get-RunEntries {
    param([string]$Path)
    $Key = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($Key) { $Key.GetValueNames() | Where-Object { $_ } }
}

# All files in a startup folder (without desktop.ini)
function Get-StartupFolderEntries {
    param([string]$Path)
    Get-ChildItem -LiteralPath $Path -File -Force -ErrorAction SilentlyContinue |
        Where-Object Name -ne 'desktop.ini' |
        Select-Object -ExpandProperty Name
}

# --- Start ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$IsAdmin = $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Host "ws.gump.at/das: Disabling all autostart applications." -ForegroundColor Cyan
if (-not $IsAdmin) {
    Write-Warning "No admin rights: only the autostart entries of '$env:USERNAME' are disabled, system entries stay as they are."
}

# --- Current user ---
foreach ($Name in Get-RunEntries 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run') {
    Disable-StartupEntry "HKCU:\$StartupApproved\Run" $Name 'User (Run)'
}
foreach ($Name in Get-StartupFolderEntries ([Environment]::GetFolderPath('Startup'))) {
    Disable-StartupEntry "HKCU:\$StartupApproved\StartupFolder" $Name 'User (Startup folder)'
}

# Store apps: State 2 = enabled, 1 = disabled by the user
$AppModel = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\SystemAppData'
Get-ChildItem -LiteralPath $AppModel -ErrorAction SilentlyContinue |
    Get-ChildItem -ErrorAction SilentlyContinue |
    ForEach-Object {
        $State = (Get-ItemProperty -LiteralPath $_.PSPath -Name 'State' -ErrorAction SilentlyContinue).State
        if ($State -ne 2) { return }

        $App = '{0} ({1})' -f (Split-Path $_.PSParentPath -Leaf), $_.PSChildName
        if (Test-Keep $App) {
            $script:Results.Add([pscustomobject]@{ Name = $App; Source = 'User (Store app)'; Result = 'Kept' })
            return
        }
        try {
            Set-ItemProperty -LiteralPath $_.PSPath -Name 'State' -Value 1 -Type DWord -ErrorAction Stop
            $Result = 'Disabled'
        }
        catch { $Result = "Failed: $($_.Exception.Message)" }
        $script:Results.Add([pscustomobject]@{ Name = $App; Source = 'User (Store app)'; Result = $Result })
    }

# --- System (all users) ---
if ($IsAdmin) {
    foreach ($Name in Get-RunEntries 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run') {
        Disable-StartupEntry "HKLM:\$StartupApproved\Run" $Name 'System (Run)'
    }
    foreach ($Name in Get-RunEntries 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
        Disable-StartupEntry "HKLM:\$StartupApproved\Run32" $Name 'System (Run, 32 bit)'
    }
    foreach ($Name in Get-StartupFolderEntries ([Environment]::GetFolderPath('CommonStartup'))) {
        Disable-StartupEntry "HKLM:\$StartupApproved\StartupFolder" $Name 'System (Startup folder)'
    }
}

# --- Summary ---
if ($script:Results.Count) {
    $script:Results | Sort-Object Source, Name | Format-Table -AutoSize -Wrap | Out-Host
}
else {
    Write-Host "No autostart applications found."
}
$Disabled = @($script:Results | Where-Object Result -eq 'Disabled').Count
Write-Host "ws.gump.at/das: $Disabled autostart application(s) disabled. They can be enabled again in Task Manager > Startup apps." -ForegroundColor Green
