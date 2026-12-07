# NOTES

Experiment results and deviations from the spec, by date.

## 2026-11-15 — Phase 1

### Decisions (approved)

- Dock approach A: own Dock icon + hover panel; fall back to B if permission is missing.
- Apps in the panel: Claude, ChatGPT, Gemini. Usage limit: Claude and ChatGPT.
- Data: fake data in Phases 1-2 (`FakeUsageProvider`). The sign-in method decision was deferred to Phase 3.
- Build: Swift Package + `scripts/build-app.sh` instead of an Xcode project. Reason: no Xcode on the dev machine, only Command Line Tools (Swift 6.4.2).
- Signing: ad-hoc + Hardened Runtime. No code signing identity on the machine.

### Environment observations

- macOS 27.2.1, Apple silicon.
- Installed: Claude (`com.anthropic.claudefordesktop`), Gemini (`com.google.GeminiMacOS`). ChatGPT (`com.openai.chat`) not installed; Settings shows "Not installed". Phase 2 must decide what the tile does in this case.
- Dock on the left edge, auto-hide off. This is the first orientation to test in the Phase 2 layout.

### Experiment: Swift Testing with Command Line Tools

- `swift test` failed with: `plugin for module 'TestingMacros' not found`.
- The plugin exists but is not on the search path: `/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib`.
- Fix: `swift test -Xswiftc -plugin-path -Xswiftc <that folder>`. `scripts/test.sh` adds this only when Command Line Tools is active.

### Experiment: drawing the Dock icon live

- Method: a SwiftUI view is converted to `NSImage` with `ImageRenderer`, placed as an `NSImageView` in `NSApp.dockTile.contentView`, and `dockTile.display()` is called on every change.
- Setting `NSHostingView` directly as `contentView` was not tried; the bitmap path was chosen because it leaves no ambiguity in the Dock's offscreen drawing.
- The rendering itself was written to a file with `--render-tile` and checked visually (62%, 85%, 100% usage: green, yellow, red).
- Not verified: that the icon actually looks like this in the Dock. No screen capture permission, so it could not be checked automatically; verified manually in the demo step.
- Idle CPU while running: measured 0.2% (target < 1%).

### Deviations from the spec

- Swift Package instead of the "Xcode project" in the deliverables list (see above).
- Writing the last successful `UsageSnapshot` to disk was left for Phase 3: meaningless with fake data.
- The app list in Settings is read-only; editing comes with the panel in Phase 2.
- Clicking the Dock icon opens Settings for now; in Phase 2 it will pin the panel (F8).

### Open questions for Phase 2

- Does global mouse monitoring require an extra permission? (to be verified by experiment)
- Is `AXPosition` correct at edge cases; can the item frame be read with auto-hide?
- Does the Accessibility permission reset on every ad-hoc signed build? If so, a fixed self-signed certificate is needed.

## 2026-11-15 — Phase 2

### Decisions

- When ChatGPT is not installed, its tile is dimmed with "Not installed" and is not clickable. (Open question; chosen as the default. Alternative: open chatgpt.com.)
- Clicking the Dock icon pins the panel, a second click closes it (F8 moved forward). Reason: it is the only way to open the panel without Accessibility permission.
- A pinned panel closes on Esc, when an app is chosen, and when switching to another app.

### Experiment: Dock Accessibility tree

- From an unpermitted process, `AXUIElementCopyAttributeValue(dock, AXChildren)` → error `-25211` (API disabled). Nothing can be read from the Dock tree without permission.
- Result: item matching (`AXURL`, else `AXTitle`), `AXPosition` / `AXSize` accuracy, and auto-hide behavior can only be verified after the app is granted permission. **Not verified yet.**
- Environment: Dock on the left, 52 pt wide, `tilesize` 32, **magnification on**. Because the icon moves with the mouse under magnification, the frame is re-read every 0.2 s while the mouse is within 120 pt of the icon.

### Experiment: panel window

