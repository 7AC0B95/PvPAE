# PVPAE — Ground Truth Context

Private two-player **Kill-on-Sight (KOS) World PvP & Tactical Intelligence** addon for **WoW: Forever (Patch 1.60.1 / Interface `16001`)** running on the **Mainline 12.0 client engine** (`AllowLoadGameType: standard, camelot`) with Blizzard Secret Values protections.

---

## 1. File Architecture & Load Order (`PVPAE.toc`)
**Repository Structure:**
- `PVPAE/` — WoW addon source files (`PVPAE.toc` + 8 `.lua` files) synced into `_forever_\Interface\AddOns\PVPAE`
- `updater/` — Windows PowerShell GitHub auto-updater (`PVPAE-Updater.ps1`, `Start-PVPAE-Updater.bat`, `README.md`)
- Repo root — `.gitignore`, `GEMINI.md`, and other repo-level docs/config

All 8 files in `PVPAE/` are actively loaded in strict dependency order (no dormant files):
1. `Core.lua` — Pub/sub event bus (`ns.On`/`ns.Fire`), Secret-Value-safe unit/position helpers, neutral-hub detection, alert sound system, `/pvpae` & `/kos` slash commands, self-test routine.
2. `Database.lua` — `PVPAEDB` initialization, CRUD, delta merge (`DB.MergeTarget`), placeholder GUID deduplication, sighting/PvP event ring buffers, 7-day subzone heatmap, intel clearing.
3. `Sync.lua` — Partner-only `WHISPER` sync (`PVPAE1` prefix), 255-byte chunker/reassembler, paced outbound queue, manifest handshake, 45s `PING`/`PONG` heartbeat, real-time partner sighting relay.
4. `Detector.lua` — Multi-sensor KOS scanning, Pack Detection & associate tracking, Lock-On early warning, CLEU-free kill/death attribution, Blood Debt & optional auto-add killer.
5. `UI_Theme.lua` — Obsidian/slate/gold/crimson/emerald palette, shared `Theme.TIER_INFO` & `Theme.TIER_GRADIENTS`, standalone UI primitives (no external libraries).
6. `UI_Main.lua` — 3-tab Main Command Window (`HIGH` strata, `SetToplevel(true)`), Quick-Add/Edit modal (`DIALOG` strata), rounded minimap button, Addon Compartment entry, `Menu.ModifyMenu` right-click unit menu.
7. `UI_Overlays.lua` — Click-to-target Sighting/Wingman Alert Banner, Lock-On Warning, Blood Debt toast, Nameplate Badges, TargetFrame skull crest, `TooltipDataProcessor` unit tooltips.
8. `UI_WorldMap.lua` — Historical **PvP Kill & Death Event** pins on `WorldMapFrame` with `OpenMapAPI` (`_G.OpenMapAPI` v1/v5+) stitched/zoom support and stock Blizzard map fallback.

---

## 2. Active Features
- **Slash Commands (`/pvpae`, `/kos`):** No args (toggle UI), `add [reason]` (prefilled Quick-Add modal), `remove` (delete current target from KOS), `sync` (manifest handshake), `test` (mock Arch-Nemesis Alert Banner, nameplate preview, and test World Map kill pin).
- **Main Command Window (`UI_Main.lua`, 700×480):**
  - Header: `PVPAE` title, Live Partner Sync Pill (`ONLINE <60s` green / `IDLE <10m` amber / `OFFLINE` gray), `Sync Now`, calm-green (`emerald`) `+ Add Target`, and `X`.
  - **Tab 1 — `KOS Targets`:** Live search (name/guild/reason), filter pills (`All`, `Nearby/Recent`, `Arch-Nemesis`), `60px` target cards (`rowH = 64`) with fixed-column Tier pill (`-280`), separate single-line bounded Name / `<Guild>` / Reason, combined K/D (`You: X-Y | Partner: X-Y`), Associates count, `Edit`, two-click confirm `Del` → `Sure?` (3s auto-revert), and full-details hover tooltip.
  - **Tab 2 — `Live Radar & Intel`:** Top-right `Clear All Intel` button, chronological sightings feed with per-row `Clear` button (clears intel for that player), and **Contested Subzone Hotspots (7-Day Rolling)** merged below.
  - **Tab 3 — `Sync & Settings`:** Partner `"First Last"` input + `Save Partner`, `Auto-Mute Audio Alerts in Neutral Hubs / Sanctuaries`, `Auto-Add Killers to KOS on PvP Death (Skipping the dialog window)`, `Show PvP Event Icons on World Map`, Alert Sound dropdown + `Preview`, and `Tactical HUD Scale` slider (`0.70x`–`1.50x`, scales only floating HUD overlays).
