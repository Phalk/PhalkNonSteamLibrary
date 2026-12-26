# Changelog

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