- `isFloatingPanel = true` pulls the window level to `.floating` (3). The level must be set **after** it; in the first attempt the panel stayed at level 3, after the fix it measured 21 (Dock 20) (verified with `CGWindowListCopyWindowInfo`).
- Pin on click, close on second click, and reopen were verified via the log (reopen event sent with `open`).
- The real window's content was captured to PNG and checked visually: three tiles, usage bars, reset times, running indicator.
- Idle CPU (panel pinned): 0.1%.

### Experiment: Command Line Tools and SwiftUI macros

- In this SDK `@State` is a macro; the `SwiftUIMacros` plugin is missing from Command Line Tools (`plugin for module 'SwiftUIMacros' not found`).
- Fix: the app target does not use `@State`; view state lives in an `@Observable` model. `@AppStorage` works fine.

### Not verified (needs a manual demo)

- Opening and closing on hover: needs Accessibility permission and real mouse movement.
- Whether global mouse monitoring needs an extra permission: the mouse did not move during the experiment, no event reached the log. If running with `AIDOCK_DEBUG_LOG` and moving the mouse shows a "global mouse event received" line, no extra permission is needed.
- Clicking a tile opens or activates the app; closing with Esc.
- With ad-hoc signing every build produces a new signature; the Accessibility permission is expected to be requested again on every build. The permanent fix is a fixed signing identity.

### Debugging

```bash
open --env AIDOCK_DEBUG_LOG=/tmp/aidock.log build/AIDock.app
```

The log records permission state, icon frame, state transitions and panel geometry; every time the panel opens, `<log>.panel.png` is produced.

### Gate 2 — passed (2026-11-15)

Manual demo done and confirmed working: hover open and close with Accessibility permission, moving from icon to panel, opening an app from a tile, pin on click, and Esc. Environment: Dock on the left, magnification on, single display.

Not covered by this demo (to be tried manually in the Phase 4 acceptance list): Dock at the bottom and right, auto-hide, two displays, recovery after `killall Dock`. That global mouse monitoring needs no extra permission was not confirmed directly via the log; since hover works, events do arrive when Accessibility permission is granted.

## 2026-11-15 — Phase 3 (in progress)

### Decisions (approved)

- Data source: in-app sign-in (`WKWebView`, app-specific `WKWebsiteDataStore`). First provider: Claude.

### Experiment: global mouse monitoring permission

- `NSEvent.addGlobalMonitorForEvents(.mouseMoved)` delivers events even **without** Accessibility permission (log: "global mouse event received (accessibility permission: false)"). No extra permission needed; permission is only required to read Dock item frames.

### Experiment: in-app sign-in

- The claude.ai sign-in page loads inside `WKWebView` (initial requests 200).
- The first sign-in attempt could not be completed; cause unknown. Two additions were made for likely causes:
  - The sign-in link in the email opens in the default browser and does not affect the embedded session → a "paste link" field was added to the window.
  - Sign-in flows that open a new window (third-party sign-in) were loading into the same view and lost their link to the opener → a real child window is now opened.
- The browser user agent is not spoofed; if a provider rejects the embedded view, that method cannot be used.

### Paused (2026-11-15)

Phase 3 was put on hold here. Status:

- Even with the paste field and popup support, sign-in in the embedded window could not be completed. **Cause unknown**; open question: at which step it gets stuck.
- No usage request was ever observed; `ProviderNotes.md` and the Claude adapter were **not written**. Panel and Dock icon still show fake data.
- Ready: sign-in window (`ClaudeWebSession`), request observer, sanitizer (`RequestObservation`) and their tests.

First task when resuming: find out exactly where sign-in gets stuck (what is on screen). If sign-in is not possible in an embedded view, options: skip Phase 3 and finish Phase 4 with fake data, or reconsider the spec's "optional" Claude Code sign-in path (it touches another tool's credentials).

## 2026-11-16 — Categories and widgets

### Decisions (approved)

