# Changelog

## 0.5.4

* **GOG and Epic achievements:** Unlock popups are faster and more reliable now (while the game is running).

## 0.5.3

* **Duplicate games:** Games with the same name are now grouped into a single library entry. The game page shows how many versions are hidden.
* Added **Repair** options for GOG and Epic games.

## 0.5.2

* Fixed Random Game on Big Picture appearing on more places than intended. 

## 0.5.1

* **Pick Random Game:** Opens a random visible game from your library, including non-Steam games. On desktop, find it under **Games** below **View Games Library**. In Big Picture, it appears below **Play** in the game menu, or at the top when you are already on the game's page.
* **Game properties:** Big Picture now shows the plugin's tabs directly in **Properties**. Removed the separate **Phalk Non-Steam Library Properties** menu entry.
* **Linked games:** **Added to library** and **First played** now use the linked Steam AppID to display the game name, fixing empty date headings when Steam filters out the shortcut ID. Dates remain associated with the shortcut.

## 0.5.0

### Storage, Migration & Backend Architecture
* **Dedicated storage layer:** Reworked persistence to use separate paths under Millennium's plugin data directory for account data, credentials, documents, caches, music, tools, and temporary files, replacing Steam databases and scattered plugin files.
* **Safer storage & caches:** Added account-scoped validation, bounded frontend caches (with expiry, pruning, invalidation, and corruption recovery), and verified JSON writes to prevent failed saves from overwriting valid data.
* **Automatic upgrade & cleanup:** Existing installs now automatically migrate supported shortcut links, account sessions, and IGDB credentials into the new layout, record completion, and clean up verified legacy files and obsolete store data.
* **Centralized helpers & logging:** Consolidated path handling, owned-file cleanup, durable moves, subprocess capture/detaching, and cloud-save process handling. Diagnostics, Epic, GOG, and music now each write to a single size-limited file under `logs`, automatically trimming old entries and removing obsolete tool logs.
* **Managed game music:** Moved track indexing, tool settings, executables, and temporary downloads into managed storage. Startup recovers interrupted jobs and removes unreferenced audio, while replacing or removing a track preserves files shared with other games.

### Startup & Performance
* **Faster library restoration:** Prioritized library caches, store icons, and install status at startup. Epic and GOG now share a single shortcut scan for store identification and icon eligibility, updating new games in batches and retrying only missing entries once Steam is ready.
* **On-demand loading:** Deferred metadata, IGDB, and achievement caches until needed. Controller compatibility updates only for the selected game (reusing cached details), achievement updates focus on selected/running games, and new shortcuts are classified as they are added.
* **Live UI updates:** Library changes (such as downloads and install-state updates) now refresh automatically without needing to interact with the game list or switch window focus.

### Artwork & Metadata
* **Bulk Download art:** Added a **Download art** button below **Add all** in Epic and GOG settings to link eligible shortcuts and fill missing artwork across the store's library. Displays the current game, progress, and ETA; supports cancellation; and preserves status when reopening settings.
* **Better matching & fallbacks:** SteamGridDB can search by title without a Steam link, return a linkable Steam AppID, and proceed when Steam artwork is unavailable. IGDB-linked games can retry missing artwork, and logos remain visible with default placement when Steam layout data is missing.

### Achievements
* **Improved Epic & GOG backends:** Resolved store shortcuts using native identifiers, isolated account state, and added expiration to negative lookups so prior misses do not block future checks.
* **Reliable loading & switching:** Improved achievement loading and caching for Steam, Epic, and GOG, including refreshes for previously cached games. **Achievement source** now reflects the active source without a manual rescan, supports re-enabling after disabling, and clears cached progress/definitions when changing RetroAchievements credentials.
* **Manual achievements:** Moved **Enable manual achievements** into **Achievement source** for eligible games (including supported native Steam titles). It defaults to disabled, updates the **Manual Achievements** tab immediately, and removes manual progress from the game page when disabled.

### Game Pages, Links & Privacy
* **Settings layout:** Moved **Epic Games** and **GOG** directly below **External accounts**.
* **Updated links:** **Store Page** now opens the game's Epic or GOG listing even when linked to Steam. **Community Hub** and **Discussions** open the game's Phalk.net profile and forum for store shortcuts and unlinked games.
* **Link stability:** Store URLs are saved with shortcut links (existing shortcuts look up missing URLs when selected). The game page hides unavailable actions and recalculates the native link bar on game switch to prevent overlapping buttons.
* **Privacy sync:** **Mark as Private** / **Unmark as Private** now control **Appear invisible while playing this game** for non-Steam shortcuts, keeping the menu, **Privacy** page, and the red crossed-out eye icon beside the gear in sync.

