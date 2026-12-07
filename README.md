# AIDock

A macOS Dock companion that turns groups of apps and live widgets into Dock icons with hover panels.

- **Groups:** put apps and widgets into groups. Hover over AIDock's Dock icon to see them in a panel with tabs; click a tile to open the app.
- **Separate Dock icons per group:** any group can get its own Dock icon (symbol, app grid, emoji/text or a live widget) with its own panel.
- **Widgets:** clock with world clocks, weather (Open-Meteo), system (CPU, memory, battery, disk), market (crypto via CoinGecko, stocks/FX via Yahoo Finance), calendar and reminders. A live widget icon rotates through the group's widgets.
- **Tile details:** the active tab for Safari, Firefox and Chromium browsers, the latest message for Messages and WhatsApp, and Dock badges for every app.
- **Claude usage strip:** optionally draws your claude.ai usage as a strip around Claude's own Dock icon.
- **Themes:** 12 panel themes with an adjustable glass effect, three layouts (grid, list, large).
- English and Turkish interface (follows the system language).

## Requirements

- macOS 14 or later
- Swift 6 toolchain. Xcode is not required; the Command Line Tools are enough (`xcode-select --install`).

## Build and run

```bash
scripts/build-app.sh
```

```bash
open build/AIDock.app
```

The script builds a release binary, renders the app icon, copies the translations, packages `build/AIDock.app` and signs it. Use `scripts/build-app.sh debug` for a debug build.

### Signing

- If your login keychain has a code-signing certificate named **AIDock Local Signing**, the script uses it; otherwise it signs ad-hoc. Hardened Runtime is on.
- Another identity: `CODESIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh`
- The Accessibility permission is tied to the code signature. With ad-hoc signing every rebuild resets it; a fixed certificate (a self-signed one from Keychain Access → Certificate Assistant is fine) keeps it.
- The app is not notarized. Build it yourself, or allow it under System Settings → Privacy & Security.

## Tests

```bash
scripts/test.sh
```

Plain `swift test` only works with Xcode installed. With the Command Line Tools the Swift Testing macro plugin is not on the default search path, so the script passes it explicitly.

## Permissions

| Permission | Used for | Without it |
| --- | --- | --- |
| Accessibility | Reading the position of Dock icons (hover panels, usage strip), Dock badges | Panels open on click instead of hover; no badges |
| Automation | Active tab of Safari / Chromium browsers | No tab detail on browser tiles |
| Full Disk Access | Latest message (Messages, WhatsApp), Firefox's active tab | Tiles show a "Full Disk Access required" note |
| Calendars, Reminders | Calendar widget | Widget shows a permission note |

All permissions are optional; each is requested only when the feature is used.

## Network and privacy

- Weather (Open-Meteo) and market (CoinGecko, Yahoo Finance) are fetched only while those widgets are used.
- claude.ai is contacted only while **Claude usage strip** is on, at most every 3 minutes. You sign in on claude.ai's own page inside AIDock; the session lives in an app-private web data store. AIDock never sees your password.
- No analytics, no other network traffic.

## Usage

- Hover over AIDock's Dock icon for 200 ms to open the panel; it closes 300 ms after the pointer leaves the icon and the panel. Click the icon to pin the panel; Esc, a second click or switching apps closes it.
- Click a tile to open or focus the app. Right-click for Open, Show in Finder, Quit, Remove from Group.
- Drag apps onto the panel or onto a Dock icon to add them to a group; drag tiles to reorder.
- **⋯** menu in the panel: add apps, rename, layout, appearance, new group, add the group to the Dock as its own icon, delete.
- Settings: the gear in the panel or ⌘,. Pages: **Dock** (groups, icons, contents, appearance), **Data sources** (city, world clocks, symbols), **General** (hover delays, open on hover or click, launch at login, Claude usage strip).

## How Dock icons work

A group's Dock icon is a small helper app generated under `~/Library/Application Support/AIDock/Tiles/`. It shows the icon and forwards clicks and drops to AIDock; panels, hover and permissions stay in the main app.

Adding, removing or reordering icons edits the `persistent-apps` list in the `com.apple.dock` preferences and restarts the Dock. Right before writing, the preferences are re-read; if the app list changed in the meantime the edit is cancelled. A backup is written first:

- `~/Library/Application Support/AIDock/dock-backup.plist` (latest) and `dock-backup.1.plist` (previous)

To restore:

```bash
defaults import com.apple.dock ~/Library/Application\ Support/AIDock/dock-backup.plist && killall Dock
```

## Localization

UI text goes through `L("English text")` (`Sources/AIDockCore/Localization.swift`); the English text is the key. Translations live in `Support/Localization/<lang>.lproj/Localizable.strings` and are copied into the app by the build script.

To add a language, add `<lang>.lproj/Localizable.strings` and `InfoPlist.strings`, list the language under `CFBundleLocalizations` in `Support/Info.plist`, then run:

```bash
scripts/check-l10n.py
```

It reports missing or unused keys and format specifier mismatches. Check a single string with `AIDock --localize "Settings" -AppleLanguages '(tr)'`.

## Project layout

| Path | Contents |
| --- | --- |
| `Sources/AIDockCore` | UI-independent logic: groups, Dock tiles, themes, hover state machine, panel geometry, Dock list editing, usage parsing, localization |
| `Sources/AIDock` | The app: AppKit + SwiftUI, Dock observer (Accessibility), panels, settings, widgets, helper tiles |
| `Tests/AIDockCoreTests` | Swift Testing tests for the core |
| `Support` | `Info.plist`, entitlements, translations |
| `scripts` | Build, test and localization check scripts |
| `NOTES.md` | Development log: experiments, decisions and what was verified |

## Debugging

- `AIDOCK_DEBUG_LOG=<file>`: logs state transitions and geometry; also writes snapshots of real panel/settings windows next to the log, and the sanitized claude.ai request observations to `observations.json`.
  `open --env AIDOCK_DEBUG_LOG=/tmp/aidock.log build/AIDock.app`
- `AIDock --render-panel <file.png>`: renders the panel with sample data.
- `AIDock --render-settings <file.png> full [general]`: renders the Settings window.
- `AIDock --render-tile <file.png> <fraction>`, `--render-ring <file.png> <fraction>`, `--render-stack <dir>`, `--render-icon <dir>`: icon renders.
- `AIDock --settings [--settings-page dock|data|general]`: opens Settings at launch.

## Status

Personal project, used daily on one Mac. Not verified: Dock on the right, auto-hide edge cases, multiple displays. See `NOTES.md`.