- **Entry Points & Context Menu:** Classic rounded draggable minimap button (`MiniMap-TrackingBorder`, Left-click toggle / Right-click sync), `AddonCompartmentFrame` entry, and `Menu.ModifyMenu` (`MENU_UNIT_PLAYER`, `MENU_UNIT_ENEMY_PLAYER`, `MENU_UNIT_TARGET`) dynamically toggling **"Add to PVPAE KOS"** vs **"Remove from PVPAE KOS"**.
- **Quick-Add / Edit Modal:** Auto-populates target `guid`, `"First Last"`, class, guild; tier selector pills use `Theme.TIER_GRADIENTS` horizontal gradients (`T1` slate-blue, `T2` amber-gold, `T3` crimson-blood).
- **Tactical HUD Overlays (`UI_Overlays.lua`):**
  - **Sighting / Wingman Alert Banner:** Entire banner (except `X`) is a `SecureActionButtonTemplate,BackdropTemplate` running `/targetexact <First Last>` on click. Compact height (`64px` / `80px` with single-line truncated gold `Reason: ...`), `[Partner]` tag for wingman sightings, `PACK DETECTED` badge, 12s auto-hide, 15s dedup between local and partner alerts.
  - **Lock-On Early Warning:** 4s top amber banner when a hostile player targets you or your partner.
  - **Blood Debt Toast:** 15s bottom toast on revive after PvP death (`+ Add to KOS` + `Dismiss`, or `- Auto-added to KOS` with `AddBtn` hidden when `autoAddKiller` is enabled).
  - **Nameplate Badges:** Color-coded skull above KOS targets, amber mark above Known Associates.
  - **TargetFrame KOS Crest:** Minimalist non-interactive threat-colored skull icon at `TargetFrame` top-right (pulses for T3 Arch-Nemesis).
  - **Unit Tooltips:** `TooltipDataProcessor` appends Tier, Reason, Added By, Combined K/D, and Known Associates count (or Associate parent).
- **World Map PvP Event Pins (`UI_WorldMap.lua`):**
  - Renders `PVPAEDB.pvpEvents` (+ `testPvpEvents`) only: `18x18` circular obsidian badges with Brushed Gold ring + crossed swords (`KILL`) or Crimson ring + skull (`DEATH`), fading by age (`1.0` <2h, `0.85` <24h, `0.60` >=24h).
  - Integrates with `OpenMapAPI` (`IsStitched`, `WorldFromMap`/`MapFromWorld`, `GetView` zoom tapering `0.72`–`1.0`, `ArtTopLevel`, `OpenMap_ViewChanged`/`OpenMap_StitchedChanged`, and `RegisterMenuToggle` `"PVPAE PvP Events"` synced with **Sync & Settings**).
  - Stock Blizzard map fallback supports zone view and continent-view projection via `C_Map.GetWorldPosFromMapPos` / `GetMapPosFromWorldPos`.
- **Detection (`Detector.lua`):**
  - Scans via `NAME_PLATE_UNIT_ADDED`, `PLAYER_TARGET_CHANGED`, `UPDATE_MOUSEOVER_UNIT`, `PLAYER_SOFT_ENEMY_CHANGED` (45s per-GUID alert cooldown).
  - Pack Detection sweeps hostile nameplates (2+ hostiles flags `PACK DETECTED` and adds co-present hostiles to `associates`).
  - Kill attribution via `PARTY_KILL` or 4s Feign-Death-filtered `UNIT_DIED` + honor/PvP kill correlation; logs `"KILL"` to `pvpEvents`.
  - Death attribution caches killer on `PLAYER_DEAD` (`target` → `mouseover` → hostile nameplates → `recentHostiles` within 15s), resolves on `PLAYER_ALIVE`/`PLAYER_UNGHOST`, logs `"DEATH"` to `pvpEvents`, increments deaths or auto-adds if `autoAddKiller` is on.