### Game Time & Activity Feed
* **Local activity posts:** You can now add local entries directly to the game's activity log. They are stored locally and do not publish to Steam or friends.
* **New activity events:** Added **Added to library** and **First played** to Steam's activity feed for non-Steam games. Dates and visibility can be edited or hidden separately per account and game in **Game Time**.
* **Automatic date lookup:** Fetches acquisition dates from Epic's library or GOG's completed orders (skipping refunds and stopping at the matching purchase). Falls back to Steam's addition date or when the shortcut was first opened with the plugin; first-play dates use session history or the first observed launch.
* **Playtime editor:** **Game Time** displays current playtime values. Choose **Edit Play Times** to open the editor; it requires Python to be installed. **Save and restart Steam** safely closes Steam before writing to `localconfig.vdf` and reopens it afterward, leaving the file untouched if Steam fails to close.

## 0.4.0

- Epic Games and GOG downloads now show their percentage and real-time download speed directly in Steam's native interface, on desktop and in Big Picture.
- Improved download process management. Pausing, resuming and cancelling now handle the entire downloader process tree.
- Windows now automatically terminates managed downloader processes if the plugin's backend process exits unexpectedly, preventing orphaned workers.
- You can safely uninstall a paused installation or update. The downloader and its workers are stopped before any files are removed.
- Reduced diagnostic log storage by rotating large logs, removing old downloader logs and preventing duplicate update result messages.

## 0.3.10

- Fixed Epic and GOG installation progress not updating while staying on the game page. Steam now receives progress updates without requiring you to switch games.
- SteamGridDB requests no longer block other plugin operations while waiting for a response.
- Pending SteamGridDB requests are now cancelled when they time out or the plugin unloads.

## 0.3.9

- Automatic linking, artwork, achievements and controller lookups now focus on the open game (the background updates have been removed to avoid possible crashes and poor performance on larger libraries).
- SteamGridDB requests now run outside the plugin process to reduce the risk of crashes when a request fails.
- Linked games now use the Steam store logo position and size when available, including games with existing logos. Manual adjustments take priority.
- Logo placement now updates on the open game page as soon as the store details arrive.
- Automatic linking now recognizes more edition names.
- Automatic linking now recognizes titles with an acronym before the full name, such as **FTL: Faster Than Light**.
- SteamGridDB can now fill missing artwork for unlinked games with a year in the title when the name and release year match.
- After removing a link, switch to another game and return to retry immediately. **Don't link this game** stays enabled if you had it turned on.

## 0.3.8

- Fixed missing Epic and GOG icons. Steam now shows the store logo for shortcuts without a custom icon.

## 0.3.7

- Fixed **Add all** failing on the first Epic library import. The plugin now verifies and finishes installing Legendary before adding your games.

## 0.3.6

- Added **Privacy** to non-Steam game properties on desktop and in Big Picture. Hide or unhide a game in your library directly from its properties.
- Enable **Appear invisible while playing this game** and launch from the Steam library to appear offline to friends. The plugin waits two seconds after Steam confirms Invisible before launching the game and two seconds after the last protected game closes before restoring your status.
- Fixed automatic linking for games with sub names. SteamGridDB now searches for the full name.
- You can now import hidden GOG games and choose whether they appear in your Steam library or under **Hidden Games**. Enable **Import hidden GOG games** in GOG settings to use this option.

## 0.3.5

- Existing IGDB-linked games are checked once for a Steam link through Steam and SteamGridDB.
- SteamGridDB matches can link to Steam even when the Steam title differs from the shortcut title.
- Failed checks keep the existing IGDB link and metadata.

## 0.3.4

- Fixed some minor interface problems.
- Automatic linking now finds even more games (Yay!).
- Play Bar Status information (Last Played, Achievements, Install Size etc) now renders in a more uniform way, making it feel more like a native Steam game.
- When a friend is playing a Non-Steam game instead of the "N/A" empty icon, it'll now show the icon of the game he's playing! (The addon looks for it on Steam then SteamGridDB).
- SteamGridDB artwork searches choose the most recently released entry when exact game names are duplicated.

## 0.3.3

