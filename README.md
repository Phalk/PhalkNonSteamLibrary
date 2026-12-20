# Phalk Non-Steam Library

Phalk Non-Steam Library is a **Millennium plugin** that adds achievement, playtime, metadata, community, and music features to non-Steam games in your Steam library. Most features work with little setup; some achievement sources and game links need to be configured.

Steam renders the library and activity views using the data the plugin provides. The plugin also adds settings and game-properties pages, plus a small submenu in the game's context menu. **It does not inject custom CSS into Steam.**

- **Achievements and playtime:** View progress from local files, GOG, Epic Games, and RetroAchievements. Steam can show a notification when a local achievement unlocks while its game is running.
- **Game details and links:** Link a shortcut to its Steam counterpart or import details and media from IGDB. Edit the link and game details in the game's properties. Per-game options can disable automatic linking and music playback.
- **Community content:** Browse community posts for Steam-linked games, or view IGDB screenshots, artwork, and trailers for games without a Steam link.
- **Game music:** Play saved music while browsing a game in Big Picture, with optional desktop playback in settings. Preview, replace, redownload, or remove a saved track from the game's properties. The game's context-menu submenu also includes **Redownload Music**.
- **Windows sign-out:** Choose **Sign out of Windows** from the **Phalk Non-Steam Library** submenu in a game's Big Picture context menu.

<img width="2204" height="1169" alt="image" src="https://github.com/user-attachments/assets/8cf963ab-1bc1-4c78-9156-1e7516d72162" />

<img width="2204" height="1218" alt="image" src="https://github.com/user-attachments/assets/63b860c7-1474-4659-81ff-c088af6bc4bd" />



## How it works

- **GOG achievements:** Reads the installed GOG Galaxy client's local database. GOG Galaxy must be installed and signed in, and the database must contain exactly one user so progress can be attributed safely. The plugin also detects GOG achievements for games launched through Heroic Games Launcher.
- **Epic achievements:** Connect your Epic account in the plugin settings with a one-time authorization code. Epic is checked when local and GOG achievements are unavailable. The plugin identifies the Epic game from the shortcut's launch URI or from a unique title and path in local Epic Launcher or Heroic install metadata.
- **RetroAchievements:** Enter your RetroAchievements username and Web API key in the plugin settings.
- **Local achievements:** Reads supported achievement definitions and progress files from the game folder or known locations, including Goldberg, CODEX, RUNE, OnlineFix, EMPRESS, RLD!, CreamAPI, SmartSteamEmu, SKIDROW, TENOKE, 3DMGAME, and DODI. Detection depends on compatible files being present. Some unsupported layouts can be configured manually. Steam notifications are available for newly unlocked local achievements while the game is running.
- **Manual achievements:** If no local, GOG, Epic, or RetroAchievements set is available, opt in from the game's **Manual Achievements** properties page to use a linked Steam game's cached achievement list. Set each achievement as locked or unlocked and choose its unlock time.
- **Game music:** The plugin uses yt-dlp to download audio from a YouTube link or search and saves the track for later playback. If FFmpeg is available, it can trim silence and normalize the audio.

## Installation

1. Download and install [Millennium](https://docs.steambrew.app/users/getting-started/installation) for Steam.
2. Download the latest Phalk Non-Steam Library release from the **Releases** section of this GitHub repository.
3. Close Steam and extract the release archive into `Steam\millennium\plugins\` (usually `C:\Program Files (x86)\Steam\millennium\plugins\` on Windows).
4. Open Steam and go to **Steam → Millennium → Plugins**. Enable **Phalk Non-Steam Library**, then restart Steam.

## Acknowledgements

Special thanks to [gunCannoli](https://github.com/gunCannoli), creator of [Steam Cartridges](https://github.com/gunCannoli/steam-cartridges), which was a major source of inspiration for Phalk Non-Steam Library. This plugin began as an effort to make adding non-Steam games to the library more automated and require as little manual setup as possible.

If you want more control over your library customization, give Steam Cartridges a try.
