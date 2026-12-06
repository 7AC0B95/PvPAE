# PVPAE Auto-Updater

A lightweight, zero-dependency Windows PowerShell watcher that checks GitHub (`7AC0B95/PvPAE`, branch `main`) for new commits and automatically syncs the latest PVPAE addon files into your WoW `_forever_\Interface\AddOns\PVPAE` folder.

- **No Git, Python, Node, or GitHub account required** — runs on built-in Windows PowerShell 5.1.
- **Checks every 20 seconds** using GitHub `ETag` conditional requests — unchanged polls return `304 Not Modified` (0 API quota cost).
- **Safe while WoW is running** — updates addon files cleanly; just type `/reload` in WoW when a notification pops up.
- **Stores config & state outside WoW** in `%LOCALAPPDATA%\PVPAE-Updater\`.

---

## Sharing with Your Friend

Copy/zip the `updater/` folder (`PVPAE-Updater.ps1`, `Start-PVPAE-Updater.bat`, `PVPAE-Updater-Console.bat`, `README.md`) and send it to your friend.

---

## For Your Friend

1. Extract the `updater` folder anywhere permanent (for example `Documents\PVPAE-Updater`).
2. Double-click **`Start-PVPAE-Updater.bat`**.
3. Follow the short setup prompt to confirm your WoW `_forever_\Interface\AddOns` folder (auto-detected or browse to it).
4. A small **P** icon will sit quietly in your Windows System Tray (bottom-right) for your play session.
   - Whenever a new PVPAE update is pushed, it syncs automatically and shows a Windows notification.
   - If WoW is open, just type **`/reload`** in chat to load the new version!
   - Next time you play together, just double-click **`Start-PVPAE-Updater.bat`** again to start watching.

### Right-Click Tray Menu
- **Check for Updates Now** — force an immediate check
- **Open PVPAE AddOn Folder** — opens your synced `Interface\AddOns\PVPAE` folder
- **View Update Log** — opens `%LOCALAPPDATA%\PVPAE-Updater\updater.log`
- **Reconfigure...** — change your WoW AddOn folder
- **Exit** — stop the background watcher

### Console / Advanced Usage
Double-click **`PVPAE-Updater-Console.bat`** to watch in a visible terminal window, or run from PowerShell:
- `.\PVPAE-Updater.ps1 -Once` — check & sync once, then exit
- `.\PVPAE-Updater.ps1 -Configure` — re-run the setup wizard