- Automatic linking now finds more games, even when Steam's search misses the full title or the shortcut uses a different kind of dash.
- SteamGridDB artwork searches now prioritize exact titles for shortcuts without a Steam link.
- IGDB backgrounds and wide covers now fill the space with a centered crop, removing the blurred edges.
- **Achievement source** now shows which files contain the local achievement list and your progress. Open text files in Notepad or locate binary files in File Explorer.
- Local achievements refresh when you close the game, so Steam shows the latest progress saved to disk.
- **Manual Achievements** can now find more Steam games for shortcuts that haven't been linked yet.
- Use **Download / Replace Music** to get a track for the first time or replace the current one.
- On desktop, the game page now updates installation progress, pause and resume controls, cloud status and uninstall progress while you stay on the page more consistently.
- GOG no longer downloads identical saves on launch just because their timestamps differ.
- Steam now shows **Out of Sync** when local saves are waiting to upload. Even quick transfers show progress through completion.


## 0.3.2

- Fixed GOG games that started uploading saves before the game closed when launched through a separate launcher.
- Steam now shows the last known cloud status when switching games, reducing layout shifts on Desktop.
- Upload progress is easier to see for small saves that sync quickly.

## 0.3.1

- Epic and GOG Cloud saves are now integrated into Steam's native interface.
- Fixed several bugs and improved stability.

## 0.3.0

- Added experimental Epic and GOG cloud saves, disabled by default for each game. Game Properties now shows local and cloud status and offers manual refresh, sync, upload, download, and access to the local save folder.
- Syncs saves around game sessions: downloads cloud saves when needed and uploads local changes after the game closes. Progress and results are shown, and a conflict does not block launching or closing the game.
- Added **Import Game [Phalk NSL]** under Steam's **Add Game** menu. It detects Epic or GOG installs from the selected executable; otherwise, players can choose an IGDB match or add a local game.
- Import searches show games only, ordered by popularity. Folder browsing is available when an existing Epic or GOG install needs to be selected manually.
- Added **Game launch parameters** for Epic and GOG games in Desktop and Big Picture.
- Added **[Phalk NSL]** to the Import Installed Game, Check for updates, Update, and Uninstall menu items.
- Added a shared notification popup for useful background activity, showing progress when available.
- Improved required install size display for Epic and GOG games. IGDB artwork searches now stop after five seconds, and IGDB community content stays within the library's main column.

## 0.2.6
- Emergency fix: restored Steam game linking search. This also restores automatic linking searches.
- Improved manual Steam linking search with broader title variants and a visible message when no results are found. Automatic match criteria are unchanged.

## 0.2.5
- Full Big Picture support: All plugin features are now accessible in Big Picture. Open plugin settings through **Nate's Plugins Hub** and choose **Phalk Non-Steam Library Properties** from a game's context menu to manage its settings and manual achievements.
- Shows the required disk space for uninstalled Epic Games and GOG titles with or without a Steam link. The plugin uses Legendary and gogdl instead of Steam depot data.
- Replaced the Big Picture submenu with a single **Phalk Non-Steam Library Properties** action directly below **Manage**.
- Moved **Sign out of Windows** to the Big Picture power menu, directly below **Exit Steam**.
- Restores cached Epic Games and GOG installation states at startup, then checks for changes every five minutes. Each Steam account has its own cache.
- Caches game names and updates installation states immediately after installs, imports and uninstalls. Keeps the last confirmed state if a refresh fails.
- Reuses recent automatic library checks across restarts to avoid repeating a full sync within five minutes.
- Checks shortcut icons once per account and shortcut, preserving custom icons and retrying failed checks.
- Shows installation and update feedback immediately and refreshes progress on the current game page without switching games.
- Blocks duplicate install and update requests while the backend is starting the operation. Restores the action button if the request fails.
- Restores missing GOG manifests from the installed build when importing or updating a game, and corrects imported game manifests so installed files are not downloaded again as a full game. Skips unnecessary downloads for current builds and keeps imported games playable if the build cannot be verified.
- Preserves the installed language during GOG updates and blocks updates when the manifest is missing or mismatched to avoid downloading the entire game again.
- Added a Big Picture properties window with the same game settings and manual achievements panels as the desktop. Settings and game properties stay expanded for controller navigation.
- Opens plugin settings through **Nate's Plugins Hub** in Big Picture. The **Back** button closes the game properties window.
- Moved music redownload and removal actions into game properties and cached playback preferences for faster startup.
- Reduced startup work by restoring cached installed states and game names immediately, then refreshing store state in the background. Reuses recent automatic library checks across plugin restarts.
- Unified Epic and GOG shortcut icon checks in a per-account cache, checking each shortcut once and retrying only failed checks.
- Serialized backend requests across plugin features and added a warning in game properties when the backend disconnects.

