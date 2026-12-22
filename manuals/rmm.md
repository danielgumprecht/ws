# N-Able Remote Monitoring & Management - Removal Skript

## Details
1.	Check the CWA service: if ConnectWise Automate ("LTService") is not installed or not running (the script tries to start it once), the script asks whether N-able should be removed anyway. Enter or no input = no, so a PC does not end up without a remote management agent by accident (setting `$RequireCwa`).
2.	Silent uninstall: every Programs and Features entry of N-able / SolarWinds MSP / LogicNow is uninstalled silently first (MSI with `msiexec /x /qn`, Inno Setup with `/VERYSILENT`), with a timeout of 120 seconds per uninstaller. This replaces rmmuninst-alt.ps1.
3.	Disable and stop services, kill processes: the services from the list and every service whose program lies in an N-able folder are disabled (so the recovery options don't restart them) and stopped, then the N-able processes are killed.
4.	Delete services, scheduled tasks and registry entries: the services are deleted with `sc.exe delete` (so they disappear from services.msc), scheduled tasks pointing into N-able folders, leftover Programs and Features entries and the N-able registry keys are removed.
5.	Delete N-able installation directories.
6.	Final check: looks again for services, processes, entries, registry keys and folders and only reports success if nothing is left. Otherwise it lists the leftovers: reboot and run the script again.

## Execution

- press `Windows + R` on Keyboard > on the Bottom left Windows Run Prompt opens
- type `powershell` then press `Shift + Control + Enter` > opens Powershell with elevated Permissions
- In Powershell type `irm ws.gump.at/rmm | iex` > executes the .ps1 script from `https://raw.githubusercontent.com/danielgumprecht/ws/refs/heads/main/rmm.ps1`