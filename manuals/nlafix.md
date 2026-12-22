# nlafix

## This PowerShell script does the following:

1.	Enable and start services: It iterates through a list of services (SSDPSRV, upnphost). Each service is set to start automatically at system startup, then the service is started.
2. Set firewall rules: The Windows Firewall rules for “Network Discovery” and “File and Printer Sharing” are enabled to allow network features and shares.
3.	Set dependencies for the NLA service: nlasvc (Network Location Awareness) is configured to depend on several other services (NSI, RpcSs, TcpIp, Eventlog, DNS). This ensures these dependencies are available when NLA starts.

## Technical explanation

- Sets two services to Automatic that Network Discovery depends on, then starts them in the correct order > activates the services required for Network Discovery.
- Re-enables all firewall rules for Network Discovery and File and Printer Sharing > ensures Network Discovery is actually enabled.
- Adds DNS as an additional dependency for the Network Location Awareness service > improves the reliability of Network Discovery, since DNS must be running for NLA to detect the correct network environment (if the network location is incorrect, the NLA service needs a restart after these changes).

## Execution

Note: The NLA dependency on DNS (step 3) is only set on Active Directory Domain Controllers, the script checks this itself. Steps 1 and 2 run on every PC.

- press `Windows + R` on Keyboard > on the Bottom left Windows Run Prompt opens
- type `powershell` then press `Shift + Control + Enter` > opens Powershell with elevated Permissions
- In Powershell type `irm ws.gump.at/nlafix | iex` > executes the .ps1 script from `https://raw.githubusercontent.com/danielgumprecht/ws/refs/heads/main/nlafix.ps1`