## 0.2.2
- Fixed the Friends Who Play link for non-Steam shortcuts. It now opens the Steam Community page for the linked game's AppID.
- Steam game searches and game details now use the Steam client's language.
- Achievement names and descriptions from local files, Steam, Epic Games and GOG now follow the Steam client's language, with English as a fallback when translations are unavailable.
- Separated achievement caches by language so switching languages loads the correct translations.

## 0.2.1
- Added Epic and GOG update detection during library refreshes, with version checks cached for 30 minutes. Available updates use Steam's native Update button and can also be started from the game's Manage menu.
- Added Pause and Resume for Epic and GOG downloads on Windows, suspending the downloader and its workers while Steam and the plugin remain running.
- Fixed GOG download percentages and supplied native download entries for progress display in Desktop and Big Picture.
- Fixed a crash when opening Steam Downloads caused by incomplete content-type progress data.
- Allowed uninstalling a game with an active or paused download: the downloader and its workers are stopped before its installation or partial download folder is removed.
- Fixed GOG reinstalls incorrectly reporting "Nothing to do" when a previous manifest remained after the game files were removed.
- Updated SteamGridDB requests to use the current artwork filters.
- Extended Clean Up to remove current and legacy install-size caches.
- Updated Epic and GOG shortcut icons and documented external tools, download controls, and update behavior in the README.

## 0.2.0
- Added optional GOG library integration with sync and Add all, install, launch, uninstall, and existing-install import. If automatic detection misses an existing install, users can select its folder from the game context menu.
- Added Steam install-size lookup and caching for linked non-Steam shortcuts so Steam can display the required space in its own game details.
- Added SteamGridDB artwork lookup by normalized, similar game name before IGDB, with a 95% match threshold and no API key required. Missing cover, hero, logo and wide-cover artwork can now be filled from Steam, SteamGridDB, then IGDB.

## 0.1.3
- Automatically fills missing artwork when a non-Steam shortcut is focused in Desktop or Big Picture mode.
- Uses Steam artwork first, then IGDB for available covers, backgrounds, logos and wide covers.
- Checks each field against Steam and the account's grid files before writing to preserve existing custom artwork.
- Restores default positioning for custom shortcut logos without a saved position, including PNG logos.
- Fits narrower IGDB screenshots into wide backgrounds with blurred sides.

## 0.1.2
- Imported Epic and GOG playtime when a shortcut is focused and updated Steam's library details immediately.
- Imported a newer last-played date from GOG sessions when the service provides it, without replacing a newer local Steam value.

## 0.1.1
- Added an opt-in Epic auto-add setting that runs the same library synchronization as Add all on plugin startup and every five minutes.
- Preserved custom Steam shortcut icons during Epic library synchronization, while applying the Epic icon to new shortcuts and shortcuts using the default icon.

## 0.1.0
- Added an optional Epic Games library module powered by Legendary, with Epic account credentials reused from achievement settings.
- Added Epic game import, install, launch, and uninstall through Steam, plus shortcut cleanup and existing-install import from game context menus.
- Added Epic game install-state reporting so Steam and GameMusic can distinguish installed games from uninstalled shortcuts.
- Added a default Epic install folder and a setting for the Legendary executable path.
- Added automatic background installation of yt-dlp on first startup; FFmpeg remains optional.

## 0.0.8

- Replaced local GOG database reads with the GOG gameplay API and added independent GOG sign-in in plugin settings.
- Added Steam achievement notifications for new local, GOG, Epic, and RetroAchievements unlocks while a shortcut game is running.
- Grouped plugin settings and game properties into collapsible sections, clarified account setup and cache cleanup, and added connection status indicators.
- Added RetroAchievements account progress as an achievement source after local, GOG, and Epic detection, with manual achievements kept as a separate fallback.

## 0.0.7

- Fixed the mojibake settings icon by using the native Millennium Settings icon.

## 0.0.6

- Fixed inconsistent controller widget visibility when switching between games.


## 0.0.5

- Synced friends' gameplay information for linked non-Steam games.
- Improved controller support metadata and its display in Steam's controller panel for non-Steam shortcuts.

## 0.0.4

- Added a playtime editor for non-Steam shortcuts, including total playtime, the last two weeks, and last played time.
- Added search to the Manual Achievements properties page.
- Updated the Steam library immediately when manual achievements are enabled, disabled, or changed.

## 0.0.3

- Added manual achievements from a local `achievements.json` for shortcuts and installed Steam games without official achievements.

## 0.0.2

- Opened news in Steam's native popup with YouTube embeds and source links.
- Added manual achievements for Steam games without official achievements, with automatic RetroAchievements matching by title.
- Added Remove Music to Big Picture and blocked automatic redownloads for removed tracks.
- Added an opt-in to download music for uninstalled Steam games.
