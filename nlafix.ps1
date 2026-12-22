#  ws.gump.at/nlafix - Fix network discovery and Network Location Awareness (NLA)
#  Run as Administrator: irm ws.gump.at/nlafix | iex
#  The NLA dependency on DNS is only set on domain controllers, everything else on all PCs.

# --- Admin check (#Requires -RunAsAdministrator does not work with irm | iex) ---
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "This script must be run as Administrator. Please restart PowerShell / Terminal as Administrator."
    return
}

# --- Services needed for network discovery (RpcSs always runs, Windows doesn't allow changing it) ---
foreach ($Name in 'SSDPSRV', 'upnphost') {
    try {
        Set-Service -Name $Name -StartupType Automatic -ErrorAction Stop
        Start-Service -Name $Name -ErrorAction Stop
        Write-Host "ws.gump.at/nlafix: Service $Name is running." -ForegroundColor Cyan
    }
    catch { Write-Warning "Service ${Name}: $($_.Exception.Message)" }
}

# --- Firewall rules, by ID so they are found in every Windows language ---
$FirewallGroups = [ordered]@{
    'Network Discovery'        = '@FirewallAPI.dll,-32752'
    'File and Printer Sharing' = '@FirewallAPI.dll,-28502'
}
foreach ($Group in $FirewallGroups.Keys) {
    try {
        Enable-NetFirewallRule -Group $FirewallGroups[$Group] -ErrorAction Stop
        Write-Host "ws.gump.at/nlafix: Firewall rules enabled: $Group" -ForegroundColor Cyan
    }
    catch { Write-Warning "Firewall rules '$Group': $($_.Exception.Message)" }
}

# --- NLA waits for DNS (ProductType 2 = domain controller) ---
if ((Get-CimInstance Win32_OperatingSystem).ProductType -eq 2) {
    $Output = & sc.exe config NlaSvc depend= NSI/RpcSs/TcpIp/Eventlog/DNS
    if ($LASTEXITCODE -eq 0) { Write-Host "ws.gump.at/nlafix: NLA now depends on DNS. Please reboot." -ForegroundColor Green }
    else { Write-Warning "NLA dependencies: $(($Output | Out-String).Trim())" }
}
else {
    Write-Host "ws.gump.at/nlafix: Not a domain controller, NLA dependencies stay unchanged." -ForegroundColor Yellow
}