- A separate Dock icon per category: 9 bundles from the same binary (`AIDockCategory` Info.plist key). The `ai` bundle keeps the name `com.local.aidock` / `AIDock.app`.
- Messages: unread count from the Dock badge for all apps; last message for iMessage and WhatsApp from the local database (Full Disk Access).
- Widgets: System, Calendar + Reminders, Clock + Weather (Open-Meteo), Crypto/Stocks (CoinGecko + Yahoo).

### Observations

- Apps are scanned in `/Applications`, `~/Applications` (including Chrome/Safari web apps), `/System/Applications`. Classification: user assignment → known ID → name keyword → `LSApplicationCategoryType` → Utilities.
- Safari/Chrome web apps do not declare an LS category → they fall into Utilities; right-click the tile → Change Category.
- `ImageRenderer` does not draw ScrollView content or buttons; `--render-panel` looks empty for a category with 20+ apps. The real window (`AIDOCK_DEBUG_LOG` panel PNG) is correct.
- Widget data verified live: weather, 6 market symbols, CPU/memory/battery/disk.

### Not verified

- WhatsApp schema: could not be read on the dev machine without permission; the query was written with commonly known columns (`ZWAMESSAGE`, `ZWACHATSESSION`). If it does not match, no detail is shown.
- iMessage text decoder (typedstream) was tested with synthetic data; not tried on a real database.
- Browser tab (AppleScript): not tried automatically because it would open an Automation permission prompt.
- Dock badge (`AXStatusLabel`): every bundle needs its own Accessibility permission.
- AI usage data still fake (Phase 3 on hold).

## 2026-11-16 — Back to a single app

Requirement changed: 9 separate bundles felt like separate apps; a single app is wanted.

### Decisions (approved)

- One icon in the Dock; groups are tabs in the panel.
- Empty start: the user creates groups in Settings. Automatic classification is only a suggestion/filter.
- Widgets are chosen one by one and added to any group.
- The 8 category bundles were removed from the Dock and deleted. A Dock prefs backup was taken.

### Implementation

- Model: `DockGroup` (name, SF Symbol, `[GroupItem]`), `GroupItem` = `.app(bundleID)` | `.widget(WidgetKind)`. `UserDefaults` key `dockGroups` (JSON).
- Tile detail now depends on bundle ID, not category (`DetailReaders.supportsDetail`).
- Switching tabs changes the panel size; `HoverController.relayout()` repositions it against the same icon.
- Widget data is fetched only for widgets in the selected group (no needless calendar permission prompt).
- When removing Dock entries: paths with non-ASCII characters are stored as NFD in the plist; matching required NFC normalization.

### Verified

- Empty state and populated panel (2 tabs, usage bar, Clock + System widget) with a real window capture.
- Settings → Groups layout via capture; saving edits observed with a user-created group.
- 53 tests passed.
- Not verified: repositioning when a tab is clicked (mouse click not tried automatically).

## 2026-11-16 — Adding groups and widgets to the Dock, icon design

### Decisions (approved)

- "Add to Dock": AIDock generates a helper bundle under `~/Library/Application Support/AIDock/Tiles/<id>/<Name>.app` (same binary, `AIDockTileID` key), signs it ad-hoc and adds it to the Dock. The helper only shows the icon and forwards clicks to the main app; panel, hover and Accessibility permission live in the main app (single permission).
- Show/hide the main AIDock icon in the Dock; when hidden, a menu bar icon.
- Icon types: Symbol, Apps (first 4), Emoji/Text, Live (widget), Usage Ring (main icon). Color/gradient, symbol color, corner.
- Open question: an additional icon type ("Something else" was chosen without details).

### Implementation

- Communication: distributed notifications (`com.local.aidock.tile.clicked/imageUpdated/quit`, `showSettings`).
- Live icon: the main app writes a PNG every 30 s, the helper loads it into `dockTile.contentView`. When not running, `.icns` (written with ImageIO, no iconutil needed).
- Dock editing: `defaults export/import com.apple.dock` + `killall Dock`; paths compared with NFC.
- When the main app is rebuilt, helper binaries are refreshed at launch.

