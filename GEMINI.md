# PVPAE — Ground Truth Context
Private 2-player KOS World PvP addon for **WoW: Forever** (`Interface: 16001`, 12.0 engine, `AllowLoadGameType: standard, camelot`, `SavedVariables: PVPAEDB`, `v1.0.0`).

## 1. Overview & Load Order
- **Repo:** `PVPAE/` (synced to `_forever_\Interface\AddOns\PVPAE`), `updater/`, `.gitignore`, `GEMINI.md`. Zero local media.
- **`PVPAE.toc` Load Order (all 8 `.lua` loaded; 0 dormant):**
  1. `Core.lua` — event bus (`ns.On`/`Fire`), secret-safe helpers, hub mute, sounds, `/pvpae`/`/kos`, self-test.
  2. `Database.lua` — `PVPAEDB`, targets/guilds CRUD, merges, K/D reconciliation, buffers, heatmap, stats.
  3. `Sync.lua` — `WHISPER` sync (`PVPAE1`), chunker/queue, group presence, 45s heartbeat, `SIGHT`/`EVT`.
  4. `Detector.lua` — KOS/guild scans, Pack Detection, Lock-On, CLEU-free kills/deaths, Blood Debt.
  5. `UI_Theme.lua` — obsidian/slate/gold/crimson/emerald theme, `TIER_INFO`/`TIER_GRADIENTS`, primitives.
  6. `UI_Main.lua` — `920×560` 3-tab UI, modals, minimap, Addon Compartment, `Menu.ModifyMenu`.
  7. `UI_Overlays.lua` — Alert Banner, Lock-On/Blood Debt toasts, nameplates, TargetFrame crest, tooltips.
  8. `UI_WorldMap.lua` — PvP Kill/Death pins (`_G.OpenMapAPI` soft hook + stock fallback).