---

## 3. Removed / Disabled Features ("Do Not Re-Add")
- **Guild Gossip (`GUILD` channel alerts & 60s suppression cache):** Removed; addon is strictly private for two friends.
- **Bounty System & Bounties Tab:** Removed (`PVPAEDB.bounties`, reward/issuer fields, kill verification, modal input, `Bounties` filter pill); Hotspots merged into `Live Radar & Intel` (3 tabs total).
- **3D Intercept Waypoints & Escape-Route Routing:** Removed (`C_Map.SetUserWaypoint`/`C_SuperTrack` buttons, `Escape:` compass direction, map escape-route vector arrows); partners always play near each other. Location history is still saved.
- **World Map Sighting Pins & Floating Map Toggle Button:** Removed; World Map displays historical PvP kill/death events only, toggled via OpenMap's menu toggle and **Sync & Settings**.
- **TargetFrame Full-Frame Gradient Box & `"KOS T3"` Label:** Removed as visually noisy over health/resource bars; keep only the top-right threat-colored skull crest.
- **Separate `TARGET` Button on Alert Banner:** Replaced by making the entire Alert Banner clickable for `/targetexact`.

---

## 4. Data & Sync Contracts
- **`PVPAEDB` Top-Level Keys:**
  - `targets[guid]`: `{ guid, name, normName, class, guild, tier (1–3), reason, addedBy, kills = { self, partner }, deaths = { self, partner }, associates = { [guid] = name }, updatedAt, deleted }`. Manual name-only entries use `"name:<normName>"` until migrated to a real `Player-...` GUID.
  - `sightings`: ring buffer (max 100); ephemeral `testSightings` (max 20).
  - `pvpEvents`: ring buffer (max 200); ephemeral `testPvpEvents` (max 10). Fields: `{ type, eventType ("KILL"|"DEATH"), guid, name, class, level, guild, tier, mapID, x, y, zone, subzone, timestamp, isTest }`.
  - `heatmap[zone.."::"..subzone]`: `{ mapID, zone, subzone, count, lastSeen, timestamps }`, pruned > 7 days.
  - `settings`: `{ partnerName, soundKey, muteNeutralHubs, autoAddKiller, showWorldMapPins, hudScale, minimapAngle, neutralHubs }`.
- **Internal Event Bus (`ns.Fire` / `ns.On`):**
  - Lifecycle: `ADDON_LOADED_PVPAE`, `PLAYER_LOGIN`, `PLAYER_ENTERING_WORLD`, `DB_INITIALIZED`, `TEST_TRIGGERED`
  - Data/Settings: `SETTING_CHANGED`, `TARGET_UPDATED`, `TARGET_DELETED`, `TARGET_MERGED`, `SIGHTING_ADDED`, `PVP_EVENT_ADDED`, `INTEL_CLEARED`, `MAP_SETTINGS_CHANGED`
  - Detection/Overlays: `KOS_DETECTED`, `LOCK_ON_WARNING`, `BLOOD_DEBT_TRIGGERED`, `NAMEPLATE_ATTACH`, `NAMEPLATE_DETACH`
  - Sync/UI: `SYNC_REQUEST_NOW`, `SYNC_STATUS_CHANGED`, `PARTNER_SIGHTING_RECEIVED`, `UI_TOGGLE_MAIN`, `UI_OPEN_QUICK_ADD`
- **Partner Sync Protocol (`Sync.lua`, prefix `"PVPAE1"`, `"WHISPER"` only):**
  - Packet envelope: `MSG_ID|INDEX|TOTAL|DATA` (210-byte data chunks, <=255 bytes total, percent-escaped, 10s stale-chunk cleanup).
  - Outbound pacing: `outboundQueue` flushes 4 chunks every `0.08s` (clears in instances).
  - Payload kinds (`^`-delimited): `MAN` (`guid=updatedAt` manifest), `REQ` (comma-separated GUIDs), `REC` (15-field target record), `SIGHT` (14-field live wingman sighting, 30s per-GUID cooldown), `PING` / `PONG` (45s heartbeat; auto-sends `MAN` if unsynced >180s).
  - Merge rule (`DB.MergeTarget`): newer `updatedAt` wins for scalar fields & tombstones; `kills`/`deaths` (`math.max`, swapping `self` ↔ `partner`) and `associates` (union) always merge even when `inTs <= exTs`; placeholder `"name:..."` records deduplicate/migrate into real GUIDs.