### Verified

- End to end: Clock widget added to the Dock (next to AIDock), helper generated, `codesign --verify` passed, ran with `--background`, live clock image written, click notification opened the panel (real window capture).
- Dock tab (preview + designer) via capture; a changed icon color was persisted, so saving works.

### Not verified / known

- After re-signing, the main app's Accessibility permission was reset (log: permission false) → hover does not work, panel opens at the mouse location on click. Permission must be granted again.
- Renaming (bundle rename + Dock entry swap) and ordering in the Dock not tried manually.
- The main app's `.icns` shown when not running is still the ring; a custom main icon only shows while running.

## 2026-11-16 — Step 1: panel foundation (after research, Path A)

After researching App Store Dock apps and a Figma reference, the decision was to stay with the system Dock (Path A) and proceed in this order: 1) panel foundation, 2) drag and drop, 3) themes + editor next to the panel, 4) smart widget stack, 5) simple Settings.

### Done

- Callout panel: `CalloutGeometry` (arrow position, window size, single-piece mask path); arrow centered on the icon, clamped to the corner radius. Window `CAShapeLayer` mask + thin border.
- Layouts: `PanelLayout` (grid 15/page, list 8, large 8) saved per group (`DockGroup.layout`, backward compatible with old records). Page dots, arrows, horizontal scrolling on the trackpad.
- "⋯" menu (AppKit `NSMenu`, hover timer pauses while the menu is open): Add App (NSOpenPanel), Open All, Rename (in place in the panel), View, Icon and Theme (Settings), New Group, Add to/Remove from Dock, Delete Group (confirmed, irreversible), Launch at Login (`SMAppService`), Settings.
- When editing starts, the panel is pinned (`HoverStateMachine.pin()`).

### Verified

- 62 tests. Three layouts + paging in a capture with sample data; in the real window the arrow (left Dock, left edge), layout picker and "⋯" button.
- Not verified: clicking menu items, rename keyboard input, horizontal scrolling, Launch at Login (`SMAppService` may refuse with ad-hoc signing). Still no Accessibility permission → arrow follows the cursor position instead of the icon.

## 2026-11-16 — Step 2: drag and drop

- Dragging an `.app` from outside (Finder, Dock) onto the panel adds it to the group; dropped on a tile, it goes before that tile. Empty area shows a dashed frame + "Drop to add to group".
- Dragging a tile inside the panel onto another tile reorders (`DockGroup.moveApp`). Internal drag text: `aidock-app:<id>`.
- Dropping a non-app file on a tile opens it with that app.
- Hovering over the AIDock icon while dragging opens and pins the panel. Distinguishing: while the mouse is down, it is a real drag if the drag pasteboard (`NSPasteboard(name: .drag).changeCount`) differs from its value at the last release.
- Dropping an app on the Dock icon: `CFBundleDocumentTypes` (com.apple.application-bundle, `LSHandlerRank` Alternate) → `application(_:open:)`. The main icon adds to the selected group, a group helper adds to its own group (distributed notification `tile.dropped`).

Verified: 65 tests; Dock drop event via `open -a AIDock.app Calculator.app` → Calculator was appended after the last app in the selected group, panel pinned and opened (groups restored after the test).
Not verified: mouse reordering inside the panel, dropping from Finder onto the panel, opening on hover over the icon, opening a file with an app, whether the Dock removes the item when dragging out of the Dock. Side effect: AIDock may appear as an option for apps in the "Open With" menu.

## 2026-11-16 — Step 3: themes and editor next to the panel

- `PanelTheme`: 12 preset themes (System/glass + 11 colors); `GroupAppearance` (theme + glass effect 0…1) saved per group (`DockGroup.appearance`, backward compatible).
- Panel: gradient color layer over the system material (`tintOpacity = (1 − glass) × 0.95`), window appearance light/dark by theme.
- "⋯ → Edit Appearance…" opens an editor on the side of the panel away from the Dock: theme cards, glass effect, layout, Dock icon type (Grid/Symbol/Text) or "Add to Dock as a separate icon". Hover and outside clicks treat the editor as part of the panel.
- The group's Dock icon follows the theme (`IconStyle.matching`); a group added to the Dock later also takes the theme's colors.
- Debugging: `AIDOCK_DEBUG_THEME=<id>` (applies without saving), `AIDOCK_DEBUG_INSPECT=1` (editor at launch); `.inspector.png` next to the log.