- **`updater/`:**
  - `PVPAE-Updater.ps1`: standalone PowerShell 5.1 watcher (no Git/deps) polling `7AC0B95/PvPAE` `main` / `20s` via `info/refs` + `.zip` (Console, `-LaunchTray`/`-Tray`, `-Once`, `-Configure`).
  - `Start-PVPAE-Updater.bat`: launcher; state/logs in `%LOCALAPPDATA%\PVPAE-Updater\`.
  - Syncs `PVPAE/`, prunes obsolete managed files, preserves unmanaged files & `SavedVariables`.

## 2. Hard 12.0 Guardrails
- **Secrets:** Read units via `ns.GetSafeUnitInfo(unit)`; check event args, tooltip/menu units & `C_Map` with `ns.IsSecret`.
- **Instances:** Gate scanning, overlays, tooltips, menus, pins, test & sync behind `IsInInstance()` (`Sync.lua` clears queue).
- **Names:** `GetUnitName(unit, false)` keeps `"First Last"`; `ns.NormalizeName` never splits on space/`-`. `Sync.lua` has `StripOwnRealm()`.
- **Frames/Clicks:** `"BackdropTemplate"` on `SetBackdrop`; `plate:IsForbidden()`+detach on `NAME_PLATE_UNIT_REMOVED`; secure buttons: `RegisterForClicks("AnyUp","AnyDown")` & `not InCombatLockdown()` for `SetAttribute`; Compartment arg1=`menuButton`; `ClearRows` clears `GetChildren()`+`GetRegions()`.
- **Map/Deps:** Nil-safe `C_Map` (`pcall`). Pin offsets ÷ `pinScale` (`(canvasW*mx)/pinScale`); never clamp OpenMap stitched coords. No `CLEU`, no deprecated APIs (`LibStub`, `LibDBIcon`, `OptionsSliderTemplate`, `GetAddOnMetadata`, bare `SendAddonMessage`), no external libs (`_G.OpenMapAPI` `major==1` optional).

## 3. Data Model & Sync
- **`PVPAEDB`:**
  - `targets[guid]`: `{guid,name,normName,class,guild,tier(1-3),reason,addedBy,kills={self,partner},deaths={self,partner},associates,updatedAt,deleted}` (`"name:<norm>"` migrates to GUID). `MergeTarget`: LWW scalars/tombstones; always merges K/D (`math.max`, swaps `self`↔`partner`) & `associates`; reconciles vs non-test `pvpEvents`.
  - `guilds[normName]`: `{name, normName, tier, reason, addedBy, updatedAt, deleted}`; LWW (`MergeGuild`). Auto-flagged guilds computed dynamically.
  - `sightings`: max `100` (`testSightings`: `20`).
  - `pvpEvents`: max `1000` (`testPvpEvents`:`30`); `{id,type/eventType,actor("self"|"partner"|"duo"),guid,name,normName,class,level,guild,playerLevel,wasKOS,tier,mapID,x,y,zone,subzone,timestamp}`; `8s` dedup merges→`"duo"`.
  - `heatmap[zone.."::"..subzone]`: `{mapID, zone, subzone, count, lastSeen, timestamps}`, `7d` TTL.
  - `statsMeta`: `{currentStreak, bestStreak}`.
  - `settings`: `partnerName=""`, `soundKey="RAID_WARNING"`, `muteNeutralHubs=true`, `autoAddKiller=false`, `showWorldMapPins=true`, `worldMapPinMaxAgeDays=7` (`0`=Never), `autoGuildThreshold=3`, `alertOnGuildMembers=true`, `showAlertBanner=true`, `showPartnerAlerts=true`, `showLockOnWarning=true`, `showBloodDebtToast=true`, `showNameplateBadges=true`, `showTargetFrameCrest=true`, `showUnitTooltips=true`, `hudScale=1.0`, `mainWindowScale=1.0` (`0.70–1.30`), `mainWindowPos=nil`, `minimapAngle=225`, `neutralHubs={}`.
- **`Sync.lua`:** Prefix `"PVPAE1"`, `"WHISPER"` only, `M<hex>|IDX|TOTAL|DATA`, `210B` chunks (`<=255B`), %-escaped, `10s` stale cleanup, `4`/`0.08s`. `45s` heartbeat (`PING`/`PONG`; `MAN`+`GMAN` if unsynced `>180s`). `CHAT_MSG_SYSTEM` hides `ERR_CHAT_PLAYER_NOT_FOUND_S` within `3s` of auto-send (`15s` backoff). Payloads (`^`-sep, `StripOwnRealm` match): `MAN`, `REQ`, `REC`(15), `GMAN`(`~`), `GREQ`, `GREC`(8), `SIGHT`(16, `30s` CD), `EVT`(15), `PING`/`PONG`.

## 4. Active Features
- **Main Window:** `920×560`, `HIGH`, Esc-close, persisted `mainWindowScale` (`70%–130%`, center-preserving on release)+`mainWindowPos`. Header: Sync Pill, `Sync Now`, `+ Add Target`, `X`. Entry: `31×31` minimap, Compartment.
- **Tab 1 `KOS Targets`:** `Players`|`Guilds (N)`. Players: search, filters (`All`, `Nearby/Recent`, `Arch-Nemesis`), `60px` cards, K/D, Associates, `Edit`, 2-click `Del`. Guilds: Manual KOS + Guilt by Association (`>=autoGuildThreshold`, `Promote`). Player/Guild modals + `Menu.ModifyMenu` for both.
- **Tab 2 `PvP History`:** Replaces `Live Radar & Intel`. Scopes (`All`/`Mine`/`Partner`); tracks KOS+non-KOS kills/deaths. *Stats*: 4 KPIs, 2×2 Spotlights, Class bars, Top 5 Subzones. *Feed*: filters (`All`/`Kills`/`Deaths`/`KOS Sightings`), `Clear Sightings`, 2-click `Clear History`, collapsible `SIGHTING_GROUP`s (`150` max).
- **Tab 3 `Sync & Settings`:** 2-col: Partner Sync, `autoAddKiller`, `autoGuildThreshold` (`Off`/`2-5`), Sound+`Preview`, Hub mute, `Main Window Scale`, `Tactical HUD Scale` (`0.70-1.50x`×`0.93`), 9 warning toggles (`All On`/`Off`), map pin age selector (`1d`/`3d`/`7d`/`30d`/`Never`, default `7d`).
- **Overlays/Map:** Alert Banner (`440×76`/`94`, click `/targetexact`, `[KOS GUILD]`, `PACK DETECTED`, `12s`, `15s` dedup), Lock-On (`4s`), Blood Debt (`15s`), Nameplates (`22×22`: KOS>ManualGuild>AutoGuild>Assoc), `32×32` TargetFrame skull (T3 pulse), `TooltipDataProcessor`. WorldMap: counter-scaled `18×18` Kill/Death pins (`150` max, default 7-day age filter via `worldMapPinMaxAgeDays`), `OpenMapAPI` zoom (`0.72–1.0`)+`"PVPAE PvP Events"` toggle+stock fallback.
- **Slash (`/pvpae`, `/kos`):** toggle, `add`, `addguild`, `remove`, `sync`, `test`, `teststats`.

## 5. Design Decisions & Removed
- **Group-Gated Auto-Sync (By Design):** `ComputePartnerPresence()` auto-syncs/pushes only when grouped (`party*`/`raid*`); manual `Sync Now`/`/pvpae sync` covers ungrouped. Do **not** change or poll friends.
- **Removed (Do Not Re-Add):** Guild Gossip (`GUILD`), Bounties, 3D Intercept waypoints/escape arrows, map sighting pins/floating toggle, `Live Radar & Intel` tab, TargetFrame gradient box/`"KOS T3"` label, separate Alert Banner `TARGET` btn.

## 6. Active Testing Flags
- **Friendly-Player KOS Mode (Hardcoded):** `Detector.lua` (`ScanUnit`) & `UI_Overlays.lua` (`UpdateNameplateBadge`, `RefreshTargetFrameEffect`) omit `info.isEnemy` for friendly KOS/guild testing (pack sweeps, Lock-On, `UNIT_DIED`, `PLAYER_DEAD` stay enemy-only).
- **Self-Test Data:** `/pvpae test` & `teststats` inject ephemeral `testSightings` (`20`) & `testPvpEvents` (`30`) until `/reload`/clear.