---

## 5. Guardrails & Gotchas (WoW: Forever `16001` / 12.0 Engine)
- **Secret Values:** Always route unit reads through `ns.GetSafeUnitInfo(unit)` in `Core.lua`; never call `UnitGUID`/`UnitName`/etc. directly in other files. Gate all scanning, overlays, and sync behind `if IsInInstance() then return end`.
- **Name Capture (`"First Last"`):** Prefer `GetUnitName(unit, false)` (fallback `UnitName(unit)`) so surnames aren't dropped; never split player names on whitespace or `-`.
- **No `CLEU` / No Deprecated APIs:** Never use `COMBAT_LOG_EVENT_UNFILTERED`, `LibStub`, `LibDBIcon`, `OptionsSliderTemplate`, `GetAddOnMetadata`, or bare `SendAddonMessage`.
- **Frame & Backdrop Rules:** Pass `"BackdropTemplate"` to `CreateFrame` whenever calling `SetBackdrop`. Always check `plate:IsForbidden()` on nameplates and clear badges on `NAME_PLATE_UNIT_REMOVED`.
- **12.0 Click & Menu Gotchas:**
  - `SecureActionButtonTemplate` must call `RegisterForClicks("AnyUp", "AnyDown")` because `ActionButtonUseKeyDown` defaults to `1` in 12.0; guard `SetAttribute` with `not InCombatLockdown()`.
  - `AddonCompartmentFrame:RegisterAddon` passes `(menuButton, addonData)` to `funcOnEnter` — pass the **1st** arg (`menuButton`) to `GameTooltip:SetOwner`.
  - Clearing scroll content in `UI_Main.lua` (`ClearRows`) must hide/clear both `content:GetChildren()` **and** `content:GetRegions()` or `FontString` headers/empty text remain stuck behind new rows.
  - Minimap icon: do not combine `TempPortraitAlphaMask` with `SetTexCoord(0.08, 0.92, ...)` (distorts proportion); center `18x18` icon at `(0, 1)` inside `MiniMap-TrackingBorder`.
- **OpenMap (`_G.OpenMapAPI`) Pin Positioning:**
  - WoW scales `SetPoint` offsets by the frame's own `SetScale`, so counter-scaled pins **must** divide offsets by `pinScale`: `SetPoint("CENTER", canvas, "TOPLEFT", (canvasW * mx) / pinScale, -(canvasH * my) / pinScale)` — otherwise pins drift instead of staying anchored when zooming.
  - On OpenMap's stitched canvas, projected `(mx, my)` coordinates legitimately fall outside `0..1` — do not clamp/reject them.
  - Set pin frame level to `max(2100, OM.ArtTopLevel() + 15)` and call `OM.RefreshMenuToggles()` when toggling `showWorldMapPins` from PVPAE settings.

---

## 6. Testing Flags & Open Issues
- **ACTIVE TESTING FLAG — Friendly-Player KOS Mode:** `Detector.lua` (`ScanUnit`) and `UI_Overlays.lua` (`UpdateNameplateBadge`, `RefreshTargetFrameEffect`) intentionally omit `info.isEnemy` so friendly players added to the KOS list trigger alerts, sounds, nameplate badges, and the TargetFrame skull crest during testing. (Lock-On, Pack Detection, and Blood Debt still track hostile players only.) Restore `info.isEnemy` when exiting test mode.
- **Open Sync Edge Case:** `Sync.lua` compares `ns.NormalizeName(sender) == ns.NormalizeName(partnerName)` directly without stripping a trailing `-Realm` suffix if `CHAT_MSG_ADDON` includes one on the 12.0 engine (tracked as item #1 from sync review, not yet implemented).