Verified: 69 tests; real panel + editor captures with the Ocean and Paper themes.
Not verified: live change when clicking a theme card/slider and immediate Dock icon update (mouse interaction).

## 2026-11-16 — Step 4: smart widget stack

- `TileTarget.stack([WidgetKind])`; `TileTarget.widgets(_:)` single widget → `.widget`, several → `.stack`. `DockTileItem.stackInterval` (5/10/20/60 s, default 10; backward compatible).
- Rotation is tied to the clock (`StackRotation.index`): consistent across restarts. The main app checks every second and redraws the stack icon when the index changes; page dots under the icon.
- Panel (`PanelMode.stack`): all widgets in the stack.
- Settings → Dock: "Add to Dock → Smart Stack (clock, weather, market)"; on a widget/stack item, add/remove with widget buttons (adding a second to a single widget turns it into a stack), rotation interval picker.
- Debugging: `AIDock --render-stack <folder>` writes three frames with sample data.
- Lesson: `let app = NSApplication.shared` appears twice in `main.swift` (helper branch + main); when inserting by text matching, make sure not to land in the helper branch.

Verified: 72 tests; three stack frames in a capture; an existing Clock item was regenerated with the new build and keeps updating.
Not verified: creating a stack in the real Dock and the icon rotating (no new item was added to the Dock), widget buttons in Settings.

## 2026-11-16 — Step 5: simple Settings window

- Sidebar (`NavigationSplitView`) instead of tabs: Groups, Dock, Widgets, AI, General. Each page has a title + one-line description; at the bottom "Changes are saved automatically".
- General simplified: hover delays, Launch at login (`SMAppService`, state read from the system), permission shortcuts (Full Disk Access, Automation). Refresh, thresholds and providers moved to the AI page.
- Window is resizable, sidebar extends under the title bar, position/size remembered.
- `AIDock --render-settings <png> full [general]`: renders all of Settings (page title not visible in offscreen rendering: light/dark appearance gets mixed).

Verified: 72 tests; sidebar, Groups and General pages in captures; real window opened with `--settings`.

## 2026-11-16 — Groups and Widgets pages redesigned, open option

- Groups: group cards on the left with a themed mini app grid; "Suggestions" (`GroupSuggestions`: categories with at least 2 apps; not suggested if most are already grouped or a group with the same name exists; Utilities excluded; a suggestion comes with a theme and symbol). In the middle an icon grid of group items (drag to reorder, `DockGroup.moveItem`), adding apps via an icon grid (search + suggestion filter). On the right a themed panel preview, theme, glass, layout. Deleting a group asks for confirmation.
- Widgets: `WidgetOptions` (card style: auto/none/theme; clock 12/24, seconds, date, world clocks; weather °C/°F, condition, high/low, humidity-wind; system metrics; market change/row count; calendar event count/reminders). Live card preview + Dock icon on the page. Live Dock icons follow units and 12/24 h.
- General: "Panel opens: On hover / Only on click" (`openOnHover`). In click-only mode, hovering over the icon while dragging still opens it.
- Settings window 1120×720 (minimum 1080×680).
- Debugging: `--settings --settings-page <groups|dock|widgets|ai|general>`; with `AIDOCK_DEBUG_LOG`, a capture of the real Settings window at `<log>.settings.png`.
- Lesson: in a flexible-width layout, `fixedSize(horizontal: false, vertical: true)` text asked for a huge height at zero width during minimum-size calculation; all Settings content shifted. Use `lineLimit` + `maxWidth`.

