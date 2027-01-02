# Phalk Non-Steam Library

Phalk Non-Steam Library is a [Millennium](https://docs.steambrew.app/users/getting-started/installation) plugin for Windows that gives non-Steam games the look and feel of native Steam games.

**The plugin provides the data. Steam renders the game page.** Steam uses its own library and activity views to display your artwork, playtime, achievements and game details. That keeps the layout and navigation consistent across your library, both on **desktop and in Big Picture**.

Open a game you've added by hand and the plugin looks for missing covers, backgrounds, logos and game details. You can see your playtime and achievements alongside screenshots, trailers and community posts where available.

The plugin reads achievement progress from local files, syncs progress from RetroAchievements and lets you manage your Epic Games and GOG libraries directly in Steam.

## Features

- **Track local achievements** using compatible progress files saved on your PC.
- **Sync RetroAchievements** progress for classic games in your Steam library.
- **Manage Epic Games and GOG libraries in Steam.** Import both collections, including games you haven't installed, and automatically add new purchases and freebies.
- **Install, launch, update and uninstall games** from either store. Set launch parameters and pause, resume or cancel downloads in Steam.
- **See live download progress and speed** in Steam's native interface, on desktop and in Big Picture.
- **View Epic Games and GOG achievements** alongside your other games in Steam.
- **Get Steam notifications** for new achievements from local files, RetroAchievements, Epic Games and GOG.
- **Track achievements by hand** when automatic tracking is unavailable.
- **Keep your playtime** from Epic and GOG or edit your hours and last played date for any shortcut (editing requires Python).
- **Import games from your PC** and fill in missing covers, backgrounds, logos and game details.
- **Edit game details** such as the title, description, developer, publisher and release date.
- **See who plays a linked game** and browse Steam news, community posts and controller support details.
- **Hide a game from your library** or **appear offline to friends** while playing it.
- **View screenshots, artwork and trailers** from IGDB for games without a Steam match.
- **Sync cloud saves** for supported Epic and GOG games with an experimental option you enable per game.
- **Play music as you browse** by choosing a track for each game.
- **Sign out of Windows** from the Big Picture power menu.

## Duplicate games

When a non-Steam game has the same name as another game in your library, only one version is shown. Capitalization, accents and punctuation are ignored.

* **Default version:** installed versions come first, then Manual, Steam, GOG and Epic.
* **Switching:** use **Manage** in the game's context menu. Your choice overrides the default order.
* **Other versions:** they are moved to Steam's **Hidden Games**, and the game page shows how many there are.

Games you hid yourself stay hidden. Different games that share a name, such as a remake and its original, are grouped too. Grouped versions remain hidden if you disable or remove the plugin, and can be restored from **Hidden Games**.

## Local achievements

For supported games, the plugin reads the achievement list and progress files on your PC. Steam shows which achievements you've unlocked and which ones are still pending on the game's page.

Launch the game through Steam and you can get a notification when you unlock an achievement. If you have progress in more than one place, open **Achievement source** in the game's properties to choose which one to show.

See the [full list of supported local files](#supported-local-achievement-files) below.

## RetroAchievements

Add a classic game to Steam and connect your RetroAchievements account. The plugin looks for a match by title and shows your earned achievements on the game's page. You can check what you have left to unlock before you start playing.

### Manual achievements

When automatic tracking is unavailable, open **Manual Achievements** in the game's properties. You can use a compatible local list or look for a match on Steam or RetroAchievements. Mark each achievement as earned and choose when you unlocked it.

## Game imports, artwork and community content

Open a non-Steam game in your library and the plugin will look for missing covers, backgrounds and logos. It keeps any artwork you've already chosen.

To add a game from your PC, select **Add a Game → Import Game** and pick the game's executable. The plugin looks for an existing Epic or GOG installation. For other games, you can choose a match from IGDB or add the game directly.

Link a shortcut to its Steam counterpart to see which friends play it, read news and browse community posts. Steam's controller panel can also show the game's controller support. For games without a Steam match, you can still see screenshots, artwork and trailers from IGDB when available.

Open **Game link** in the game's properties to change the match or edit the game's details. You can also turn off automatic linking for an individual game.

**A game added by hand on desktop**

<img width="100%" alt="Manually added game in the Steam desktop library" src="https://github.com/user-attachments/assets/63b860c7-1474-4659-81ff-c088af6bc4bd" />

## Privacy

On desktop, open **Properties → Privacy** for a non-Steam game. In Big Picture, open **Properties → Privacy**.

- **Hide this game in my library** moves the game to **View → Hidden Games**. Turn the setting off to show it again. Friends can still see when you play.
- **Appear invisible while playing this game** makes your entire Steam account appear offline to friends. This option is off by default. Turn it on for the games you want and launch them with **Play** in the Steam library.

The plugin waits two seconds after Steam confirms **Invisible** before launching the game. If Steam takes more than five seconds to confirm, the plugin cancels the launch and tells you why.

Two seconds after the last game using this option closes, the plugin restores your previous status. If you were already invisible or changed your status yourself, it respects your choice.

## Epic Games and GOG library management

Connect your Epic Games or GOG account and choose **Add all**. Steam gets a collection for each store, including games you haven't installed yet. Turn on **Auto-add new games** to have new purchases and freebies show up automatically.

In **GOG Library**, turn on **Import hidden GOG games** to include them in new imports. Leave **Keep them hidden in Steam** on to find them under **View → Hidden Games**, or turn it off to show them in your library.

You can import an existing installation and play without downloading the game again. If the plugin misses it, choose **Import Installed Game** from the game's menu and select its folder.

For a new installation, open the game's page in Steam to check the required disk space and start the download. Steam shows **Preparing to download...** while the downloader is getting ready, followed by the current percentage and download speed.

You can pause, resume or cancel downloads, check for updates and uninstall games from Steam. Paused downloads retain their percentage and hide the download speed. You can also uninstall a partially downloaded game while it is paused.

Use **Game launch parameters** in the game's properties to pass options to the game when it starts.

For supported games, the page also shows the hours you played and the achievements you earned before adding the game to Steam.

**A GOG game in Steam on desktop**

<img width="100%" alt="GOG game page in the Steam desktop library" src="https://github.com/user-attachments/assets/8cf963ab-1bc1-4c78-9156-1e7516d72162" />

## Big Picture and game music

In Big Picture, you can browse your collections, install games and manage them with a controller. You can choose a track to play when you open a game's page. To hear it on desktop too, enable desktop playback in the plugin settings.

**An Epic Games title in Big Picture**

<img width="100%" alt="Epic Games title in Steam Big Picture" src="https://github.com/user-attachments/assets/672c9341-5ced-479d-b352-7413ba47888a" />

## Installation

1. Install [Millennium for Steam](https://docs.steambrew.app/users/getting-started/installation) on Windows.
2. Download the latest [Phalk Non-Steam Library release](https://github.com/Phalk/PhalkNonSteamLibrary/releases/latest).
3. Close Steam and extract the release archive into `Steam\millennium\plugins\`. The default location is `C:\Program Files (x86)\Steam\millennium\plugins\`.
4. Open Steam, go to **Steam → Millennium → Plugins** and enable **Phalk Non-Steam Library**. Restart Steam.
5. Open a non-Steam game in your library to check its artwork and local achievements. To sync progress from an account, open the plugin settings. In Big Picture, you'll find them in **Nate's Plugins Hub**.

## Common questions

**Do I need to connect an account?**

Local achievements, artwork and game details work without connecting a store account. To sync your progress from a service, connect your account in the plugin settings.

- **GOG** — After signing in, copy the full URL from your browser and paste it into the plugin settings.
- **Epic Games** — Sign in and paste the full response or just the `authorizationCode` value.
- **RetroAchievements** — Enter your username and Web API key.

**Can I sync my saves?**

For supported Epic and GOG games, open the game's properties and turn on **Enable cloud saves for this game**. This experimental option is off by default. The plugin can download saves before you play and upload changes after you quit. You can also upload or download saves manually.

**Can I bring over hours I played before adding a shortcut?**

Yes. Open **Game Time** in the game's properties and select **Edit Play Times** to set your total time, time played in the last two weeks and last played date. This requires [Python](https://www.python.org/downloads/) with its launcher and `.pyw` file association. Saving closes Steam and opens it again.

**Can I resume a download after restarting Steam?**

Keep Steam and the plugin running while a download is paused. Restarting Steam clears the paused download.

## How it works

Millennium loads the plugin's Lua backend and Steam client integration. The backend reads local files, queries connected accounts and runs download tools. The client supplies the resulting data to Steam's library and activity views. Steam renders those views using the same components it uses for native games.

The plugin provides its own controls for tasks such as importing a game, choosing an achievement source and configuring cloud saves. You'll find them in the import dialog, game properties, menus and plugin settings.

### Supported local achievement files

The plugin pairs a list of achievement definitions with a progress file. It looks for `steam_settings/achievements.json` or `achievements.json` in the game folder, or reads definitions from `tenoke.ini`. It matches achievement IDs to show names, descriptions, unlock status and timestamps when available.

The table lists the progress paths the scanner checks. `<id>` is the game's AppID. For files stored outside the game folder, the scanner can find that ID in `steam_appid.txt` or supported configuration files.

| Layout | Progress file |
| --- | --- |
| Goldberg | `%APPDATA%/Goldberg SteamEmu Saves/<id>/achievements.json` |
| GSE Saves | `%APPDATA%/GSE Saves/<id>/achievements.json` |
| CODEX | `%PUBLIC%/Documents/Steam/CODEX/<id>/achievements.ini` or `%APPDATA%/Steam/CODEX/<id>/achievements.ini` |
| RUNE | `%PUBLIC%/Documents/Steam/RUNE/<id>/achievements.ini` |
| OnlineFix | `%PUBLIC%/Documents/OnlineFix/<id>/Achievements.ini` or `%PUBLIC%/Documents/OnlineFix/<id>/Stats/Achievements.ini` |
| EMPRESS | `%APPDATA%/EMPRESS/remote/<id>/achievements.json` or `%PUBLIC%/Documents/EMPRESS/<id>/remote/<id>/achievements.json` |
| RLD! | `%PROGRAMDATA%/RLD!/<id>/achievements.ini` or `%PROGRAMDATA%/Steam/RLD!/<id>/stats/achievements.ini` |
| DODI | `%PROGRAMDATA%/Steam/dodi/<id>/stats/achievements.ini` |
| CreamAPI | `%APPDATA%/CreamAPI/<id>/stats/CreamAPI.Achievements.cfg` |
| SmartSteamEmu | `%APPDATA%/SmartSteamEmu/<id>/User/Achievements.ini` |
| SKIDROW | `%USERPROFILE%/Documents/SKIDROW/<id>/SteamEmu/UserStats/achiev.ini` or `%LOCALAPPDATA%/SKIDROW/<id>/SteamEmu/UserStats/achiev.ini` |
| Player | `%PROGRAMDATA%/Steam/Player/<id>/stats/achievements.ini` or `%USERPROFILE%/Documents/Player/<id>/SteamEmu/UserStats/achiev.ini` |
| .1911 | `%APPDATA%/.1911/<id>/achievement` |
| TENOKE | `SteamData/user_stats.ini` relative to the folder containing `tenoke.ini` |
| 3DMGAME | `stats/achievements.ini` under a 3DMGAME folder |
| Profile | `stats/achievements.bin` under a profile folder |
| Game folder | `achievement_progress.json`, `achievements_progress.json` or a separate progress file named `achievements.json` |

The scanner needs readable files and a consistent match between definitions and progress. For custom file locations, set `DefinitionsFile` and `StateFile` under `Games` → `steamshortcut_<id>` in `%APPDATA%/PhalkProfilesStandalone/local-achievements.json`. Here `<id>` is the Steam shortcut ID.

### Achievement sources and notifications

For non-Steam shortcuts, automatic detection checks local progress first, then GOG, Epic Games and RetroAchievements. Open **Achievement source → Rescan Achievement Sources** to look for other available sources. Steam account and shortcut IDs determine which saved preference the plugin uses. For local achievements, the panel shows the definition and progress files and lets you open them. You can also disable achievements for individual games.

- **GOG** uses the GOG gameplay API for achievement definitions and unlock dates.
- **Epic Games** retrieves achievement data from Epic's services using the connected account.
- **RetroAchievements** uses your username and Web API key. The plugin matches the title against your played games or a console catalog when it can identify the system. It imports earned achievements from a unique match.
- **Manual Achievements** stores your choices and unlock times locally. When automatic progress is unavailable, the plugin can use a local definition file, a linked Steam game's achievement list or a RetroAchievements match. You can search by name or description. This also works for installed Steam games without official achievements when a compatible list is available.

While a shortcut is running, the plugin checks for new unlocks and uses Steam's notification service to display them. Online sources update periodically, so a notification can arrive after the unlock. In **Achievement notifications**, you can turn off popups or use **Test popup** to preview one.

### Playtime

Opening an Epic or GOG game page triggers a playtime check. The plugin reads Epic's playtime totals or GOG session data and keeps the higher of the store total and the time already recorded in Steam. It also imports a more recent last played date. Manual changes to total time, recent time and last played date are made in a separate editor window, which closes Steam, saves them to the account's `localconfig.vdf` (keeping a `.phalk-backup` copy) and restarts Steam. The changes remain if you uninstall the plugin.

### Game matching, artwork and community content

**Import Game** checks the selected executable against Epic and GOG installation records. If neither store recognizes it, the plugin searches IGDB by game name and lets you choose a result or add a local shortcut.

For existing shortcuts, the plugin can link a Steam AppID automatically. In **Game link**, search Steam or IGDB, or enter a Steam AppID or store URL. You can override the name, description, developers, publishers and release date, or remove the link and overrides. Automatic Steam linking can be disabled globally or per game.

For linked games, the plugin uses the Steam AppID to retrieve store details, friends' activity, controller support and community posts. News opens in Steam's news viewer with source links and embedded YouTube videos where available. IGDB supplies game details, screenshots, artwork and trailers for games without a Steam match.

When you open a game, the plugin checks each artwork slot for an existing image. It looks for missing covers, wide covers, backgrounds and logos on Steam, then SteamGridDB, then IGDB. SteamGridDB searches by title, including for games without a Steam AppID. The plugin prefers a unique exact title and otherwise requires a single match with at least 95% similarity. IGDB images are center-cropped to fit the artwork slot.

### Epic Games and GOG libraries

**Add all** creates Steam shortcuts and groups them into store collections. **Auto-add new games** checks for changes at startup and every five minutes. The plugin caches installation status per Steam account and compares installed versions against store versions during library refreshes. Version checks are cached for 30 minutes. You start updates manually. The plugin records update requests and results in the PhalkLibrary diagnostic log.

Each store has its own default installation folder and **Refresh library** button. **Remove all** removes that store's shortcuts from Steam and keeps the installed game files. For an imported GOG installation, **Uninstall** removes the registration and keeps the files on disk.

Steam displays installation progress and required disk space using data from the corresponding store. When a shortcut has no custom icon, the plugin shows the store logo in the library without changing the saved shortcut. Launch parameters are passed to the game through the store's launch tools.

The plugin can download the Windows tools it needs or use configured executable paths.

- [Legendary](https://github.com/legendary-gl/legendary) handles Epic Games installations, updates, launches and removals.
- [heroic-gogdl](https://github.com/Heroic-Games-Launcher/heroic-gogdl) handles GOG downloads and launches. [Comet](https://github.com/imLinguin/comet) provides GOG Galaxy services.

Installation and update progress comes directly from the downloader. Download speed reflects the reported network transfer rate rather than decompression or disk activity. Steam formats the speed using its own download unit preferences.

Download operations use Windows Job Objects to manage the downloader and its worker processes together. Pausing suspends those processes, resuming lets them continue, and cancelling terminates the process tree. Windows also terminates managed workers if the backend process exits unexpectedly.

Keep Steam and the plugin running while the download is paused.

### Cloud saves

For supported Epic and GOG games, the experimental cloud save option checks local and remote saves before launch. It can download newer saves before you play and upload changes after the game closes. A conflict leaves the game free to launch or close.

Steam displays sync status on the game page. In **Cloud Saves**, you can refresh the local and cloud file counts, open the local save folder, run **Sync now** or choose an upload or download. The plugin backs up local saves before replacing them with cloud copies.

### Music and Big Picture

The plugin uses [yt-dlp](https://github.com/yt-dlp/yt-dlp) to save audio from a YouTube link or search. Optional FFmpeg processing trims leading silence and normalizes volume. Game properties let you preview, replace or remove a track and disable playback for that game.

Music settings let you control playback in Big Picture, on desktop and while Steam is in the background. You can also allow music downloads for uninstalled Steam games and choose or update the yt-dlp and FFmpeg executables.

Big Picture exposes plugin settings through **Nate's Plugins Hub** and per-game controls through **Properties**. The **Sign out of Windows** power menu action runs `shutdown.exe /l` to end the current Windows session.

### Maintenance

**Maintenance → Clean Up** clears cached library data, including achievement results, artwork lookups, icons, controller details and playtime data. The plugin rebuilds the cache as you browse and keeps your settings, connected accounts and game links.

Diagnostic logs rotate at 5 MiB, retaining up to two previous copies. Update results are logged once per operation. At startup, the plugin also removes recognized Epic and GOG tool logs older than seven days, skipping files that are still in use.

## Acknowledgements

Special thanks to [gunCannoli](https://github.com/gunCannoli), creator of [Steam Cartridges](https://github.com/gunCannoli/steam-cartridges), which was a major source of inspiration for Phalk Non-Steam Library. This plugin began as an effort to make adding non-Steam games to the library more automated and require as little manual setup as possible. Give Steam Cartridges a try.
