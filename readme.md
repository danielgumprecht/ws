# Windows Scripts

This tool is for internal purposes only and is not intended for the general public.

Ziel ist es, das setzen diverser Einstellungen zu vereinfachen und zu optimieren und dabei die Interaktion mit dem Benutzer zu minimieren.

### Skripte

Das Repository besteht aus mehreren unterschiedlichen Skripten

- accountnuker.ps1 - Meldet alle Microsoft 365 / Office / Geschäfts-, Schul- und persönlichen Microsoft-Konten des aktuellen Benutzers ab (WAM, Office-Caches, Anmeldeinformationsverwaltung). Dieser Skript ist als betroffener Benutzer auszuführen (nicht als anderer Admin), das Windows-Anmeldekonto bleibt unverändert.
- ads.ps1 - Installiert Active Directory Services, DHCP und DNS Server, und justiert diverse Einstellungen. Dieser Skript ist für Windows Server gemacht.
- basic.ps1 - Dieser Skript ist als Administrator auszuführen, da dieser Maschinenbezogene änderungen vornimmt, um Windows zuverlässiger, leicher zu Verwalten und weniger aufdringlich macht.
- das.ps1 - Deaktiviert alle Programme im Autostart (wie im Task-Manager, wieder aktivierbar). Als Administrator für Benutzer- und System-Autostart, ohne Admin nur für den aktuellen Benutzer.
- lang.ps1 - Setzt die Windows Sprache auf de-AT. Dieser Skript ist mit und ohne Admin auszuführen.
- nfr.ps1 - Network Firewall Rules: aktiviert Netzwerkerkennung, Remotedesktop und die Datei- und Druckerfreigabe.
- pnp.ps1 - Entfernt nicht mehr vorhandene Geräte (Geistergeräte), die OneNote-Drucker und ältere, nicht verwendete Treiberversionen aus dem Treiberspeicher. Als Administrator auszuführen.
- rdpnla.ps1 - Deaktiviert bei Remotedesktop die Anmeldung vor dem Verbindungsaufbau (NLA). Nur verwenden, wenn sich Clients sonst nicht verbinden können. Als Administrator auszuführen.
- sec.ps1 - Security: Deaktiviert alte TLS Versionen und SMB1
- srv.ps1 - Deinstalliert Defender, intalliert NetFX3, deaktiviert Server Manager Autostart und justiert die Internet Explorer Sicherheitseinstellungen. Dieser Skript ist für Windows Server gemacht.
- svc.ps1 - Fragt pro Thema (Drucken, Bluetooth, Remotedesktop, Smartcards, Standort, Xbox, ...), ob es gebraucht wird, und deaktiviert die Dienste der nicht benötigten Themen. Legt vorher eine Sicherung an, die beim nächsten Aufruf wiederhergestellt werden kann. Als Administrator auszuführen.
- usr.ps1 - Userbezogener Skript, der die Windows Oberfläche weniger aufdringlich macht (Werbung, Tipps, Vorschläge, Datenschutz). Dieser Skript ist ohne Admin als der jeweilige Benutzer auszuführen.
- wdt.ps1 - Windows Deployment Tool: Für neue Clients, macht alles was basic.ps1 tut, aber installiert auch noch einige Programme und stellt die powercfg auf High Performance Plan um.

# Wie ausführen?

Um das Tool auszuführen, folgen Sie diesen Schritten:

1. Drücken Sie Windows + X
2. Wählen Sie Windows PowerShell (Administrator) / Terminal (Administrator)
3. Geben Sie zum Beispiel `irm gump.at/basic | iex` ein
4. Drücken Sie Enter