Verified: 77 tests; real window captures: Groups, Dock, Widgets, General. In window captures the right panel background comes out white and titles invisible (capture method), translucent fills render flat.
Not verified: click/drag interactions, creating a group from a suggestion, card style change showing in the live panel.

## 2026-11-16 — Unified Dock page, AI removed

Requirement changed: the design was confusing, groups and Dock felt separate; live widget data in the Dock had disappeared. The researched apps (DockPops, FolderDock) work with a single concept.

### Decisions (approved)

- Everything is a group. A group can optionally sit in the Dock with its own icon. "Widget item" and "stack" are not separate concepts: just a group containing only widgets + a "Live widget" icon (rotates if there are several widgets).
- Settings: Dock (single page: real Dock preview on top, AIDock + groups on the left, editor on the right: Show in Dock, Content / Appearance), Data sources (formerly Widgets), General.
- AI fully removed (it was sample data): page, usage bars, usage ring, Claude sign-in menu. The code remains, unused. Main icon default is symbol; an old ring record reverts to the default.

### Implementation

- `TileMigration`: old `.widget`/`.stack` Dock items are converted to groups at launch (icon `.live`).
- `DockTileItem.liveWidget(in:at:)`: the widget to show on the group's live icon; the coordinator rotates it every second.
- Bug fix: after a rebuild, the helper was quit and after waiting 0.3 s it still appeared to be running, so it was not restarted → a static icon stayed in the Dock. Now `terminate()` + wait until it exits (up to 3 s).
- `DockSettings.swift` deleted; Dock editors in `DockPageEditors.swift`, list and preview in `GroupsSettings.swift`.

Diagnostic note: at the time the widget data was reported missing, there was no widget item in the Dock (there were three group items); why it was removed is unknown.

Verified: 80 tests; real window capture (Dock page); all three helpers restarted with the new binary.
Not verified: click interactions, Live widget icon rotating in the Dock (no group currently has a live icon).

## 2026-11-19 — Experiment: ring on another app's Dock icon (IconSwapper style)

Source: iconswapper.app ($19). It shows Claude/ChatGPT/Cursor usage on the app's own Dock icon. Question: can we do the same?

### Method

- `--overlay-experiment <app.app> <ratio>` (`OverlayExperiment.swift`). Separate process, `.accessory`.
- The Dock item's frame is read with `DockObserver` (AXURL match) every 0.1 s; a borderless, `ignoresMouseEvents` window at Dock level + 1 is placed on top. Neither the Dock nor the target app is touched.
- So that `build/AIDock.app` is not overwritten while the main app runs, the experiment ran from a copy in a scratch folder, signed with the same "AIDock Local Signing" identity: Accessibility permission was not requested again.

### Results

- **It works.** The ring was seen on top of the Claude icon (Dock on the left).
- All Dock items are read with title + URL + position. Safari's AXURL is the cryptex path (`/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app`), which does not match `/Applications/Safari.app` → system apps need path resolution.
- In full screen, Dock items are reported off-screen (x = −52): the ring hides correctly. While the Dock slides in, the frame was tracked step by step (−35 → 5), but with a 0.1 s step it lags behind the animation.
- The AX frame is the item box, not the icon: 47×35 (Dock on the left). The ring is centered on the short side.
- Idle CPU 2.5–2.7% (target < 1%). Cause: continuous 0.1 s reads. Fix: read often when the mouse is near the Dock, rarely otherwise (as in HoverController).
- The ⌘Tab switcher is not covered by this method. IconSwapper showing it in ⌘Tab too implies another (probably private API) path; not verified.

Not verified: whether the ring scales and moves with the icon during magnification; multiple displays; Dock at bottom/right.

## 2026-11-19 — Feature: usage ring on the Claude icon

### Decisions (approved)

- Real Claude data: `ClaudeUsageProvider` re-enabled only for the ring (main icon and panel are still AI-free). The organization URL had already been observed in the session.
- Settings → General → "Dock icons": a single toggle (`claudeUsageRing`, default off). When off, no requests to claude.ai.

