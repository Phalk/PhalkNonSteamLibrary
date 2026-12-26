# Phalk Non-Steam Library

Phalk Non-Steam Library is a **Millennium plugin** that adds achievement, playtime, metadata, community, and music features to non-Steam games in your Steam library. Most features work with little setup; some achievement sources and game links need to be configured.

Steam renders the library and activity views using the data the plugin provides. The plugin also adds settings and game-properties pages, plus a small submenu in the game's context menu. **It does not inject custom CSS into Steam.**

**EVERYTHING WORKS ON BOTH DESKTOP AND BIGPICTURE MODE!**

- **Achievements and playtime:** View progress from local files, GOG, Epic Games, and RetroAchievements. Steam notifications are available for new local, GOG, Epic, and RetroAchievements unlocks while their shortcut game is running.
- **Epic Games Library Management:** Install, uninstall and manage your Epic Games library straight from Steam.
- **Game details and links:** Link a shortcut to its Steam counterpart or import details and media from IGDB. Edit the link and game details in the game's properties. Per-game options can disable automatic linking and music playback.
- **Community content:** Browse community posts for Steam-linked games, or view IGDB screenshots, artwork, and trailers for games without a Steam link.
- **Game music:** Play saved music while browsing a game in Big Picture, with optional desktop playback in settings. Preview, replace, redownload, or remove a saved track from the game's properties. The game's context-menu submenu also includes **Redownload Music**.
- **Windows sign-out:** Choose **Sign out of Windows** from the **Phalk Non-Steam Library** submenu in a game's Big Picture context menu.

`This is a GOG game on Desktop Mode`
<img width="2204" height="1169" alt="image" src="https://github.com/user-attachments/assets/8cf963ab-1bc1-4c78-9156-1e7516d72162" />

`This is a manually added game on Desktop Mode`
<img width="2204" height="1218" alt="image" src="https://github.com/user-attachments/assets/63b860c7-1474-4659-81ff-c088af6bc4bd" />

`This is a game from Epic Games Store on Big Picture Mode`
<img width="2559" height="1439" alt="image" src="https://github.com/user-attachments/assets/672c9341-5ced-479d-b352-7413ba47888a" />



## How it works

- **GOG achievements:** Connect your GOG account directly in plugin settings. After signing in, paste the full return URL from your browser's address bar. Achievement definitions and unlock dates come from the GOG gameplay API.
- **Epic achievements:** Connect your Epic account in plugin settings by pasting the full authorization JSON or just its `authorizationCode` value.
- **Epic Games Library:** Uses the same login as the Epic Achievements and let you install your epic games using Steam through [Legendary](https://github.com/legendary-gl/legendary).
- **RetroAchievements:** Enter your RetroAchievements username and Web API key in the plugin settings. When local, GOG, and Epic progress is unavailable, the plugin can match the game to your RetroAchievements account and sync earned achievements.
- **Local achievements:** Reads supported achievement definitions and progress files from the game folder or known locations, including Goldberg, CODEX, RUNE, OnlineFix, EMPRESS, RLD!, CreamAPI, SmartSteamEmu, SKIDROW, TENOKE, 3DMGAME, and DODI. Detection depends on compatible files being present. Some unsupported layouts can be configured manually.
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
