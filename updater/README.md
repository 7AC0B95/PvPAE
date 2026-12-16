# PVPAE Auto-Updater

A lightweight, zero-dependency Windows PowerShell watcher that checks GitHub (`7AC0B95/PvPAE`, branch `main`) for new commits and automatically syncs the `PVPAE/` addon subfolder into your WoW `_forever_\Interface\AddOns\PVPAE` folder. Both you (from your dev repo) and your friend can use it to keep the WoW addon folder clean and up to date.

- **No Git, Python, Node, or GitHub account required** — runs on built-in Windows PowerShell 5.1.
- **Checks every 20 seconds** via GitHub's lightweight Git `info/refs` endpoint and downloads pinned `.zip` archives directly — **zero GitHub API rate-limit usage**.
- **Safe while WoW is running** — updates addon files cleanly; just type `/reload` in WoW when an update appears.
- **Stores config & state outside WoW** in `%LOCALAPPDATA%\PVPAE-Updater\`.

---

## Sharing with Your Friend

Copy/zip the `updater/` folder (`PVPAE-Updater.ps1`, `Start-PVPAE-Updater.bat`, `README.md`) and send it to your friend.

> **Note:** After the repo was restructured to place the addon inside `PVPAE/`, your friend needs this updated `updater/` folder so the script reads from `PVPAE/` instead of the repository root.

---

## For Your Friend

1. Extract the `updater` folder anywhere permanent (for example `Documents\PVPAE-Updater`).
2. Double-click **`Start-PVPAE-Updater.bat`**.
3. On the first run, confirm your WoW `_forever_\Interface\AddOns` folder (auto-detected or browse to it).
4. Leave the window open while you play — it displays the animated **WoW: Forever** emblem alongside a live status card and countdown bar.
   - Whenever a new PVPAE update is pushed, it syncs automatically, plays a gentle chime, and highlights **`Type /reload in WoW!`**
   - Press **`C`** anytime to check immediately, **`R`** to change your WoW folder, or **`Space`** to cycle the flavor line.
   - Close the window when you're done playing.

### Optional CLI Flags
You can also run `PVPAE-Updater.ps1` directly from PowerShell:
- `.\PVPAE-Updater.ps1 -Once` — check & sync once, then exit
- `.\PVPAE-Updater.ps1 -Configure` — re-run the folder setup wizard
- `.\PVPAE-Updater.ps1 -LaunchTray` — run silently in the Windows System Tray instead of an open window