### Implementation

- `UsageRing` (core, tested): state (fullest window, threshold color; no data or older than 30 min → gray dashed ring), proximity, read frequency, ring frame.
- `UsageRingController`: same window as the experiment. Timer 0.05 s; the frame is read every tick only while the mouse is within 150 pt of the Dock strip, otherwise once per second. Proximity is measured perpendicular to the Dock edge (also counts as near while a hidden Dock slides in). Data at most every 3 min (`max(180, refresh interval)`).
- Experiment code (`--overlay-experiment`) removed.

Verified: 93 tests; first real data arrived in the real app (no errors); ring window 35×35, level 21, centered on the Claude item (`CGWindowListCopyWindowInfo`). Total app CPU ~1–3%.
Manually verified: on/off with the toggle in Settings (an external `defaults write` does not notify the app; use Settings for testing).
Not verified: gray ring when the session drops, alignment during magnification.

### Fix: ring → icon edge stroke

Requirement changed: the icon is a rounded square, a circular ring does not fit. Chosen: a stroke that follows the edge. `IconOutline`: an 824 square on a 1024 grid (~80.5% of the tile), corner radius ~22.5%, circular corners (close to Apple's continuous curve). Path starts at top center, clockwise. Previewed over the Claude icon with `--render-ring <png> <ratio>`; it matches the edge. Note: the icon size in the Dock was assumed to be the short side of the AX box (35); the actual drawing may be `tilesize` 33, ~1 pt difference.

Manually verified (2026-11-19): the stroke sits on the icon edge in the Dock.

## 2026-12-07 — Review and bug fixes

Bugs found in code review were fixed. A source backup was taken (the repo was not under git at the time).

- Icon regeneration is per item (`iconRegenTasks`); previously one item's change cancelled another's.
- Settings → Groups watches the on-disk list (`UserDefaults.didChangeNotification`) and re-reads it before every change; changes made in the panel while Settings was open were being overwritten.
- Weather and market have separate freshness windows (5 min); a failed request retries after 1 min. Partial market errors are shown on the card; on network errors old prices stay.
- Claude organization: the most recently observed URL is used (list of at most 10, oldest to newest).
- Helper update: `Task` + async wait instead of a nested `RunLoop` wait. `codesign` still runs on the main thread (synchronous, short).
- `AppCatalog`: background scan with an old cache; the first scan is synchronous.
- Dock writes: list logic in `AIDockCore/DockAppList` (tested). Prefs are re-read before writing, only `persistent-apps` changes; aborted if the app list changed in between. The `defaults import` result is checked. Backup: `~/Library/Application Support/AIDock/dock-backup.plist` (+ `.1`). Add to Dock writes to the Dock first; if that fails it does not save and shows an alert.
- Reordering no longer moves the main AIDock icon to the front.
- Reminder dates are computed with the calendar and sorted by date; reminders without a time show "All day".
- iMessage/WhatsApp: if the database is not visible and the folder cannot be listed, a "Full Disk Access required" note (not verified in the unpermitted state).
- Performance: ring timer 1 Hz when far / 20 Hz when near + wake on mouse event; Dock orientation cached for 1 s; Firefox session file not decoded if unchanged; `mach_host_self` called once; `observations.json` only when `AIDOCK_DEBUG_LOG` is on, in the background.
- Observers/monitors are removed when the panel controller is discarded (`PanelController.tearDown`).
- A helper click waits for the main app's `com.local.aidock.ready` notification (up to 5 s) instead of a fixed 2 s.
- A pasted sign-in link is accepted only for claude.ai / anthropic.com.

Verified: build without warnings, 100 tests (7 new: `DockAppListTests`).
Not verified (manually in the real app): add/remove/reorder in the Dock, ring CPU, changes from the panel while Settings is open, helper click with the main app not running.
Intentionally not done: deleting dead code (the "code remains" decision in NOTES), a single shared mouse monitor for all Dock items (architectural change, to be discussed first), closing the hidden claude.ai page.
