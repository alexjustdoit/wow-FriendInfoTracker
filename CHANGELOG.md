# Changelog

All notable changes to FriendInfoTracker. Releases are on the
[GitHub releases page](https://github.com/alexjustdoit/wow-FriendInfoTracker/releases).

## [Unreleased]

### Added
- A small faction icon (Alliance/Horde) next to each character name.
- Settings option "Hide other faction's characters" hides friends' characters on the opposing faction from the list (#4).
- `/fit bnet` prints the raw name, realm and region the friend list reports for each online WoW friend.

### Changed
- The copy button now copies just the character name, without the realm (#2).
- Only characters you logged in with are listed under "Your characters"; characters attributed to your own account by someone else's friend list are no longer shown there (#1, #3).

### Fixed
- On WoW: Forever, your characters are saved with their full name (first name and surname) instead of just the first name. Existing records move to the full name automatically on login, keeping their professions and recipes.
- Friends who once ran the addon but stopped (or whose addon has been silent for 2+ days) are tracked from the friend list again; before, their level and location stayed frozen at the last addon report.
- A friend whose addon went silent stayed frozen anyway on WoW: Forever. The friend list reports only the first name, so its capture was filed as a separate record, and duplicate cleanup then removed it in favor of the stale addon record. Friend-list captures now update the record already stored for that character (matched by GUID), keeping the full name.
- Safeguards against characters showing up under the wrong friend: a relayed friend-list guess can no longer move a character to a different owner, a friend-list capture no longer takes a character from an owner whose addon reported it, and a GUID filed under two owners (or matching one of your own characters) is reduced to one record.
- Character names longer than the column were clipped to the first word. The Character column is wider and grows with the window.
- Duplicate cleanup could keep the older of two same-GUID records depending on iteration order.
- Duplicate entries for one character (e.g. an addon-reported record plus a stale friend-list copy under a different name) are no longer accepted, and existing ones are removed automatically (#1).
- Records with a missing or malformed owner BattleTag are rejected and purged, which stops unrelated characters from appearing in the wrong group (#3).
- `/fit dump` also prints race, faction and GUID.

## [0.7.3] - 2026-11-06

### Added
- A copy button next to each character name opens a popup with the full `Name-Realm` pre-selected for Ctrl+C, for pasting into the mail "To:" field (#2).

## [0.7.2] - 2026-11-06

### Added
- The main window can be resized by dragging the bottom-right corner; the size is remembered.
- `/fit status` now shows, per friend, when their addon was last heard from and when it last sent data.
- `/fit dump <name>` prints the stored records for a character (id, owner, sources) to help debug duplicates.

### Changed
- Changes are pushed to friends after 5 seconds instead of 30, and pending changes are sent on logout and `/reload`.

### Fixed
- Characters belonging to friends-of-friends (relayed through your friends) no longer appear; only your own and your Battle.net friends' characters are listed.
- Characters sent without an owner BattleTag (shown under "?") are no longer accepted or sent. The addon now stamps your characters with your BattleTag as soon as Battle.net connects.

## [0.7.1] - 2026-11-05

### Changed
- Real names are now entered manually in Settings (a text box under each friend) instead of read from Battle.net, which returned unreadable ids. Names are stored locally only.
- Tooltip no longer shows the realm line.

### Fixed
- Release packaging workflow (the v0.7.0 tag was never published).

## [0.7.0] - 2026-11-05

### Added
- Friends' Battle.net real names are shown next to their BattleTag (Real ID friends only). They are stored locally and never synced.
- MIT license and automated packaging for CurseForge releases.

### Changed
- Tooltip order is now Class, Level, Location.

## [0.6.0] - 2026-11-05

### Added
- Hover tooltip shows the character's class (class-colored) between Level and Location.

## [0.5.0] - 2026-10-15

### Added
- Recipe capture and a recipe fold-out panel with collapsible professions, search, and finer scrolling.
- Column-based UI.
- Per-friend hiding with a collapsible Hidden section, managed from a Settings panel.
- Command reference in the README.

### Changed
- Renamed the addon to FriendInfoTracker and added an icon.

## [0.1.0] - 2026-10-14

### Added
- Addon-only v1: Battle.net peer sync, passive capture of friends who don't run the addon, and a minimap button.
- Manual install and testing instructions in the README.
- Level, profession, and location capture with an in-game UI.

### Changed
- TOC interface version updated to 16001 to match the live client.
