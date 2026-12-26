# Armadale — Design

Armadale is a native macOS terminal for running and supervising a fleet of
persistent agent sessions. Sessions survive app restarts, live locally or on
SSH hosts, and are organised as **Workspace → Tab Group → Tab → Pane**.

This document is the design contract: it says what is true of Armadale now.
Why and when each part came to be is in `docs/HISTORY.md`, under the same
section numbers. Current status, next steps and open items are in
`HANDOFF.md` at the repository root; the rules for working in the
repository are in `AGENTS.md`.

| Decision | Choice |
|---|---|
| UI stack | AppKit app lifecycle and windows; SwiftUI for chrome (sidebar, tab bar, settings, placeholders); AppKit for split containers and terminal views |
| Language / toolchain | Swift 6.4, strict concurrency, Xcode 27, deployment target macOS 27 |
| Terminal renderer | Pluggable `TerminalSurface` protocol; SwiftTerm is the first implementation |
| Session persistence | Bundled `zmx` daemon per session, never exposed to the user |
| Remote sessions | SSH transport; Armadale deploys its own private `zmx` to the host |
| Project generation | XcodeGen (`project.yml`) plus local Swift packages |
| Distribution | Developer ID, notarized, hardened runtime, **no** App Sandbox |
| State storage | Versioned JSON in `~/Library/Application Support/Armadale/` |

---

## 1. Concepts and hierarchy

```
App
└── Workspace            (one NSWindow; listed in every window's sidebar)
    └── Tab Group        (sidebar folder; ⇧⌘1…9)
        └── Tab          (tab bar entry; ⌘1…9)
            └── Pane tree (binary splits)
                └── Pane  ──1:1──▶ Session
```

- **Workspace** — a window. Owns an ordered list of tab groups and remembers
  its frame, sidebar width and selection. Closing the window does not delete
  the workspace; it stays in the sidebar of other windows and can be reopened.
  Deleting a workspace (explicit, confirmed) kills its sessions. **A tab
  group is never kept without tabs, and a workspace is never kept without
  tab groups**: closing or moving away a group's last tab removes the
  group, and removing a workspace's last group deletes the workspace
  (section 8), even the only one, so the app may be left with no workspace
  at all. Loading applies the same rule to older files (section 3), so a
  closed workspace in the sidebar always has tab groups.
- **Tab Group** — a named folder of tabs. The tab bar always shows the tabs
  of the selected tab group.
- **Tab** — a layout of one or more panes. Its title defaults to the focused
  pane's session title and can be renamed.
- **Pane** — a rectangle in the tab's split tree. A pane has exactly one
  session, or none yet: a new pane starts **empty** and shows the *New
  Session* chooser (section 8, "New sessions") until the user picks a
  favorite or fills in the New Session dialog, so the pane tree is the
  session layout plus the panes still being decided.
- **Session** — the persistent thing: a working directory, a launch profile
  (shell, command, Claude, Codex…), a location (local or an SSH host), and a
  runtime state. Sessions are only ever created by Armadale; it never adopts
  sessions created elsewhere. A **favorite** is a saved recipe for one
  (profile, location, directory, options, and a name); starting it creates
  a fresh session every time.

### Sidebar semantics

The sidebar is app-global and identical in every window. It lists every
workspace, with the current window's workspace expanded; the window's
shown path is in semibold (below).
Clicking another workspace brings that window to front, or opens it if its
window is closed. Under a workspace: tab groups, and under each tab group its
tabs. Panes are not listed; a tab row shows a status summary of its panes.
A tab group row of the current window's workspace ends in its shortcut,
⇧⌘1…⇧⌘9 for the first nine groups, in place of the group's tab count;
other workspaces' groups show nothing there, since ⇧⌘N acts on the key
window's workspace.

Each tab row carries a status glyph:

| State | Meaning |
|---|---|
| ● running | at least one pane's process is alive |
| ◉ working | at least one pane's program reports that it is working (section 10, "Progress") |
| ◐ attention | a pane rang the bell or emitted a notification while unfocused (precedence below) |
| ○ ended | all panes have exited |
| ⚠ disconnected | Armadale lost its connection (a host that cannot be reached, or a client that cannot reattach); the session may still be alive |
| ⚠ unavailable | the persistent runtime could not be set up, or the session's host was removed |
| starting (dotted circle) | not attached yet: starting or connecting, a new session whose pane has not been shown, or a restored one that is not attached while its location's first listing has not answered (or did not list it) |

A tab row in the sidebar also shows a small pulsing red dot while any of
its panes is recorded, and a tab in the tab bar a small steady one, but
only while the window's sidebar is hidden (section 8, "Recording a
pane"); it is not a state and takes no part in the precedence below.

The glyph is shared by the sidebar's tab rows and the tab bar
(`StatusGlyph`), computed by `SessionRegistry.glyphStatus(of:)` (the
session's `status(of:)` with attention applied); a tab whose panes are all
empty shows none. Every session's status comes from its controller
(section 8), whether its pane was ever shown or not. The one exception is
a restored session that is not attached (section 4, "Restore at launch":
it has no saved size yet, its host needs the user or has reached its cap
of attached sessions, or its location's first listing has not answered): its status is that listing's answer, alive
counting as running and anything else as starting. That answer is not
refreshed until the session is attached, so such a session that ends
meanwhile still shows running (and counts for the quit question) until its
pane is first shown. ◐ attention is SF Symbol `circle.lefthalf.filled`,
purple (section 10); ◉ working is `circle.inset.filled`, blue. A tab shows the most important state of its panes.
The precedence, most important first (`SessionStatus.precedence`,
unit-tested), is:

1. ⚠ disconnected
2. ⚠ unavailable
3. ◐ attention
4. ◉ working
5. ● running
6. starting
7. ○ ended (only when every pane has ended)

A session needing attention shows ◐ whatever its state, except disconnected
or unavailable, which matter more (it may be gone); an ended one still
shows ◐ (it rang before it exited). The glyph is for display only: close
confirmation (`CloseRisk`) looks at the underlying state. Tabs needing
attention also get a purple tint in the tab bar, and workspace and tab
group rows show how many of their panes need attention.

A closed workspace is dimmed with a "reopen" icon. **The sidebar has no
selection and no highlight**: the `List` has no selection binding, so no
row is ever drawn selected, gray or blue (a highlighted row would take the
keyboard or show the wrong row). Where the window is shows in the semibold
titles and icon colours below. Rows are
acted on by tap gestures, as the tab bar's tabs are: a click anywhere
across a row acts on it, a double-click (a double-tap gesture) renames
it, and each row has its own context menu. A click on a row of the
window's shown path writes nothing to the model (no select, no save).

The List never takes keyboard focus from a click: SwiftUI's
`.focusable(false)` on it does not stop the outline view behind it from
becoming first responder, so `WorkspaceWindow.makeFirstResponder(_:)`
refuses any table or outline view inside the sidebar
(`SidebarFocusTests`). Since the list then never takes focus away from an
open rename field, a mouse down in the sidebar outside a rename field
commits the window's open rename (`WorkspaceWindow.sendEvent(_:)`, as
`TabBarHostingView.mouseDown` does for the tab bar), hit-tested from the
window's frame view so the title bar's controls and a window drag above
the sidebar do not count. With no selection and the outline view refused,
arrow keys and Full Keyboard Access do not reach sidebar rows; each row is
an accessibility button whose default action acts on it, with a Rename
action, for VoiceOver.

**A tab row's second line** (`ActivityList.tabNote`, unit-tested) is what
the pane behind the row's glyph has to say, in caption size under the
title: the text it asked for attention with (purple, up to two lines), its
progress, that it is disconnected (with what it had asked), or the exit status it failed with. A tab
that is only running, starting or cleanly ended has one line, so a row with
two is one worth reading.

**Title weight and icon colours** (`SidebarShownPath`, unit-tested). A
window's *shown path* is its own workspace, the tab group it shows and
that group's selected tab. Those three rows' titles are semibold in every
window, active or not, so an inactive window still says what it shows;
every other title, the window's other groups and tabs and the other
workspaces included, is regular. Semibold means the shown path and nothing
else: a tab needing attention is not semibold; attention keeps ◐ and the
purple counts. In a window that looks active (SwiftUI's `appearsActive`:
key, or main under a panel) the shown path's icons are accent-coloured;
every other icon is gray, and in an inactive window every icon is gray, so
blue alone says which window is active. The colours are `Color` values:
the hierarchical `.secondary` inside a sidebar label is a level of the
list's tint and still reads blue in an active window.

Rows: a click on another workspace shows or opens its window (on the
current workspace's row it does nothing); on a tab group or tab, selects
it (bringing its window to front if it belongs to another workspace).
Double-click, or the row's Rename item in its context menu, edits the
title in place, Finder-style (the tab bar does the same for its tabs;
section 8 has the mechanics). These are the only ways to start one:
clicking a sidebar row does not give the list keyboard focus, so Return
keeps going to the terminal. In the field, Return commits, Escape cancels
and leaves the old name, and the field losing keyboard focus (a click
elsewhere, another window or app becoming active) commits, as does
quitting. Committing makes every run of whitespace (newlines and tabs
included, as from a paste) one space and trims; a blank name is ignored for a
workspace or tab group (the old name stays) and clears a tab's custom
title, back to its derived title; text unchanged from what the field
started with changes nothing (so a tab's derived title is not pinned by an
edit that was opened and left). A window edits one item at a time:
starting another edit commits the current one. The first click of a
double click on a row of another workspace brings that workspace's window
forward, so the edit happens in that window's sidebar, where the keyboard
now is; Rename chosen from a context menu edits in the window it was
chosen in. When the window brought forward covers the spot clicked, the
second click lands in that window instead and no edit starts; the context
menu's Rename works there.

Context menus: workspace — New Tab Group, Rename Workspace, Show Window
(Open Window when its window is closed; only on another workspace's row),
Delete Workspace… (always confirmed); tab group — New Tab, New Tab Group,
Rename Tab Group, Close Tab Group (confirmed like ⌘W); tab — Rename Tab,
Close Tab, Close Other Tabs (disabled when the group has one tab). There is
no rename command in the menu bar.

Drag and drop uses a private UTType
(`com.tinylittleapps.armadale.hierarchy-item`, declared in Info.plist), so
a tab dropped on a terminal never types anything: a tab group dropped on
another of the same workspace takes its place; a tab (from the tab bar or
the sidebar) dropped on a tab group moves to its end and becomes that
group's selected tab, while the window keeps showing its current group
(Finder-like filing). Moving a group's last tab away removes the group, as
closing that tab would, and the workspace too when it was its last group
(its window closes). If the emptied group was the one the window showed
and the target is in the same workspace, the window shows the target
group. The repair after every load drops a tab group without tabs, so an
empty group's empty state (with New Tab) and ⌘W closing it without asking
remain only as defensive code, should one appear.

Closing asks first (unless turned off) when a session may be running:
running or disconnected, or *starting* when a process may exist: a session
restored from an earlier run before the launch probe has answered, or one
whose start is under way. A session created in this run whose pane was
never shown has no process and does not ask. Unreachable (unavailable)
sessions always ask (`CloseRisk`, unit-tested). When the close removes the
workspace's last tab group, and so the workspace (section 8), the question
ends with "The workspace “<name>” will be removed too."
(`WorkspaceActions.closeConfirmationText`, unit-tested, with
`AppModel.workspaceRemoved(byClosingPane:)`, `…Tab:`, `…TabGroup:`); this
never adds a question where none would be asked.

---

## 2. Data model (`ArmadaleCore`)

Pure value types, `Codable` and `Sendable`, no AppKit imports. This is what is
persisted and what every UI layer reads.

```swift
struct WorkspaceID: Hashable, Codable, Sendable { let raw: String }   // short random id
struct TabGroupID, TabID, PaneID, SessionID, HostID … // same shape

struct Workspace: Identifiable, Codable, Sendable {
    let id: WorkspaceID
    var name: String
    var tabGroups: [TabGroup]
    var selectedTabGroupID: TabGroupID?
    var window: WindowState?               // frame, sidebarWidth, sidebarCollapsed, isOpen, isFullScreen
}

struct TabGroup: Identifiable, Codable, Sendable {
    let id: TabGroupID
    var name: String
    var tabs: [Tab]
    var selectedTabID: TabID?
}

struct Tab: Identifiable, Codable, Sendable {
    let id: TabID
    var customTitle: String?               // nil → derived from focused pane
    var layout: PaneLayout
    var panes: [Pane]                      // one record per leaf of layout
    var focusedPaneID: PaneID
    var zoomedPaneID: PaneID?
}

indirect enum PaneLayout: Codable, Sendable {
    case pane(PaneID)
    case split(axis: Axis, ratio: Double, first: PaneLayout, second: PaneLayout)
}

struct Pane: Identifiable, Codable, Sendable {
    let id: PaneID
    var sessionID: SessionID?              // nil: empty pane showing the New Session chooser
    var themeID: String?                   // the pane's own theme; nil: Settings
}

struct Session: Identifiable, Codable, Sendable {
    let id: SessionID
    var location: Location                 // .local | .remote(HostID)
    var profileID: ProfileID               // for icon, status rules, respawn
    var launch: LaunchSpec                 // resolved at creation: program, args, env
    var workingDirectory: String
    var title: String                      // last OSC 0/2 title, for display
    var createdAt: Date
    var runtimeVersion: String?            // zmx version that created the daemon; nil for ephemeral
    var options: SessionOptions?           // the dialog's per-session choices; nil for older files
    var gridSize: SessionGridSize?         // columns × rows last applied to its program; nil: not known yet
}

struct SessionGridSize: Codable, Sendable { // a grid in cells
    var columns: Int
    var rows: Int
}

struct SessionOptions: Codable, Sendable {  // what the New Session dialog adds to a profile
    var skipPermissions: Bool              // Claude: --dangerously-skip-permissions; Codex: --dangerously-bypass-approvals-and-sandbox
    var continueConversation: Bool         // Claude: --continue (Codex has no flag; ignored)
    var model: String?                     // --model <m> for either; nil: the agent's default
    var sandbox: String?                   // Codex: --sandbox <mode>; nil: default
    var additionalArguments: [String]      // appended last, for any profile with a program
}

struct SessionRequest: Codable, Sendable { // the dialog's result; a favorite minus its name
    var location: Location
    var profileID: ProfileID
    var workingDirectory: String           // "" or "~": home; remote paths are the host's
    var options: SessionOptions
}

struct Favorite: Identifiable, Codable, Sendable {
    let id: FavoriteID
    var name: String
    var request: SessionRequest
}

struct Host: Identifiable, Codable, Sendable {   // SSH target
    let id: HostID
    var name: String                       // display
    var sshDestination: String             // user@host or ssh_config alias
    var port: Int?
    var identityFile: String?
    var sshConfigFile: String?             // `ssh -F` instead of ~/.ssh/config
    var remoteDirectory: String            // default "~/.armadale"
}

struct Profile: Identifiable, Codable, Sendable {
    let id: ProfileID
    var name: String
    var kind: Kind                         // .shell, .command, .agent(AgentFlavor)
    var program: String?                   // nil → login shell
    var arguments: [String]
    var environment: [String: String]
    var icon: String                       // SF Symbol name
    var attentionIntegration: Bool         // see below; absent decodes as true
}
```

Built-in profiles ship for **Shell**, **Claude Code** (`claude`), and
**Codex** (`codex`). Users can add their own in Settings. An SSH session is
not a profile: it is any profile with a `.remote(host)` location.

A session's arguments are the profile's `launchArguments` (its own plus
the attention integration's), then the `SessionOptions` the New Session
dialog chose (`AgentIntegration.arguments(for: options)`, a data table per
agent that is re-checked against the installed agents like the rest of
section 10; nothing for a shell or a `.command` profile except
`additionalArguments`), then `additionalArguments`. The options are
recorded on the session (`Session.options`). `Favorite`s are saved with
the layout, in the order the user keeps them in the New Session chooser
(section 8, "New sessions"); a favorite whose host or profile is gone is
kept and shown as broken (`AppModel.favoriteProblem(_:)` says why) until
edited or removed.

What the code names and decides beyond the above:

- `Pane.sessionID` is optional (`Pane.isEmpty`); `Pane()` is an empty
  pane. `SessionOptions`, `SessionRequest`, `Favorite` and `FavoriteID` are
  as listed; every `SessionOptions` key and a request's `workingDirectory`
  and `options` may be absent when decoding. A blank `model` or `sandbox`
  adds no flag.
- The flag table is `OptionFlags` (`.claudeCode`, `.codex`, with Codex's
  `sandboxModes` for the dialog's picker) on `AgentIntegration.optionFlags`;
  `AgentIntegration.arguments(for:)` emits skip permissions, continue,
  sandbox, model, in that order, and nothing for an option the agent has no
  flag for. `Profile.launchSpec(options:)` composes `launchArguments` +
  those flags + `additionalArguments`; **a profile without a program (the
  login shell) ignores every option, the additional arguments included**
  (a login shell is started with no arguments), and `nil` options give
  `launchSpec`.
- `startSession(in:request:)` resolves the directory: blank or `~` is
  `defaultWorkingDirectory` locally and `~` on a host; locally a leading
  `~/` is expanded against `defaultWorkingDirectory`; anything else is kept
  as typed, with surrounding whitespace trimmed (locally and on a host).
  `requestProblem(_:)` is the check behind both `startSession`'s refusal
  and `favoriteProblem(_:)` (host first, then profile); `favoriteProblem`
  adds the host's destination.
- Favorites: `addFavorite(_ favorite: Favorite) -> FavoriteID` (a taken ID
  gets a new one; the name is trimmed; a blank one, or
  the proposal itself, becomes
  `proposedFavoriteName(for:)`, made unique with " 2", " 3"… among the
  others, while any other name the user typed is kept even if another favorite has
  it); `updateFavorite` cleans the name the same way; `moveFavorite(_:to:)`
  counts the index after removal, like `moveTabGroup`. `proposedFavoriteName`
  shows the local home as `~` (`~/work`), never abbreviates a remote path,
  and says "Session" / "Host" for a missing profile or host; its
  `hostName:` names a host the dialog is about to add.
  `favoriteRequest(fromSession:)` is the pane menu's Save as Favorite…:
  the session's location and profile (kept when removed), its options (the
  defaults for a session without any) and its current
  `workingDirectory`, a local one with the home folder as `~`
  (`abbreviatedDirectory`), a host's as it is.
- Lookups: `pane(_:)`, `emptyPaneIDs(in:)` (a workspace's empty panes
  in tab and layout order). An empty focused pane titles its tab "New
  Session" (`displayTitle(for:)`). The repair also drops duplicate favorite
  IDs and keeps broken favorites.
- `ShellWords.split` splits like a shell, simplified: no variable
  expansion, globbing or command substitution, and inside double quotes
  only `\"` and `\\` are escapes (`"\$HOME"` stays `\$HOME`; a
  backslash-newline is not joined). It closes an unterminated quote at the
  end of the text (what was typed is kept rather than the line refused,
  since the field has no error state), keeps a trailing lone backslash,
  makes `''` an empty word, and expands nothing.

A session records the `LaunchSpec` it was created with, so a running
session is unaffected by later profile edits, but **Respawn uses the
profile as it is at respawn time**, composed with the session's own
options (`AppModel.launchForRespawn(of:)`, asked by `SessionController`
through its delegate), falling back to the recorded launch when the
profile has been deleted; a session without options (from an older file)
respawns with the profile's `launchSpec`. Built-in profiles
(`Profile.isBuiltIn`) cannot be deleted, and only their name and icon can
be changed (and the attention toggle, below); duplicating one gives a
fully editable copy.

`Profile.attentionIntegration` (Bool, on by default; state saved without
it decodes as on) adds the agent's `AgentIntegration.launchArguments` in
front of the profile's own arguments at launch (`Profile.launchArguments`,
used by `launchSpec`): for Claude Code `--settings
{"preferredNotifChannel":"ghostty"}`, for Codex nothing (section 10). The
built-ins' own arguments are empty and fixed; the toggle is the user's, also
on a built-in (`updateProfile` takes it with the name and icon, a duplicate
copies it). A saved built-in takes what it runs (kind, program, arguments,
environment) from the running version of Armadale and keeps its saved name,
icon and toggle (`Profile.refreshingBuiltIn`, applied by `AppModel.init`),
so a newer Armadale's launch reaches profiles saved by an older one.
`Session.gridSize` is the size the session's own program last had while
Armadale was attached to it: the size given to the create or attach, then
every resize that changed the grid (section 7). It is the session's size,
not one computed from a layout, so a tab that is not on screen keeps the
size it had when it was last shown; the launch attaches a session whose
pane is not on screen at it (section 4, "Restore at launch").
`AppModel.setGridSizes(_:)` records any number of sizes in one change (the
app collects them until they have settled, section 8), ignoring sizes that
are not `SessionGridSize.isPlausible` (1…4,000 columns, 1…2,000 rows) and
unknown sessions. `replaceSession(_:with:)` (a respawn) gives the fresh
session the old one's size unless it brings its own: it runs in the same
pane.
`AppModel.onSessionsRemoved` is called synchronously, inside the intent,
with the sessions that left the model (closed, or retired by a respawn);
the attention center uses it.
`Profile.isAgent` is the "Only for agent profiles" filter. `AppModel` has
the lookups `place(of:)` (workspace, tab group, tab and pane showing a
session), `focusedSessionID(in:)`, `sessionOrder` (every pane's session in
sidebar order) and `sessionIDs(ofTabGroup:)`.

Layout operations live in `PaneLayout` as pure functions with unit tests:
`split(pane, axis, newPane)`, `remove(pane)` (collapses the parent),
`neighbor(of:direction:)`, `resize(pane, axis, delta)`, `swap`, `equalize`
(weighted by how many panes sit side by side on each axis, so nested
columns come out equal, as in Ghostty), `moveDivider(of:toward:by:)` (⌃⌘
arrow: moves the pane's nearest divider on that axis in the arrow's
direction, as Ghostty's `resize_split` does, whichever side of it the pane
is on), `hasSameShape(as:)` and `clampingRatios()`.

`SplitTreeReconciler` (also in `ArmadaleCore`, pure and tested) turns
successive layouts of one view into `SplitTree`s: the same tree with an
identity on every split container. A new split keeps an old container's
identity when that container held exactly the same panes on the same axis
(a subtree that moved, e.g. when closing a pane collapses its parent), or
else when the old tree had an unclaimed container with the same axis at the
same position (e.g. the parent of a pane that was split). The app keeps one
`NSSplitView` per identity, so a pane is only reparented when its parent
container really changed.

### `AppModel`

A single `@MainActor @Observable final class AppModel` owns `[Workspace]`,
`[Session]`, `[Host]`, `[Profile]` and exposes intent methods
(`newTab(in:)`, `splitFocusedPane(axis:)`, `closePane(_:)`,
`moveTab(_:to:)`, …), among them:

- Hierarchy and layout: `moveTabGroup`, `closeTabGroup`,
  `closeOtherTabs(than:)`, `selectTab(number:)` (9 means last),
  `selectTabGroup(number:)`, `selectAdjacentTab(offset:)` (wraps),
  `focus(pane:)` (unzooms when another pane is zoomed),
  `moveFocus(_:)` (unzooms), `resizeFocusedPane(toward:by:)` (ignored while
  zoomed), `equalizePanes`, `toggleZoom` (only with more than one pane) and
  `setSplitRatios(_:for:)` (divider drags; ignored unless the layout still
  has that shape).
- Profiles: `newProfile`, `duplicateProfile`, `updateProfile` (cleans up
  blank names, icons and programs and drops environment names
  `Profile.environmentNameProblem` refuses; for built-ins takes only the
  name, icon and attention toggle) and `deleteProfile` (refused for
  built-ins), plus `launchForRespawn(of:)`.
- Hosts: `addHost` (a blank name becomes a unique "New Host"),
  `updateHost` (trims everything; a port outside 1…65535 becomes the ssh
  default; trailing slashes are dropped, and a blank remote directory, or
  one `Host.remoteDirectoryProblem` refuses, becomes `~/.armadale`),
  `removeHost` (its sessions stay, see section 6) and
  `sessionIDs(onHost:)`. For the New Session dialog's New Host…:
  `plainHost(withDestination:)` (the first saved host with that
  destination, trimmed and compared as typed, that is `Host.isPlain`: no
  port, identity file or config file and the default remote directory,
  whatever its name), `newHostName(forDestination:)` (the destination,
  trimmed, made unique among the hosts' names with " 2", " 3"…) and
  `ensureHost(forDestination:)` (that plain host, or else a new plain one
  named `newHostName(forDestination:)`; `nil`, adding nothing, for a
  destination `Host.destinationProblem` refuses).
- Panes and sessions: `newWorkspace`, `newTabGroup`, `newTab(in:)` and
  `splitPane` create an **empty pane** (`Pane.sessionID == nil`) and no
  session, and `startSession(in: PaneID, request: SessionRequest) ->
  SessionID?` creates the session (refused, returning `nil`, for a pane
  that already has one, a request naming a missing profile or host, or a
  pane that is gone) and binds the pane to it. `closePane` on an empty
  pane removes it like any other, cascading tab, group and workspace as
  section 8 describes, with no session to end. There is no default
  profile or default directory preference: the New Session chooser
  (section 8) decides both.
- Favorites: `addFavorite(_:)` (naming as above), `updateFavorite(_:)`,
  `removeFavorite(_:)`, `moveFavorite(_:to:)`, `favoriteProblem(_:)`
  (`nil`, or "Host removed", "Profile removed", or "Host has no usable
  destination" when its host's destination fails
  `Host.destinationProblem`).

`defaultWorkingDirectory` is the home directory a blank request directory
means. Every mutation goes through `AppModel`, which is what makes the
sidebar and tab bar trivially consistent across windows and what triggers
persistence.

---

## 3. Persistence of layout: `StateStore`

- File: `~/Library/Application Support/Armadale/state.json`, with
  `schemaVersion` at the top (currently 2) and explicit migration steps per
  version (`Migrations.steps`, keyed by the version they upgrade from).
- Written atomically (temp file + rename), debounced 500 ms after any model
  change, and synchronously on quit. The debounce has a longest wait
  (`StateSaver.maximumDelay`, 2 s): counted from the first change not yet
  written, a later change never moves the write past it, so a steady stream
  of changes (programs setting their titles, which count as changes) cannot
  put a save off. Every write attempt starts the count again. After a
  failed write the backoff (1 s, 2 s, … 30 s) decides the next attempt: a
  change meanwhile replaces the pending snapshot but leaves the retry's
  timer alone, so the attempt comes at the backoff's time, neither earlier
  nor later; a flush (quit, an immediate save) still writes at once.
- Stores workspaces, selections, window frames, sessions, hosts, profiles
  and favorites.
  A window's frame is always its normal (windowed) frame; `isFullScreen`
  says whether it was in full screen (section 8, "App lifecycle").
- **The version rule.** Released builds are real readers of newer files
  (0.1.0, 0.1.1 and 0.1.2 are released, and going back to one is
  allowed). A
  build that cannot decode a file treats it as damaged: quarantine and a
  fresh start, the layout gone and its sessions orphaned. A file with a
  higher `schemaVersion` gets the safe refusal instead: an alert, with the
  state files and sessions left alone (`.newerVersion`; what else a
  refusing build does, which for 0.1.x is more, is in the next bullet). So
  `schemaVersion` is bumped whenever a released build either could not
  decode the file, or would decode it and lose something whose loss is
  unsafe (it ends sessions or loses layout). A field a released build can
  ignore safely still needs no bump: it decodes with a default when absent
  (`decodeIfPresent`), the default is right for every older file, and a
  released build dropping it harms nothing. A released build therefore
  answers a newer file in one of two ways only, reading it or refusing it
  by version, never by treating it as damaged. Every bump adds a step from
  the previous version to `Migrations.steps`.
- **What a refusing build does.** A build that refuses the file (newer or
  unreadable), like one locked out of the directory, uses nothing in the
  state directory beyond opening the lock file and reading the state
  files: `StateStore.load` removes stale temporary files only when the
  outcome allows saving, and the launch installs and removes no helper
  copy, prepares no runtime, lists no session, reads no themes and sets up
  no SSH (section 8, "A fatal launch"). 0.1.0 and 0.1.1 show their alert
  and leave the state files and every session alone, but before the alert
  they do install their own helper copies in `bin/` (`zmx-0.8.1`,
  `ctty-exec-<their version>`), remove every other `zmx-*` and
  `ctty-exec-*` copy there (they pass no recorded versions to the
  installer), prepare the runtime directory, remove stale temporary state
  files and start the live probe. The newer build puts its copies back at
  its next launch; section 13 has what this leaves for a future helper
  version.
- **Schema 2** is a version-only step: `1 → 2` sets `schemaVersion` and
  changes nothing else, because every shape schema 1 ever had is still
  decoded by the same additive decoding. Schema 1's fields that decode
  with a default when absent: `Profile.attentionIntegration` (true) and
  `WindowState.isFullScreen` (false), which 0.1.0 reads; an optional
  `Pane.sessionID` (an empty pane showing the New Session chooser,
  restored as one with nothing started), top-level `favorites`,
  `Session.options` and `Pane.themeID`, which 0.1.1 reads; and
  `sparedSessionIDs` and `sessionListIncomplete` (below). Two of those
  break the rule: 0.1.0 cannot decode an empty pane (its `Pane.sessionID`
  is not optional), and 0.1.1 would drop the spared list at its next save,
  after which its own orphan reclaim ends the spared sessions. At schema 2
  both refuse the file. Files written by 0.1.0 and 0.1.1 load through the
  step. The repair after every load (below) also turns a pane whose
  `sessionID` names a session missing from the file into an empty pane,
  logged, so it shows the chooser.
- **Fields added at schema 2.** `Session.gridSize` (section 2) is optional
  and absent when unknown; every older file decodes with none, and those
  sessions are attached when their pane is first shown (section 4,
  "Restore at launch"). It needs no bump: 0.1.0 and 0.1.1 refuse every
  schema-2 file by version (`scripts/check-state-compat.sh` answers
  `newerVersion` for both), so no released build reads the field and
  drops it. The repair after every load drops a size that is not
  plausible (zero, negative, absurdly large; `SessionGridSize.isPlausible`),
  logged.
- **Fixtures** hold the rule from the reading side: one saved state per
  released version, `Packages/ArmadaleCore/Tests/ArmadaleCoreTests/Fixtures/state-<version>.json`,
  written by that version's own code. `scripts/state-fixtures/run.sh`
  builds a small generator (`scripts/state-fixtures/v<version>.swift`)
  against the tag's `ArmadaleCore` in a temporary `git worktree`; the
  generator makes a state holding every kind of thing that version saves
  through its `AppModel` and encodes it with its `StateStore`. One shape
  is added that no version saves, a workspace with no window state, which
  only older or hand-edited files hold; it is kept so that decoding it
  stays covered.
  `StateFixtureTests` checks that each fixture loads here at the current
  version with no repairs and the generator's values, and round-trips,
  and that a file one version ahead is refused with nothing moved or
  written. A release adds its fixture once tagged
  (`scripts/state-fixtures/README.md`).
- **`scripts/check-state-compat.sh`** holds both halves of it from the
  other side: the working tree writes a representative state
  (`scripts/state-fixtures/current.swift`, which must keep up with what
  the file holds) and every release tag's own `StateStore.load` reads a
  copy. `newerVersion` passes; `unparseable` fails. `loaded` passes only
  if what the tag would save keeps every key path of the file. That is
  modelled as the tag's load followed by its repair (`repaired()`, which
  each released app applies before its first save), encoded by the tag's
  own `StateStore.encode`; anything the tag's `AppModel` changes at
  launch or later is not modelled. The comparison is
  `scripts/state-fixtures/compare.py` (key order, whitespace, the version
  and keys the tag adds are not loss);
  otherwise it prints the paths and fails, unless each is listed with its
  reason in `scripts/state-fixtures/accepted-drops` (empty).
  `--as-schema N` hands the tags the same file with another version, to
  show what the check catches. It builds every released version, so it is
  not part of the gate: run it before a release and whenever the state
  file's shape changes. At schema 2 it answers `newerVersion` for
  v0.1.0 and v0.1.1 and `loaded` for v0.1.2, which writes schema 2
  itself.
- Loading drops empty closed workspaces (no tab groups, window closed),
  which only files from older builds hold (closing a workspace's last tab
  group deletes the workspace, section 1), even when that leaves none (the
  app then makes a fresh one).
  `StateStore.decode` applies `PersistedState.droppingEmptyClosedWorkspaces()`
  to every file it reads, the backup included, without a version bump:
  such a workspace holds no tab groups and so no sessions, and dropping
  it changes no shape a released build reads (the version rule above
  is about shapes); `StateStore.load` reports how many it
  dropped and the app logs it. The repair that follows every load
  (`PersistedState.repaired()`) drops tab groups left without tabs (older
  files hold them, and a repair can empty one) and then closed workspaces
  it left without groups (one whose only group was a duplicate, say),
  logging each. An empty workspace that is open or has no window state
  (only a hand-edited file has one) is kept, and opening it makes a fresh
  "Main" group. The next save writes the file without the husks.
- Does **not** store scrollback or terminal state; the session daemon holds
  that.
- Two backups. `state.json.bak` is the file before the latest save (each
  save hard-links the old file there before its rename). `state.json.launch.bak`
  is the file as the latest launch that read `state.json` itself found it:
  before its first save such a launch copies `state.json` (a clone on
  APFS; a copy rather than a link, so a write into `state.json` in place
  cannot reach it) to a temporary name and renames it over the launch
  backup, so a copy this build could read survives any number of saves of
  a state it cannot read back. A first launch and a recovery keep none.
  Loading tries `state.json`, then `state.json.bak`, then
  `state.json.launch.bak`; the first that reads is used, and the launch
  alert says which backup it was. Nothing is moved until the outcome is
  known: damaged files met on the way are then quarantined
  (`<name>.corrupt-<time>`), and a newer-format or unreadable (I/O) file
  anywhere in the chain stops the launch with every file untouched,
  including a launch backup that cannot be read while the other two are
  missing. With none usable the app starts fresh and says so. Removing
  `state.json` and `state.json.bak` alone does not give a fresh start:
  the launch backup brings the layout back. A fresh start means removing
  all three.
- Two top-level fields for the orphan reclaim (section 4, "Housekeeping"),
  absent: none, false: `sparedSessionIDs`, sessions no saved session
  refers to that the reclaim must never end, running or not (sorted; the
  repair after every load keeps any ID that is also a session in the file
  out of it), and `sessionListIncomplete`, set while the saved sessions
  are not known to be everything Armadale created. 0.1.1 would ignore
  both and drop them at its next save, and its own reclaim would then end
  the spared sessions as orphans at its next clean launch; that is one of
  the reasons for schema 2 (above), at which 0.1.1 refuses the file
  instead.
- **One process per state directory.** `StateLock` (`ArmadaleCore`) takes
  an exclusive, non-blocking `flock` on `armadale.lock` in the state
  directory (creating the directory if needed) and the app holds it for its
  whole life; the kernel drops it when the process exits, however it exits,
  so a leftover file blocks nothing and the file is never deleted. The
  holder writes its pid into the file, for diagnostics only. The descriptor
  is opened `O_CLOEXEC`: session daemons outlive the app, and one that
  inherited the descriptor would hold the lock for as long as it runs.
  Three outcomes: acquired; held by another process (with its recorded pid
  when readable); unavailable (the directory cannot be created, the file
  cannot be opened, the volume does not support `flock`), which is logged
  and otherwise ignored. What the app does with them: section 8, "App
  lifecycle". Builds before this lock (0.1.0 and 0.1.1) take none, so a
  new build cannot detect an old one sharing its directory.
- **The last quit.** `last-quit.json` beside `state.json` (`LastQuitRecord`,
  `LastQuitStore`) records what each quit left running, for the check at
  the next launch (section 8, "Background App Activity"). It is not part
  of the state file, so `schemaVersion`, the fixtures and
  `scripts/check-state-compat.sh` do not cover it; it has a `version` of
  its own (1), and a file that cannot be decoded or has another version
  counts as absent and is replaced at the next quit (so after going back
  to an older build, a newer build's `lossSeenAt` is lost). Written atomically and synchronously in
  `applicationWillTerminate`, after the state, under the same conditions
  as the state save (the launch uses its state directory and may save:
  `AppDelegate.lastQuitStore(plan:canSave:stateDirectory:)` is `nil`
  otherwise, so a fatal or locked-out launch never reads, writes or
  removes it). A write failure is logged (category `state`) and never
  shown. Contents: `quit`, absent once the launch check has run on it,
  with the time of the quit, its kind (`user`: a quit the user made that
  went straight through, such as the status menu's Quit, Keep Sessions
  Running, ⌘Q in menu bar mode or a quit with nothing running; `signal`:
  SIGTERM; `system`: a quit Apple event with a reason; `endedSessions`:
  the quit at the end of End Sessions and Quit), the boot time
  (`kern.boottime`, seconds) and the login's audit session id
  (`getaudit_addr`, `ai_asid`) at the quit (`LoginSession`), and the ids
  of the local sessions of the persistent runtime that may be running
  (`SessionRegistry.localSessionsThatMayOutliveQuit()`: local, with a
  recorded runtime version, `CloseRisk.mayBeRunning`), taken in
  `applicationShouldTerminate` before the clients are hung up (empty in
  the plain PTY fallback and after End Sessions and Quit); and
  `lossSeenAt`, absent when none, kept across quits
  (`LastQuitRecord.atQuit`). The check removes `quit` whatever its
  verdict, also when it is undetermined because the persistent runtime
  is not available in that launch, and writes the file back, or removes
  it when neither is left (`LastQuitCheck.recordAfterCheck`).

SwiftData was considered and rejected: the state is a small tree that is
easier to inspect, diff and migrate as JSON.

---

## 4. Session persistence: the zmx backend

zmx (MIT, Zig, zmx.sh) runs one daemon per session, each with its own Unix
socket, and replays the terminal snapshot and scrollback on reattach using
libghostty-vt. It deliberately has no windows, tabs or splits, which is
exactly the division of labour Armadale wants. It is an implementation
detail: nothing in the UI, menus or settings says "zmx".

### Isolation

- Armadale sets `ZMX_DIR` to its own directory,
  `~/Library/Application Support/Armadale/run`, so Armadale's sessions never
  appear in a user's own `zmx ls`, and theirs never appear in Armadale. zmx
  allows 103 bytes for `ZMX_DIR + "/" + name`; the default path is 72 bytes
  for a five-letter user name (a 12-byte `$HOME`), so the fallback to
  `/tmp/armadale-<uid>` only triggers when `$HOME` is longer than 43 bytes.
  Spaces in the path are fine.
- Session names are `a-<SessionID>`. IDs are 16 lowercase base32 characters.
- `ZMX_NO_DETACH_KEY=1` is set so Ctrl+\ reaches the application in the
  pane. Armadale manages attaching and detaching itself.
- `ZMX_SESSION` and `ZMX_SESSION_PREFIX` are **scrubbed** from the environment
  of every zmx invocation. If Armadale is itself launched from inside a zmx
  session, an inherited `ZMX_SESSION` turns `zmx attach X` into a "switch"
  that, in 0.8.1, kills the inherited session and never creates `X`.
- zmx's stdout is always a pipe, never a regular file: it writes positionally
  at offset 0 and would overwrite the file's start.

### Bundling

- `scripts/fetch-zmx.sh` downloads a pinned release
  (`https://zmx.sh/a/zmx-<ver>-<os>-<arch>.tar.gz`) for
  `macos-aarch64`, `macos-x86_64`, `linux-aarch64`, `linux-x86_64`, verifies
  SHA‑256 sums committed in `scripts/zmx.lock`, and places them under
  `Vendor/zmx/` (git‑ignored). Pinned version: **0.8.1** (macos-aarch64
  SHA‑256
  `1d86b1c9fba47fa707a6f0e976b20510b07c1c26d0ed010b9414b2a2c5e6beef`).
- An XcodeGen build phase (`scripts/embed-zmx.sh`) `lipo`s the two macOS
  binaries into a universal `Contents/Helpers/zmx`, which is code‑signed
  with the app's identity, no entitlements, and the hardened runtime for
  notarization. The Linux binaries ship as data in
  `Contents/Resources/remote/` for deployment to SSH hosts. The phase runs
  with user-script sandboxing off for the app target (`codesign` writes a
  temporary file next to the helper, and the phase runs `fetch-zmx.sh`
  when `Vendor/zmx` does not verify against `zmx.lock`; a modified or stale
  copy is re-fetched, and the build fails if no verified copy can be had);
  its inputs and outputs are still declared. Xcode itself turns
  `ENABLE_HARDENED_RUNTIME` off for ad-hoc ("Sign to Run Locally") builds,
  so local builds of both helpers are plain ad-hoc and Developer ID builds
  are hardened; zmx runs hardened.
- A second helper, `Contents/Helpers/ctty-exec`, is a small trampoline
  built from source in this repo (see section 7). It is bundled and copied
  the same way as zmx.
- At launch Armadale (`HelperInstaller`) copies both helpers to
  `~/Library/Application Support/Armadale/bin/` as `zmx-<zmx version>` and
  `ctty-exec-<app version>` if missing or different (SHA-256), through a
  temporary file and an atomic rename, and always runs **those** copies.
  Daemons therefore never hold open a binary inside an app bundle that may
  be replaced by an update. The daemon's argv[0] is that path, so `pgrep -f`
  can identify Armadale's daemons. Older `zmx-<ver>` copies are kept while a
  session records that version (section 13); older `ctty-exec` copies are
  removed. A session's exit recorder (below) keeps running the copy it was
  started from; removing the file does not disturb it (the running
  process keeps its inode), and nothing starts it again.

### `PersistenceBackend` protocol

```swift
protocol PersistenceBackend: Sendable {
    func create(_ session: Session, size: PTYSize) async throws -> any ProcessHandle  // attach, creating
    func attach(_ session: Session, size: PTYSize) async throws -> any ProcessHandle  // attach only if exists
    func exists(_ id: SessionID) async throws -> Bool
    func liveSessions() async throws -> Set<SessionID>
    func kill(_ id: SessionID) async throws
    func history(_ id: SessionID) async throws -> Data               // live sessions only
    func resolveExit(of session: Session) async -> ExitResolution    // .ended(exitStatus:) | .detached
    func recordedExitStatuses(of ids: Set<SessionID>) async -> [SessionID: ProgramExit]
}
```

`resolveExit` exists because a zmx client exits the same way whether its
session ended or only the client went away, so the backend decides from
the session itself (`exists(id)`; listing errors count as `.detached`).
`.ended` carries how the program ended (a `ProgramExit`) when the
session's recorder wrote it, and `recordedExitStatuses` reads the records
of sessions that are already gone (the launch path; "Session lifecycle"
below, "Ended").
`ProcessHandle.runtimeVersion` reports the zmx version a create used, which
the app stores on the `Session`.

`size` is the PTY's initial window size. It has to be set when the PTY is
opened, otherwise the program's first output (a shell prompt, an agent's
first screen) is laid out for the wrong width. Failures common to all
backends are `BackendError` values: `notPersistent` with a `reason` (why a
host cannot keep sessions), `noSuchSession`, `historyUnavailable`,
`runtimeFailure` for control commands that fail or time out and clients
that cannot start, `unreachable` (ssh could not connect or lost the
connection: nothing is known about the session), and
`authenticationFailed` (section 6). `ProcessHandle.persistenceNote` says
why a session will not survive although its backend is persistent (the
plain-ssh fallback).

Implementations:

- `LocalZmxBackend` — spawns `zmx attach a-<id> <program> <args…>` in a
  PTY, with `chdir` to the working directory before exec so the daemon
  inherits it. Everything after the name is the argv, passed verbatim to
  `execvpe`. There is **no `--` separator**: zmx would try to execute `--`.
  Because zmx uses the program path as argv[0], a login shell could not be
  started as `-zsh`; the program is therefore `ctty-exec [--unset …]
  --exit-file <runtime>/a-<id>.exit <program> <argv0> <args…>` (the
  trampoline's `TIOCSCTTY` succeeds silently in the daemon's child, which
  already owns its PTY; `--exit-file` is the exit recorder, below).
- `RemoteZmxBackend` — same commands wrapped in `ssh` (section 6).
- `EphemeralBackend` — a plain PTY with no daemon. Used as a fallback when
  the remote host cannot take a zmx deployment, and in UI tests. Its
  `attach` always throws `BackendError.notPersistent`, so sessions it
  created show as ended after a relaunch.

The distinction between **create** and **attach** matters: `zmx attach`
creates a session if none exists, which would silently respawn a dead agent
with a fresh shell on relaunch. zmx 0.8.1 has no attach‑only flag, so the
backend builds the two operations itself:

- **`attach`** runs `zmx attach a-<id> /usr/bin/true`. An existing session
  ignores the command and attaches normally. A missing one is created, runs
  `true`, dies at once, and the client exits 1, leaving nothing behind. This
  closes the window between an `ls` check and the attach. Restore still
  consults `liveSessions()` first (one `zmx ls --short` per backend at
  launch, and locally the runtime directory's sockets: "Restore at launch"
  below) so missing sessions are marked ended without any spawn.
- **`create`** runs `zmx attach a-<id> <program> …`, waits for the client to
  connect (it prints `session "a-<id>" created`), drops that client, and
  then attaches again. This is needed because the daemon only replays its
  screen to the second and later clients; output produced before the first
  client finished connecting, such as the shell's initial prompt, is lost to
  it. The double attach makes creation deterministic and also keeps the
  `created` line out of the pane.
- **Telling the cases apart**: the backend looks at a client's
  first output without consuming it. `ESC[2J` first means attached to an
  existing session, so `attach` returns at once rather than waiting to see
  whether the client exits. `session "a-<id>" created` first means the
  sentinel created the session, i.e. it did not exist: `attach` waits for
  that client to die, kills the name defensively and throws `noSuchSession`.
  A client that is still running after 2 s (10 s on a host, section 6)
  without showing either is ended and gives
  `runtimeFailure("Could not establish the session.")`; one that exits
  without either gives `noSuchSession` if the session turns out to be
  gone, else `runtimeFailure("The session is running but could not be
  reattached.")`. Either failure leaves the pane Disconnected with
  Reconnect, rather than a client that never shows anything. A create
  whose first client reports nothing within 5 s (`createTimeout`; 15 s on
  a host) gives a `runtimeFailure` saying the session did not start
  within that time.
  `create` drops its first client only after `created` **and** `ESC[2J`
  plus 150 ms: the client prints `ESC[2J` *before* it sends its Init
  message, and only Init marks the daemon as having had a client (zmx's
  `main.zig`/`loop.zig`); a client dropped earlier would leave the next one
  without a replay. A program that exits before the second attach surfaces
  as `runtimeFailure("The session ended as soon as it started.")` with
  whatever it printed. When that is a shell's "command not found" for the
  session's own program, the *Session Ended* card names the program and
  says to install it, above what was printed
  (`SessionPlaceholderView.isMissing`).

### Client stream filtering

The zmx client writes fixed sequences of its own that must not reach the
surface:

- `ESC[2J ESC[H` on every attach (a clear, acceptable, but the surface is
  cleared explicitly before attach so the replay starts clean).
- On detach or session end: `ESC c` (RIS) followed by `OSC 110 / 111 / 112`
  resets. RIS would wipe the pane just as the *Session Ended* placeholder
  appears, so the exact byte sequence
  `\x1bc\x1b]110\x1b\\\x1b]111\x1b\\\x1b]112\x1b\\` is filtered at the end of
  the stream.

Replay format on attach: scrollback lines as plain text with SGR, then a
clear, then the visible screen with modes and scrolling region, then cursor
position, `ESC[0m`, OSC 7 (cwd) and OSC 2 (title). Alternate‑screen programs
are replayed inside `?1049h`. Scrollback is capped at 10,000 lines by zmx and
is not configurable.

zmx 0.8.1 sends a program that is on the alternate screen one SIGWINCH at
every attach, at the size it already has too (a forced redraw), so a
full-screen program redraws once per attach, whatever Armadale does. A
program on the primary screen gets none at an attach whose window size is
the one it has, and one when it differs, the pixel size included (measured
November 14, 2026, through the helper and in the app, `docs/HISTORY.md`).
This is why a controller never sends a pixel size alone (section 7). The
exception is a session that the helper's own `send` or `run` command has
touched: from then on its program can get one SIGWINCH at every attach,
at an unchanged size too. Armadale never uses those commands, so this
only concerns a session someone has driven with the helper by hand (a
test's staging, say).

A session that is on the alternate screen when Armadale reattaches (vim,
less, an agent's full-screen UI) is replayed as that screen only: zmx sends
neither the primary screen nor its scrollback while the alternate screen is
active. When the program then exits, the pane is back on a primary screen
that holds nothing from before the reattach (the session itself still has
it, and a later reattach shows it again). This is a limit of zmx 0.8.1's
replay and is accepted.

### Session lifecycle

```
          create/attach
 detached ───────────────▶ attaching ──▶ attached ──┬──▶ ended(exit)      client exited and
    ▲                                        │       │                    session not in ls
    │          app quit / window closed       │       └──▶ disconnected    transport died but
    └────────────────────────────────────────┘                            session may be alive
```

- **Attached**: the pane's PTY runs the zmx client. Output bytes go to the
  surface; input goes to the PTY; resizes go to the PTY via `TIOCSWINSZ`,
  which zmx forwards to the daemon.
- **Client gone, session alive** (`resolveExit` → `.detached`): the
  controller reattaches once by itself (surface reset first; the replay
  restores it). If that fails, or the new client goes away again at once,
  the pane shows **Disconnected** ("Armadale lost its connection to this
  session. It may still be running.", **Reconnect** / **Close Pane**),
  never *Session Ended*: the session is alive, and an ended pane's Respawn
  would retire it. An attach that lasted 5 s restores the allowance. An
  attach **or create** that fails for any reason other than the session
  being gone (including a client that shows nothing recognisable within
  2 s, such as a client/daemon mismatch, or a create whose second attach
  times out on a loaded machine) also ends in Disconnected: after a failure
  the controller asks `exists(id)`, and only a session confirmed gone is
  shown as ended.
- **Unavailable**: when the persistent runtime cannot be set up at launch,
  Armadale falls back to plain PTY sessions for new panes only. Restored
  sessions that the runtime created (`runtimeVersion` set) show
  "Persistent sessions are unavailable" with **Retry** from the start,
  shown or not; Retry runs the installer again and, if it now works,
  brings them up as at launch ("Restore at launch" below). They are never shown
  as ended, never respawned by Respawn All, and never killed (they cannot be
  reached). ⌘W on such a pane always asks first ("This session may still be
  running and cannot be reached right now."), and closing it leaves the
  session running until the next launch with a working runtime reclaims it
  (Housekeeping).
- **Ended**: the client exited and `exists(id)` is false. When the session's
  process exits, the zmx daemon exits too, unlinks its socket and the session
  vanishes from `ls`; there is no "exited but listed" state. The client's own
  exit code is always 0, so it cannot distinguish detach from end, and zmx
  discards the program's exit status. So a small **exit recorder** sits
  between the daemon and the program and records how it ended in a file
  next to the session, `…/a-<id>.exit`: locally `ctty-exec --exit-file`
  (section 7), remotely the session's `/bin/sh` script (section 6). It
  writes before it exits, so the file exists before the daemon ends and
  the socket goes, and it writes nothing when the session is being ended
  from outside (SIGHUP or SIGTERM: zmx's kill when Armadale closes or
  respawns the session, or a hangup), since the app removes a closed
  session's file and a late write would bring it back. zmx 0.8.1's `ls`
  lists sockets only: `ls --short` ignores the file and neither `ls` nor
  `kill` removes it. `resolveExit` reads the file once the
  session is gone (`.ended(exitStatus:)` with a `ProgramExit`: `.exited(N)`
  or `.signaled(N)`; remotely one more command over the shared connection,
  only then) and the controller's state becomes `ended(exitCode:)` with
  it; the ephemeral backend and the plain-ssh fallback keep the client's
  own status (the process is the session; a client killed by a signal
  gives none). `$?` on a host cannot tell a normal exit from a death by
  signal, so there a status of 128 or more is taken as a signal and below
  128 as a normal exit.
  - **The rule** (`EndedSessionRule` in `ArmadaleCore`, pure and tested;
    applied by `SessionRegistry` when a controller reports the state): a
    normal exit with status 0 closes the pane, whatever the program; a
    normal exit with any status closes it when the session runs the user's
    shell (no program of its own, or a program named `sh`, `bash`, `zsh`,
    `fish`, `tcsh`, `csh`, `ksh`, `dash` or `nu`). A shell's `exit` without
    an argument and ^D report the last command's status: 130 after ^C at
    the prompt, 1 after a failed command, and leaving the shell is what the
    user did. Closing works the way the placeholder's Close Pane does,
    without asking (nothing runs), wherever the pane is: like ⌘W it closes
    the tab with its last pane, the tab group with its last tab and the
    workspace with its last tab group (section 8), whose window then
    closes; with no workspace left the app keeps running with its Dock icon
    (or its status item in menu bar mode) and ⌘N, a Dock click or *Open
    Armadale* makes a fresh one. It never quits the app.
  - A non-shell program's non-zero exit, a death by signal and an unknown
    end keep the *Session Ended* placeholder (icon, "The session “<title>”
    exited with status N." or "… was ended by signal N (status 128 + N).",
    else "… is no longer running.", **Respawn** / **Close Pane**) **over the
    surface's last contents**, which the surface retains; `history()`
    cannot be used because the session no longer exists. Closing removes
    the session from the model, which also clears its attention. On hosts
    a shell that exits right after an interrupted command (`$?` 130 after
    ^C at the prompt, then ^D) keeps its placeholder: its status reads as a
    death by SIGINT there, since `$?` carries no more than the number.
  - The placeholder's primary button (Respawn, Reconnect, Retry) answers
    Return only in the focused pane, or the only one on screen
    (`PaneView.focusStyle`), so Return typed into another pane's terminal
    never respawns or reconnects it; a click on the pane around the
    placeholder's card focuses that pane, as a click on a terminal does.
  - There is no dimming: the area around the card is clear (it still takes
    the click that focuses the pane), so the pane shows its theme
    background, as an empty pane does (white on a light theme, the theme's
    own dark on a dark one), and the session's last output stays readable
    under the card.
  - The dead terminal's cursor is hidden while any placeholder is up
    (ended, disconnected, reconnecting, unavailable, host removed), so no
    idle hollow box shows beside the card: `PaneView` feeds the surface
    DECTCEM, `ESC [ ? 25 l` (`TerminalSurface.setCursorVisible(false)`, the
    bytes in `TerminalCursorVisibility`), again after every appearance it
    applies while the placeholder is up (SwiftTerm soft-resets the
    terminal, cursor visibility included, whenever its font is set; the
    surface sets the font only when it changes, section 8, "Re-applying
    the appearance keeps the program's modes", and a size change, ⌘=,
    still sets it), and feeds `ESC [ ? 25 h` when the placeholder goes
    because the terminal is live again, before keyboard focus returns to it
    (a respawn also resets the terminal, which shows it). A program's own
    later output may change it again, as on any terminal. Tests ask the
    terminal for mode 25 (DECRQM), since SwiftTerm keeps the state
    internal: in `SwiftTermSurfaceTests` after each sequence, and in
    `PlaceholderKeyboardTests` on a `PaneView` (hidden under a placeholder,
    still hidden after its appearance is applied again, shown once the
    terminal is live).
  - While a placeholder is shown the pane itself (`PaneView`), not its
    terminal, holds keyboard focus: a dead terminal holding it would
    swallow Return, so the button's default-action shortcut would never be
    consulted. The pane takes focus when the placeholder appears over a
    focused terminal, and every way of focusing the pane
    (`focusTerminal()`: a click, the model's focus, the window appearing)
    targets it while the placeholder is up; Return or keypad Enter, without
    modifiers, presses the primary button unless another pane of the split
    is the focused one, and every other key is ignored. When the session
    runs again (attaching or attached) the terminal gets focus back if the
    pane held it.
  - **At launch**, before any window shows, the app reads the exit files of
    the restored local persistent sessions (a file exists only once the
    program has ended, so no listing is needed;
    `SessionRegistry.closeLocalSessionsThatEndedCleanly`) and closes, by
    the same rule and in the model's order, the panes of those that ended
    cleanly while Armadale was not running. That may delete workspaces, all
    of them included; it runs before `AppModel.ensureWorkspacesToOpen()`,
    so a launch where every restored session ended cleanly opens one fresh
    "Workspace" and nothing else. Once the local listing has answered,
    every restored local session found gone, its pane shown or not, is
    marked ended through its controller with its record ("Restore at
    launch" below; one read of the records for all of them), and the same
    rule applies then; so does an attach that finds a session gone. Remote
    restored sessions cannot hold up the launch: when a host's first
    listing arrives, its restored sessions that are gone have their
    records read in one command and are marked ended through their
    controllers, and those that ended cleanly lose their panes then; a
    workspace emptied that way is deleted and its window, if open, closes
    then (the listing comes within seconds of the launch).
- **Daemon killed from outside** (SIGKILL, reboot): `ls` reports the stale
  socket as an error entry, cleans it up, and `ls --short` omits it. The pane
  ends up in the same ended state, with no record (status unknown): the
  local recorder, the terminal's session leader, gets the hangup, passes it
  to the shell and writes nothing; a reboot or a SIGKILL of the recorder
  leaves nothing either.
- **Respawn**: kills the old session (always: a pane that looks ended may
  still be alive, and a not-found kill is harmless), creates a new session
  with the same directory and location and the profile's current launch
  composed with the session's own options (`AppModel.launchForRespawn(of:)`;
  the old `launch` if the profile was deleted), and rebinds the pane to
  it. The old session ID is retired and its zmx log and exit file removed.
  Close Pane likewise always kills. The
  surface is fully reset first (RIS, scrollback cleared), so modes a dead
  program left on, such as the alternate screen or mouse reporting, do not
  carry over.
- **Disconnected**, remote: the ssh transport died. Same
  placeholder, titled Reconnecting…; Armadale also retries in the
  background with exponential backoff (1 s → 30 s, for up to 5 minutes)
  until the host answers, then re-attaches automatically (section 6).
- **Workspace › Respawn All Ended** exists for the morning‑after‑reboot case
  where every session is gone.

### Restore at launch

Every live restored session is attached after launch, so an agent that
finishes in a tab nobody has visited since the relaunch still raises
attention (section 10), and its status follows its program rather than the
launch listing. The registry holds a controller for every session from the
start (section 8); what each restored one gets:

- **Panes on screen** are started when shown, by their window's content
  controller after layout, at their laid-out size
  (`SessionRegistry.startIfNeeded`), as soon as their location's first
  listing has answered; a pane shown several times meanwhile still has one
  start. They jump the launch queue.
- **Every other restored session**, in sidebar order
  (`AppModel.sessionOrder`, closed workspaces included), once the app has
  opened its windows (`SessionRegistry.startLaunchPass()`, called by the
  app delegate right after it opens them) and its location's first
  listing has answered, by `LaunchAttachPlan` (`ArmadaleSessions`, pure,
  tested). Should the pass reach a pane on screen before its window has
  started it, that session is attached at its saved size and its first
  layout corrects it with at most one resize.
  - **alive with a saved size** (`Session.gridSize`, section 2): attached
    at that size. A session whose pane view was never made has its surface
    given that grid first (`TerminalSurface.setGridSize`, section 5), so
    the attach asks for the size the program already has and sends it no
    resize; when its pane is shown later and laid out at the same grid it
    gets none either, and exactly one when the laid-out grid differs. A
    terminal hosted in a pane view gets its grid only from that pane's
    layout: a session whose pane view exists (shown earlier, its tab not on
    screen now: after Retry, say) is attached at its terminal's current
    grid.
  - **alive without one** (a session saved by an older build, until it has
    been shown once): left unattached until its pane is first shown, so no
    program is resized on a guess. Its status is the listing's answer
    (section 1).
  - **gone**: marked ended through its controller with its recorded exit
    status, read for all of them at once, so the clean-exit rule ("Ended"
    above) applies as for a pane on screen.
  - **unknown** (the listing failed: a host that cannot be reached, a local
    listing that failed): attached if it has a saved size, which on an
    unreachable host ends Disconnected on the usual retry schedule (section
    6), never Session Ended; left alone otherwise.
- **Locally alive** means listed **or** with a socket in the runtime
  directory and no exit record (`ZmxRuntime.sessionsAliveWithoutListing()`,
  which the app hands the registry as `socketSessions`, read after the
  listing, which removes the stale socket of a killed daemon): the helper's listing
  leaves out a daemon that does not answer within about a second and still
  succeeds. **A session with an exit record has ended**, whatever its
  socket says: the recorder writes the record before the daemon ends, so
  the rule cannot depend on how long a dying daemon's socket lasts. The one
  local rule for "gone" is therefore: not listed, and no socket left after
  the listing or an exit record (`ZmxRuntime.isAliveWithoutListing`). It is
  used for every decision that ends or shows a session (the orphan reclaim
  and the file housekeeping count every socket instead, a deliberate
  exception: "Housekeeping" below): `LocalZmxBackend.exists` and so `resolveExit`, the
  driver's own checks inside create and attach (`ZmxSessionDriver.exists`,
  `isGone`: an attach whose client gives up never kills a session the rule
  keeps alive and never reports it missing), and the launch pass (the
  registry's `socketSessions`). A session the rule keeps alive whose client
  goes away is detached (reattached once, then Disconnected with
  Reconnect), never ended, never closed by the clean-exit rule and never
  respawned over. An attach to a stopped daemon succeeds at once (its
  client writes `ESC[2J` before it is answered) and shows nothing until the
  daemon runs again, which needs no click. A killed daemon's socket is
  removed by the listing, so it is gone. Closing such a session sends a
  kill its daemon may not answer: when a kill fails or is not answered (it
  times out) and the session's socket is still there afterwards, nothing
  is killed by pid, and one log line names the session and the kind of
  error, never its text (`os.Logger`, subsystem
  `com.tinylittleapps.armadale`, category `sessions`;
  `LocalZmxBackend.Configuration.onUnansweredKill`). The kill is not lost:
  the daemon keeps running with no pane only while it does not answer, and
  when it runs again it takes the kill and ends (seen live after
  `kill -CONT`: the helper then answers that the session is not found). Hosts have no such fallback: a daemon a host's
  listing leaves out is taken as gone.
- **Pacing** (`LaunchAttachQueue`, pure, tested): at most **4** local
  attaches in flight and **2** per host. Attaches made for panes on screen
  count against the same limit and go first; a pane shown while its
  session waits in the queue jumps it and is attached at once at its
  laid-out size. A local launch attach that ends Disconnected although the
  session exists (it missed the 2 s window for its client's first bytes)
  is tried once more after the local queue has drained; local controllers
  have no retry schedule of their own.
- **Hosts**: after a host's first listing (`HostListing`, kept with why it
  failed). **At most 6 of a host's sessions** are kept attached for panes
  nobody showed (`LaunchAttachPlan.maximumHiddenAttachedPerHost`): a hidden
  session is started only while fewer than 6 of its host's sessions have
  a client or are getting one (attached, attaching, retrying by
  themselves, or started), panes on screen and sessions the user started
  counted; the rest, in sidebar order, stay not attached until shown, like
  a session without a saved size. A pane the user shows always starts.
  Every client of a host shares one ssh connection, each attached session
  holds one of its sessions, and sshd allows 10 per connection by default
  (`MaxSessions`). Past it the shared connection refuses another session
  and ssh opens a connection of its own for that client or command, so
  an eleventh pane attaches and a close's kill still reaches the host,
  as long as the host lets a new connection in without the user (a key,
  an agent). Where it asks for a password each of those would need a
  sign-in; that case is not verified. Listed: as above, gone sessions'
  records read in one command.
  Unreachable: the attach attempt for sessions with a saved size, which
  leaves them Disconnected and retried, never ended. **Needs the user** (a
  sign-in, an unknown or changed host key, a refused key: a listing that
  fails with `authenticationFailed`): nothing is started for a pane not on
  screen, so no hidden pane sits at a password prompt; the host's sessions
  stay not attached (starting) until one of its panes is shown and signs
  in, and when any session of that host reaches it (connects, or its
  attach finds it gone; not an end the app causes by closing a pane or
  by End Sessions and Quit) the host is listed again and the
  rest follow the rule above. A hidden session never starts an
  interactive sign-in by itself (section 6). Editing a host's settings
  lists it again if it had been listed. A session whose host was removed is unavailable from the start.
  Automatic retries pause while a session's workspace window is closed,
  from the start for workspaces whose window was closed at the last quit
  (section 6).
- **Unavailable**: when the persistent runtime could not be set up,
  restored persistent sessions are unavailable from the start. Retry
  (`SessionRegistry.retryPersistence`) attaches the shown ones at once and
  runs the same pass for the rest once the new listing has answered.
- **Not attached**: what is left for a restored session without a client
  is one case: its runtime is unavailable, its host is unreachable,
  removed or waiting for the user, it is past its host's cap, it has no
  saved size yet, or its location has not answered yet. Its status is the listing's (section 1),
  and closing it, ending it at quit and Respawn All Ended go through its
  controller like any other (section 8).

### Environment handed to new sessions

`TERM=xterm-256color`, `COLORTERM=truecolor`, `TERM_PROGRAM=Armadale`,
`TERM_PROGRAM_VERSION`, `ARMADALE_SESSION_ID`, `LANG` (from the user's
locale, when unset), the user's login shell environment, plus profile
environment (merged last, so it wins). A session without a program runs
the login shell from the user database as a login shell (`argv[0]`
`-zsh`, plus `-l`). A
session with a program runs it as `$SHELL -l -c 'exec <program> <args…>'`,
so it is found on, and runs with, the login `PATH` rather than the app's
minimal launchd environment.

The base is the app's own environment, minus variables that describe
whatever Armadale itself was started from (`LaunchResolver.scrubbed`).
Removed by exact name: `ZMX_SESSION`, `ZMX_SESSION_PREFIX`,
`TERM_SESSION_ID`, `LC_TERMINAL`, `LC_TERMINAL_VERSION`, `VTE_VERSION`,
`WINDOWID`, `TMUX`, `TMUX_PANE`, `STY`, `ALACRITTY_WINDOW_ID`,
`ALACRITTY_SOCKET`, `ALACRITTY_LOG`, `TERMINFO`, `COLORFGBG`,
`XPC_SERVICE_NAME`, `SHLVL`, `OLDPWD`, `_`, `OS_ACTIVITY_DT_MODE`,
`NSUnbufferedIO`, and the markers of a Claude Code session Armadale was
started from: `CLAUDECODE`, `CLAUDE_PID`, `CLAUDE_CODE_CHILD_SESSION`,
`CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_EXECPATH`,
`CLAUDE_CODE_MESSAGING_SOCKET`, `CLAUDE_CODE_MESSAGING_TOKEN`,
`CLAUDE_CODE_SESSION_ATTENDED`, `CLAUDE_CODE_SESSION_ID`,
`CLAUDE_CODE_INVOKED_SKILLS`, `CLAUDE_EFFORT`, `AI_AGENT`, `TRACEPARENT`.
Removed by prefix: `DYLD_`, `__XPC_DYLD_`, `__XCODE_`, `ITERM_`, `KITTY_`,
`GHOSTTY_`, `WEZTERM_` and Armadale's own `ARMADALE_` (for example
`ARMADALE_STATE_DIR`).

Claude Code 2.1.292 sets the Claude Code markers for its own children.
With them, a `claude` in a pane takes itself for that session's child,
stops saving its transcript and gets its messaging token. The rule is
narrow: only names that identify the launching session, listed exactly. A
user's own configuration such as `ANTHROPIC_API_KEY`, `CLAUDE_CONFIG_DIR`
or `CLAUDE_CODE_USE_BEDROCK` is passed on.

`LANG` is set only when unset, as are `SHELL`, `HOME` and `PATH`
(`/usr/bin:/bin:/usr/sbin:/sbin`). The profile's variables are merged
after dropping any name `Profile.environmentNameProblem` refuses (empty,
containing `=`, or starting with `ARMADALE_` or `ZMX_`). Every `ZMX_*`
variable is removed again after the merge. `PWD` is set to the working
directory, and a working directory that no longer exists falls back to
the home directory. This is done by `LaunchResolver`. Because the
daemon inherits the cwd and environment of the **creating** client only,
later attaches cannot change them; zmx's tracked‑variable
mechanism keeps `SSH_AUTH_SOCK` current. zmx itself sets `ZMX_SESSION` inside
the child. The daemon also passes on the creating client's `ZMX_DIR` and
`ZMX_NO_DETACH_KEY=1`. None of them may reach the program: with them, a
user's own `zmx ls` or `zmx attach x` inside a pane would list Armadale's
private sessions or switch this one away. The program is therefore started
as `ctty-exec --unset ZMX_DIR --unset ZMX_NO_DETACH_KEY --unset ZMX_SESSION
--unset ZMX_SESSION_PREFIX --exit-file <runtime>/a-<id>.exit <program>
<argv0> …`, and the trampoline removes them before it starts the program
(`env | grep ZMX` in a pane prints nothing).

### Housekeeping

zmx writes one log per daemon to `ZMX_DIR/logs/<name>.log` plus a shared
`zmx.log`, at debug level, each truncated at 2 MB but never deleted. One
line of a session's log is read: a daemon that gets SIGTERM logs
`[<epoch seconds>] [info] (default): SIGTERM received, shutting down
gracefully session=a-<id>`, then `kill received` and `shutting down
daemon` (zmx 0.8.1). The helper's own kill logs `kill received` and
`shutting down daemon` with no SIGTERM line, and a program that ends logs
only `shutting down daemon`. `ZmxRuntime.lastTerminationSignal(for:)` gives the time of
the last such line, reading only the log's last 64 KB; the launch check
after a quit uses it (section 8, "Background App Activity"), and
`LocalZmxBackendTests` pins the wording against the bundled helper. At
launch Armadale removes log files whose session ID is neither alive nor
referenced by the model, where alive means listed by the probe and not
just ended by the reclaim, or with a socket in the runtime directory
(`ZmxRuntime.aliveForHousekeeping`: a stopped daemon is left out of a
listing that still succeeds, below), and during a run it removes a
session's log as soon as it kills or retires the session. Exit files
(`<runtime>/a-<id>.exit`, and a recorder's leftover `.exit.tmp`) are
treated the same way: removed when the session is closed or retired, and
at launch when their session is neither live nor referenced. On a host,
killing a session (close, respawn) removes its log and exit file there;
nothing else is collected on hosts, whose `~/.armadale` several Macs may
share.

The orphan reclaim (below) and this collection count every session whose
socket exists as alive, without the exit-record half of the rule that
decides whether a session has ended (section 4, "Restore at launch"). That
is deliberate: it errs towards alive, so a session with a record and a
leftover socket is spared by the reclaim and keeps its files for one more
launch.

At launch, once the live probe has answered, Armadale also ends live
sessions in its runtime directory that no saved session refers to (for
example one whose pane was closed while the runtime was unavailable).
Armadale only ever manages sessions it created, and this keeps to that:
the runtime directory is private to the app, and only `a-<id>` names are
listed. It never ends a session it cannot account for (`OrphanReclaimer`):

- A launch whose state did not load cleanly (no `state.json`, a first
  launch included; a damaged one; a recovery from either backup) starts
  its model with `sessionListIncomplete` set, and a file that loads
  cleanly but carries the flag counts as not clean. Such a launch ends
  nothing: `OrphanReclaimer.Plan` adds to the spared list every session no
  saved session refers to that is listed, or whose socket exists in the
  runtime directory (`ZmxRuntime.sessionsWithSockets()`): a stopped daemon
  (`kill -STOP`) is left out of a listing that still succeeds.
- A clean launch ends the listed sessions that are neither referenced nor
  spared. The spared list never shrinks by itself: it means "sessions the
  reclaim must never end, running or not", so a spared session one
  listing missed is not ended when a later listing shows it again. Ended
  sessions stay on it (a few bytes each).
- A kill that fails is left out of what was ended, is not spared because
  of it, and is tried again at the next launch that may reclaim.
- Either way the result goes through `AppModel.recordOrphanReclaim(spared:)`,
  which records the spared list and clears the flag; when that changed
  the model the app saves at once (otherwise there is nothing to save).
  The flag is saved set until then, so a file written by the unclean run
  before the probe answered (after the debounce, at most 2 s after its
  first change, or at quit) still holds the reclaim back at the next
  launch. If the probe fails or the persistent runtime is unavailable,
  nothing is recorded and the flag stays set.
- When the probe answers, one `state` log line says whether the reclaim
  was allowed or held back, how many sessions were live, how many it
  ended that no saved session refers to, and how many are recorded as
  spared and how many of those are running (listed, or with a socket).
  There is no such line when the probe fails or the runtime is
  unavailable.

Spared sessions are not shown anywhere; they keep running until their
programs exit. End Sessions and Quit leaves them alone: it ends the
sessions in the model, and the spared ones exist because a layout was
lost, so ending them silently would be the loss this rule prevents. The
log and exit file housekeeping above keeps the files of a spared session
while it is listed or its socket exists; one with neither has ended, and
its files are collected. A
spared session has no recorded runtime version: if the bundled helper's
version changes, `HelperInstaller.install(referencedZmxVersions:)` removes
the older helper copy (it only knows the model's sessions); the running
daemon is not affected (its executable stays open), and listing and
ending go through the current copy, which is not verified across helper
versions (section 13, "zmx maturity").

---

## 5. Terminal rendering: `TerminalSurface`

Rendering is behind a small `@MainActor` protocol so the engine can be swapped
without touching sessions or layout.

```swift
@MainActor protocol TerminalSurface: AnyObject {
    var view: NSView { get }
    var delegate: TerminalSurfaceDelegate? { get set }
    var gridSize: GridSize { get }                     // cols, rows, cell px
    func setGridSize(columns: Int, rows: Int)          // size the view to hold exactly that grid
    func feed(_ bytes: ArraySlice<UInt8>)              // process → screen
    func apply(_ appearance: TerminalAppearance)       // font, theme, cursor
    func clearScrollback()
    func scrollToBottom()
    func find(_ query: String, direction: FindDirection)
    var selectedText: String? { get }
    func screenSnapshot() -> [UInt8]                   // bytes that redraw the live screen on a fresh terminal
    func screenCapture() -> ScreenCapture?             // what is on view, to draw elsewhere in any theme
    func image(pixelsPerPoint scale: Double) -> CGImage? // a picture of a surface that is in no window
}

@MainActor protocol TerminalSurfaceDelegate: AnyObject {
    func surface(_ s: TerminalSurface, didInput bytes: [UInt8])
    func surface(_ s: TerminalSurface, didResize size: GridSize)
    func surface(_ s: TerminalSurface, didSetTitle title: String)
    func surface(_ s: TerminalSurface, didChangeDirectory url: URL)   // OSC 7
    func surfaceDidRingBell(_ s: TerminalSurface)
    func surface(_ s: TerminalSurface, didRequestClipboard op: ClipboardOp)
    func surface(_ s: TerminalSurface, didReceiveNotification title: String, body: String) // OSC 9/777
    func surface(_ s: TerminalSurface, didReportProgress report: TerminalProgress.Report) // OSC 9;4
    func surface(_ s: TerminalSurface, didActivateLink link: String)  // OSC 8 or detected URL
}
```

- `SwiftTermSurface` wraps SwiftTerm's `TerminalView` (not
  `LocalProcessTerminalView`): Armadale owns the PTY so the same process
  plumbing serves every renderer. SwiftTerm is imported with
  `@preconcurrency` and confined to the main actor by the adapter.
- A second implementation (libghostty, or a Metal grid renderer) only needs to
  satisfy the protocol. The renderer is chosen in Settings and applied to new
  surfaces; existing surfaces are rebuilt on the next attach.
  `SurfaceRegistry` (in `TerminalSurface`) holds `SurfaceFactory`s keyed by
  a persisted identifier (`swiftterm` is the only one and the default; an
  unknown identifier resolves to the default). The app's
  `SurfaceRegistry.standard` registers them, and `SessionRegistry` makes
  every new surface through the factory named by the `rendererID`
  preference. When that preference changes, each existing pane calls
  `SessionController.replaceSurfaceOnNextAttach(_:)` (the registry calls it
  directly for a controller whose surface was made but has no pane view
  yet, and records which renderer its surface has and which one is
  pending, so a pane view made later knows both and choosing the
  surface's own renderer again cancels the replacement; a surface
  installed for a session without a pane view takes the old surface's
  grid, so the reconnect or respawn that installs it does not resize the
  program; one whose surface was never made makes it with the new
  renderer);
  the controller swaps
  the surface at the start of its next connect (Respawn, Reconnect, an
  automatic reattach; a relaunch makes new surfaces anyway), before
  anything is fed to it or its size is taken, and tells its delegate, which
  puts the new view in the pane. A live terminal is never torn down, and an
  ended pane keeps showing its last screen until then. Choosing the pane's
  current renderer again cancels the replacement. `TerminalTheme` has an
  optional `selectionForeground` (from Ghostty themes); SwiftTerm cannot
  recolour selected text and ignores it.
- Surface views are owned by the session controller, not by the layout. Tab
  switches and pane moves reparent the view; they never recreate it, so no
  terminal state is lost and no replay is needed. The controller makes its
  surface the first time anything needs it (a pane view, a connect), so a
  session that is never attached or shown (an ended one in a tab nobody
  opens, one left until shown) costs no terminal; a pane view shows
  `controller.surface.view` and is told when it is replaced.
- `setGridSize(columns:rows:)` sizes the grid whether or not the view is in
  a window, by giving the view the size that holds exactly that grid at
  the current font (columns × cell width plus a legacy scroller's width,
  rows × cell height, plus half a point against rounding), and reports the
  change through `didResize` like any other, only when the grid differs.
  It is how a session whose pane is not on screen is attached at its saved
  size (section 4, "Restore at launch"). In `SwiftTermSurface` the cell is
  the one SwiftTerm measured when the font was set (snapped to the backing
  scale of the window or, outside one, the main screen) and does not
  change when the view enters a window, so a view sized this way keeps its
  grid in a window at the same size. SwiftTerm's own `resize(cols:rows:)`
  is not used: it leaves the frame alone and ends in a soft reset. SwiftTerm
  keeps at least 2 columns and 1 row. Tested in `SwiftTermSurfaceTests`
  (outside a window; entering a window at the same size reports nothing, a
  wider frame one change).
- **A pane's picture** is a capture drawn on a second terminal, not a
  copy of pixels. `screenCapture()` returns a `ScreenCapture`: the grid
  size, the cursor's row and the bytes that draw what is on view, where the
  user has scrolled to included. It feeds the terminal nothing, scrolls
  nothing and may be called in the middle of an escape sequence. A colour
  taken from the palette stays one, so `ScreenImageRenderer` can draw the
  capture in any theme and at any scale, on a surface of its own that is
  never on screen; another theme for the same capture only recolours it.
  During synchronized output (DEC 2026) there is no capture, since the
  terminal then holds half a frame: the overview keeps the picture it has,
  and the theme preview tries again after 20 ms. Both
  functions have a default that returns `nil`, for a renderer that has no
  pictures. The picture leaves out the selection, reverse video for the
  whole screen (DECSCNM, internal to SwiftTerm), images, and colours the
  program changed (OSC 4, 10, 11). The pane menu's theme preview, the
  sample in Settings and the Pane Overview (section 8) use it. It needs no
  Screen Recording permission.
- `screenSnapshot()` returns bytes that, fed to a fresh terminal of the
  same grid size, reproduce what the surface shows on its live screen: a
  pane recording starts with it (section 7, "Recording a pane"), so a
  program that redraws by moving the cursor relative to what is on screen
  (Claude Code, Codex, any full-screen program) plays back right. The
  view is scrolled to its live bottom first (a user who had scrolled back
  sees the bottom again, as typing does). The bytes reset the pen, enter
  the alternate screen (`?1049h`) when it is active, set reverse video
  (DECSCNM, `?5h`) when it is on, turn wraparound off, draw every row (a
  cursor position at the row's first non-blank cell, the full SGR of each
  run, then its text; a run of blank cells in the default pen is stepped
  over with one cursor move, `CSI n C`, or written as spaces when it is
  at most three cells and the pen is the default one; spaces with a
  background or an attribute, a status bar or a selection bar, are
  cells like any other and are written), and then set wraparound, the saved cursor (DECSC with the
  saved position and pen, when they are not the defaults), the scroll
  region (DECSTBM, when it is not the whole screen), origin mode, the
  cursor position (relative to the region under origin mode), the pen and,
  when hidden, the cursor's visibility (`?25l`). A cursor waiting to wrap
  (past the last column after a character written there, as a row drawn
  to the full width leaves it) is put there the same way: the last
  column's character (a wide one's first cell, with its combining marks)
  is written again with its SGR and wraparound on, so the program's next
  character lands on the next row in a player too. Colours are 256-colour
  indices (`38;5;n`, which SwiftTerm stores as it stores `30`–`37` and
  `90`–`97`) and true colour; the attributes are bold, dim, italic,
  underline with its style (`4:n`) and colour (`58`), blink, inverse,
  invisible and crossed out. Wide characters, emoji and combining marks
  are written as the cell holds them. Scrollback is not included.
  *How SwiftTermSurface gets at it, through SwiftTerm 1.99.0's public API
  only*: `TerminalView` keeps its `Terminal` internal, and the terminal
  keeps cursor visibility, origin mode, wraparound and the pen's style
  behind internal properties. The surface's view is a `TerminalView`
  subclass (`SnapshotTerminalView`) that overrides the `open` method
  `send(source:data:)`, through which the terminal hands every answer to
  a query to its view: for one call it feeds DECRQM for modes 25, 6, 7
  and 5 (`CSI ? n $ p`), keeps the answers from the program, and at the
  first answer reads the screen with the `Terminal` it is handed
  (`getLine`, `CharData`'s text, width and `Attribute`, `buffer.scrollTop`,
  `scrollBottom`, `savedX`, `savedY` and `savedAttr`, `getCursorLocation`,
  `isCurrentBufferAlternate`, `currentAttribute`, all public). SwiftTerm
  parses and answers on the thread that feeds it, the main actor, so the
  answers come back inside the call; the one asynchronous hop, to the
  view's own delegate, is in the base `send` the override skips. The
  queries are only ever fed between sequences: a recording waits for that
  point (section 7). Tested by round trips in
  `ScreenSnapshotTests` (`SwiftTermSurfaceTests`): a screen with colours,
  attributes, wide characters, emoji, combining marks, erased cells with a
  background, a pen not yet used and a hidden cursor away from home; the
  alternate screen with a scroll region, origin mode and wraparound off;
  a shell prompt over scrollback; a row drawn to the full width, a wide
  character and a combining mark in the last column, each with the
  cursor waiting to wrap and followed by more output; reverse video and a
  saved cursor restored afterwards; a view scrolled back. Each is fed to
  a second surface and compared cell by cell (text, width, attribute),
  with the cursor, the alternate screen, the region, the pen, the saved
  cursor and the modes, and no answer reaches the program, also after a
  later turn of the main queue. What it does not capture is in section
  13, "Recording a pane".

---

## 6. Remote hosts

A session with `.remote(host)` location uses the same zmx model on the host.
`SSHTransport`, `RemoteDeployer` and `RemoteZmxBackend` in
`ArmadaleSessions` implement it; the zmx session protocol of section 4
(create's double attach, attach-only through the sentinel, `ls --short`,
`kill`) lives in one `ZmxSessionDriver`, parameterised by a `ZmxEndpoint`
("how to spawn a client", "how to run a control command"), which
`LocalZmxBackend` and `RemoteZmxBackend` both use.

- **Transport** (`SSHTransport` protocol; `OpenSSHTransport` runs the
  system's `/usr/bin/ssh`, tests use scripted and loopback fakes). Every
  invocation for a host gets `-o ControlMaster=auto -o ControlPersist=600
  -o ControlPath="<dir>/<token>" -o ConnectTimeout=10
  -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o LogLevel=ERROR`,
  plus `-F <config>`, `-p <port>`, `-i <identity>` when the host sets them,
  then `--` and the destination (so a destination can never be read as an
  option; one starting with `-` is refused anyway). A destination may be an
  `ssh_config` alias; the user's own config, keys and agent apply
  (`SSH_AUTH_SOCK` is kept, `ZMX_*` and the variables scrubbed for
  sessions are removed from ssh's environment, `TERM=xterm-256color`).
  `Host.sshConfigFile` replaces the user's config (`ssh -F`), e.g. the file
  `limactl show-ssh --format=config` writes for a Lima VM. The only place
  Armadale reads the user's own ssh configuration is the New Session
  dialog's New Host…, which offers its `Host` aliases while a destination
  is typed (`SSHConfigAliases` in `ArmadaleCore`, section 8, "New
  sessions"); it never runs `ssh -G` and connects nowhere to do so.
  `LogLevel=ERROR` matters for interactive clients: without it ssh prints
  "Shared connection to … closed." on the pane's terminal after zmx's
  final reset sequence, which the output filter would then no longer find.
- **ControlPath** lives in the runtime directory: `<state dir>/run/ssh/`,
  or `/tmp/armadale-<uid>/ssh/` when that is too long. ssh binds a new
  master's socket at the ControlPath plus `.` and 16 random characters
  before renaming it, so the path must stay ≤ 86 bytes. ssh's own `%C`
  (40 hex characters) does not fit under the default state directory
  (`~/Library/Application Support/Armadale/run/ssh` is 57 bytes for a
  five-letter user name), so the socket is named by a 16-hex-character
  token: SHA-256 of destination, port, identity and config file. Editing
  any of them therefore never reuses another connection. With the default
  state directory the ControlPath is 74 bytes.
- **Control commands** (`test -x`, `uname`, `ls`, `kill`, uploads) run
  `ssh -T -o BatchMode=yes …` through `CommandRunner` (stdin `/dev/null`, or
  a pipe for uploads with SIGPIPE off; stdout and stderr captured; 30 s
  limit, 180 s for uploads; a timeout counts as unreachable). The first one
  leaves a master behind, so later commands and the interactive clients
  multiplex over one connection per host. Every remote command is a
  single-line `/bin/sh` script (`exec /bin/sh -c '<script>'`, statements
  joined with `;`), so it means the same whatever the user's login shell
  is: sshd hands the command line to that shell, and csh-family shells
  reject a newline inside quotes (a test parses every command line with
  `/bin/tcsh`, `/bin/sh` and `/bin/zsh`, and the loopback suite runs a whole
  session with tcsh as the login shell). `~/…` becomes `"$HOME"/…`. ssh's
  own failures are exit status 255: `SSHFailure` tells *unreachable*
  (refused, timed out, lost) from *needs interaction* (an unknown host key,
  a rejected or locked key) and *refused* (a changed host key, too many
  authentication failures).
- **Deployment** (`RemoteDeployer`, one per host). Before every create or
  attach, one round trip over the shared connection: `uname -sm` and the
  size (`wc -c`) of `<dir>/bin/zmx-<ver>` if it is an executable file. If it
  is missing or not exactly the size of the bundled binary for that
  platform (a truncated or foreign copy), it is deployed again. Deploying:
  `uname -sm` and `$HOME`; the platform is
  mapped to `linux-aarch64`, `linux-x86_64`, `macos-aarch64` or
  `macos-x86_64` (the spellings `Linux arm64`, `Linux amd64` and `Darwin
  aarch64` are accepted too); the bundled
  binary is `Contents/Resources/remote/zmx-<platform>` for Linux and the
  universal `Contents/Helpers/zmx` for macOS (`HelperLocator.remoteZmx`,
  falling back to `Vendor/zmx/<platform>/zmx` in the source tree); it is
  uploaded into a temporary file next to its final path (a rename puts it
  in place: Linux refuses to write over a running binary), and the
  **temporary file is checked before the rename**: its size must equal the
  bundled binary's (`[ $(wc -c < tmp) -eq N ]`), and where the host has
  `sha256sum` or `shasum -a 256` its SHA-256 must equal the bundled
  binary's. Otherwise it is removed and the upload fails (exit 5 or 6;
  "damaged on its way", retried at the next connection). This matters
  because a dropped link (or the 180 s upload limit killing ssh) gives the
  remote `cat` an early EOF and it succeeds, so without the check a
  truncated prefix could be installed and pass `test -x`.
  "Integrity" here means *matches the bundled binary*, which the build
  verified against `scripts/zmx.lock`. A host with neither hash tool gets a
  size check only; the upload prints a marker, `RemoteDeployment.hashVerified`
  is false and the app logs it. After the rename the helper must run
  (`zmx version` prints `zmx\t\t0.8.1` and its socket and log
  directories); one that does not is removed (the helper's own output goes
  to the log, not to the user). Directories are created with `umask 077`
  (so Armadale's own folders are 0700); no existing directory's
  permissions are ever changed. Concurrent checks share one deploy. The
  default directory is `~/.armadale` (`Host.remoteDirectory`): it must be a
  folder of Armadale's own, `~/…` or absolute and at least two levels deep,
  without `.` or `..` (`~`, `/` and `/opt` are refused, by the model and
  again by the deployer). Older helper versions on the host are never
  removed (several Macs may share the directory).
- **Not persistent**: another system or architecture, a directory that
  cannot be written, a helper that cannot run there, a home so long that
  `<dir>/run/a-<id>` would not fit a socket path, or a bundle without that
  platform's binary throw `BackendError.notPersistent(reason:)`. A *create*
  then falls back to a plain `ssh -tt <host> -- <session script>` in the
  pane (not `EphemeralBackend`, which is local): the handle carries a
  `persistenceNote`, the tab's host badge turns orange with that note, and
  the window subtitle shows the "Sessions won’t survive quitting"
  warning. Such a session records no runtime version, so after a relaunch it
  is shown as ended at once.
- **Interactive attach**: `ssh -tt … -- <dest> "exec /bin/sh -c 'unset
  ZMX_SESSION ZMX_SESSION_PREFIX; exec env ZMX_DIR=<dir>/run
  ZMX_NO_DETACH_KEY=1 <dir>/bin/zmx-<ver> attach a-<id> <program…>'"`,
  spawned on the pane's PTY through `ctty-exec` with argv[0] `ssh`, exactly
  like a local client, so resizes reach it and prompts appear in the pane.
  Over ssh the driver waits longer: 15 s for a creating client, 10 s for
  an attaching one, and the first client stays 250 ms after it attached
  (locally 5 s, 2 s and 150 ms).
  The attach-only sentinel is `true` (from the host's `PATH`). The program a
  create starts is `/bin/sh -c <script>`: unset `ZMX_*`, `cd` to the
  working directory (checked with `test -d` before the create; home if it
  is missing), export `TERM`, `COLORTERM`, `TERM_PROGRAM(_VERSION)`,
  `ARMADALE_SESSION_ID`, `LANG=C.UTF-8` if unset and the profile's
  variables (those a POSIX shell can export; others are dropped), then
  `exec "$SHELL" -l`, or `exec "$SHELL" -l -c 'exec <program> <args…>'`
  for a profile with a program, as locally (`-c` without `-l` for csh and
  tcsh). *Exit recorder:* in a
  zmx session the script does not `exec` the shell; it runs `trap : INT
  QUIT TSTP`, then the shell (or `$SHELL -l -c 'exec <program> …'`) as its
  child, then `s=$?; f=<dir>/run/a-<id>.exit; { printf '%s\n' "$s" >
  "$f.tmp" && mv -f "$f.tmp" "$f"; } 2>/dev/null; exit "$s"`. Trapped,
  not ignored: a trapped signal is reset to its default action in the
  child, so ^C, ^\ and ^Z still reach the shell and its jobs, while the
  script, waiting for a foreground child, cannot be ended or stopped by
  them (a bare program stays in the script's process group, which is the
  terminal's foreground group). `$?` after a death by signal N is 128 + N
  in POSIX shells. SIGHUP keeps its default action: zmx's kill (SIGHUP to
  its child) ends the script, the terminal's hangup then ends the shell,
  and nothing is recorded, which only matters for sessions Armadale is
  ending anyway. Remotely a `sh` script rather than `ctty-exec` because the
  helper is a macOS binary; a script needs nothing deployed. The plain-ssh
  fallback still `exec`s (ssh's own exit status is the shell's). The app
  reads 128 and above as a death by signal (section 4, Ended). Output over
  ssh may start with text that is not zmx's (an ssh warning, a noisy remote
  rc file), so the remote classification skips whole lines: zmx's output is
  only looked for at the start of the stream or of a line, and an attach is
  only zmx's full `ESC[2J ESC[H` there (zmx writes exactly that, after
  `session "…" created\r\n` for a new session), never an `ESC[2J` in the
  middle of other text. User-visible failures never quote the helper's
  own output (which names its paths); it goes to the log. The flood
  mitigation of section 7 does not apply: the local process is ssh, which
  does not grow; the backlog builds up in the zmx client on the host, out
  of reach.
- **Prompts**: when a BatchMode control command fails for a reason a
  prompt might fix (an unknown host key; "Permission denied", which is also
  what a key locked by a passphrase gives), the backend starts an
  interactive `ssh -tt … -- <dest> exit 0` on the pane's PTY and watches
  its output for up to 10 s. Only a real question (`password:`,
  `passphrase`, "Are you sure you want to continue connecting", `(yes/no`,
  "verification code", "one-time password", "PIN for"; matched without
  regard to case) starts a sign-in: the backend returns a
  `SignInClient`, the user answers in the pane, the sign-in becomes the
  master and stays up (`ControlPersist`), and the session is deployed,
  created or attached over it, with the same handle carrying on as that
  client (output relayed on demand, so backpressure still holds). The user
  has 120 s; then the sign-in is ended. A sign-in that fails (a wrong
  password), times out or is abandoned ends the handle with a
  `connectionFailure`: the controller shows ssh's last line as
  Disconnected, does not ask whether the session exists and does **not**
  retry by itself. An interactive ssh that asks nothing (a rejected key)
  and a refusal (a changed host key: no interactive ssh is even started)
  are `BackendError.authenticationFailed`: Disconnected with ssh's message,
  Reconnect Now, no automatic retries. Test Connection in Settings cannot
  answer prompts and says to open a tab.
- **Exit resolution** is the local rule: when a client goes away the
  backend asks `exists` (an `ls` over ssh). Only a host that answers
  without the session ends it; an unreachable host means `.detached`. An
  ended session's record is then read with one more command over the
  shared connection (`cd <dir>/run; for n in a-<id> …; do test -f "$n.exit"
  && print it; done`, which also serves several sessions at once after a
  host's first listing); a host that cannot be asked gives no status.
- **Disconnected and reconnect.** A create or attach that cannot reach the
  host throws `BackendError.unreachable(message)`; the controller shows
  Disconnected with ssh's message and does not ask `exists` (it would
  only time out again). Remote controllers have a `ReconnectSchedule`
  (pure, tested): retries after 1 s, 2 s, 4 s, 8 s, 16 s and then every
  30 s, no attempt starting more than 5 minutes after the loss (13
  attempts). Retries are quiet: the pane keeps the placeholder, titled
  **Reconnecting…** with a spinner, ssh's message, **Close Pane** and
  **Reconnect Now**; the glyph stays ⚠ disconnected. Reconnect Now stops
  the loop and tries at once, after waiting for an attempt that is still
  under way (never two connects at once); if it fails as unreachable the
  schedule starts over. Close and Respawn stop it, and so does closing the
  pane's window (retries resume when it is opened again). Authentication
  failures are never retried by themselves (above). An ssh client that exits
  255 before zmx showed anything is unreachable, not a runtime failure.
  When the budget runs out the pane is plain
  Disconnected with Reconnect. A create that never reached the host is
  retried as a create (nothing was created); everything else as an attach.
  A dropped ssh client with the host still reachable (e.g. `pkill -f 'ssh
  -tt'`) is resolved as detached and reattached at once, to the same shell.
  **A session whose pane has not been shown in this run never starts an
  interactive sign-in by itself**: before each of its automatic retries
  connects, the registry asks the host for its listing in batch mode
  (`SessionController.retryPreflight`, `SessionRegistry.retryPreflight`).
  Unreachable: the retry waits for the next one on the schedule. Needs the
  user: retrying stops, the pane stays Disconnected with ssh's message
  (Reconnect, or showing the pane, may prompt: when its pane is first
  shown it reconnects once by itself), and the host waits for a sign-in;
  when a session of it next reaches the host, the host is listed again and
  such sessions reconnect (within the cap of section 4). The answer is
  judged when it arrives: a session whose pane was shown while the host
  was being asked connects as a shown pane does. The mark that it waits
  for the user stays until it connects, is closed or is respawned, so one
  the host's pass leaves out at the cap still reconnects when shown.
  Answered: the retry connects. A pane shown in this run retries on the
  schedule without asking first and may prompt, being on screen to answer
  it.
- **Sessions on hosts in the app** (`SessionRegistry`): one
  `RemoteZmxBackend` per host, made on first use and replaced when the
  host's settings change. Every controller of that host switches to the new
  one at once; an attached client keeps its working connection, and its
  next reattach, Reconnect or retry uses the new settings (and the host is
  listed again if it had been listed). At launch each host referenced by a restored session is
  listed (`ls --short`) in the background, and the answer is kept with why
  a listing failed (`HostListing`: live, unreachable, needs the user);
  until it answers its sessions show as starting, never ended, and
  attaching them waits for that answer only. What the answer then does to
  sessions whose panes are not shown is section 4, "Restore at launch"; a
  shown pane attaches whatever it says (on a host that needs the user the
  sign-in then happens in that pane). A host that does not answer leaves
  them attaching → disconnected → retried. Respawn All Ended
  lists each host again first and leaves every session on a host that does
  not answer alone. Remote orphans are not reclaimed (several Macs may
  share a host's `~/.armadale`). Closing a pane on an unreachable host
  kills nothing on the host; the session stays there until its program
  exits.
- **Removed hosts**: a removed host's sessions stay in their panes and are
  unavailable, with a "Host removed" placeholder (Close Pane only; closing
  asks first and leaves the session running on the host), never killed.
  An attached client is hung up at once (the session keeps running on the
  host) and every controller of the host's sessions, attached or not, gets
  an `UnavailableBackend`, which refuses to create or attach and whose kill
  does nothing, so a later close ends nothing on the host. The registry
  does the same at once, without waiting for its observation of the
  hosts, when a session on a removed host is shown, started, closed or
  ended (`makeUnavailableIfHostRemoved`), and status shows it unavailable
  from the moment the host is gone.

## 7. Process plumbing (`ArmadaleSessions`)

- `PTYProcess`: a PTY pair opened by hand (below), then `posix_spawn` of
  the **`ctty-exec` trampoline** with `POSIX_SPAWN_SETSID |
  POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK |
  POSIX_SPAWN_SETSIGDEF`, a file‑action `open` of the slave device onto
  fd 0, `dup2` to 1 and 2, and `addchdir` (the `_np` variant is deprecated
  from macOS 26) for the working directory. The trampoline calls
  `ioctl(0, TIOCSCTTY)` and `execv`s the real program.
  This is required: on macOS 27, `posix_spawn` with `SETSID` and an open of
  the slave does **not** give the child a controlling terminal (bash hides
  the bug by acquiring the tty itself, zsh and bare programs do not).
  Without a controlling terminal the zmx client never receives SIGWINCH
  and resizes are silently lost. `forkpty` works too and remains the
  fallback, but `posix_spawn` keeps fd hygiene and signal reset in the
  kernel and runs no Swift after a fork in a multithreaded app.
- The parent keeps the slave fd open until `posix_spawn` returns; closing it
  earlier resets the tty and the child reads a 0×0 window size.
- The PTY pair is opened with `O_CLOEXEC | O_NOCTTY` on the `open` calls
  themselves (`/dev/ptmx`, `grantpt`, `unlockpt`, `ptsname_r`), not
  `openpty()` followed by `fcntl`. A `Process` launched concurrently
  elsewhere in the app therefore cannot inherit the master, and the app
  never acquires the terminal itself.
- **Exit recorder** (`ctty-exec --exit-file <path>`; section 4, Ended).
  Instead of `execv` it `posix_spawn`s the program with
  the same path, argv (argv[0] included) and environment, with the
  original signal mask (`SETSIGMASK`), and stays as its parent: it ignores
  SIGINT, SIGQUIT, SIGTSTP, SIGTTIN and SIGTTOU (it never touches the
  terminal), and the program gets back the default action of each of
  those that was not already ignored when the recorder started
  (`SETSIGDEF` for exactly those, read with `sigaction`), so dispositions
  are what an exec would have passed on. It blocks SIGHUP, SIGTERM and
  SIGCHLD and takes them with `sigwait` (no signal handlers run, no fork in
  Swift), passes SIGHUP and SIGTERM on once: to the program's process
  group when that group is not the recorder's own (and to the program
  itself as well when the program does not lead that group), else to the
  program alone; it reaps the program, writes the record to `<path>`
  (temporary file, rename; `N` for a normal exit, `signal N` for a death
  by signal N; a program that cannot be started as 127), unless it has
  passed a signal on, and exits with the status (128 + N after a signal).
  Chosen over a `sh` wrapper locally because it keeps argv[0] exactly as
  before without relying on `exec -a`, and starts no shell around a
  program. Job control is unaffected, on real PTYs
  (`ExitRecorderTests`, and through zmx in `LocalZmxBackendTests`): an
  interactive zsh under it leads its own process group, which is the
  terminal's foreground group; ^C interrupts `sleep 30` and the shell lives
  on (`$?` 130); ^Z stops a job; a bare program in the recorder's group
  dies of ^C and the recorder records 130; a resize reaches the program as
  SIGWINCH; SIGHUP to the recorder (what `zmx kill` sends) reaches an
  interactive shell once and ends a bare program, and nothing is recorded;
  `exit 3` (3), `exit 137` (137), `kill -9 $$` (`signal 9`) and `exit` (0)
  are recorded; a signal ignored before the recorder started stays ignored
  in the program. On macOS a terminal's hangup signals only the session
  leader, which is the recorder, which is why it passes SIGHUP on. Cost:
  one more small process per local session.
- `ctty-exec` is signed with no entitlements at all
  (`CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`, `ENTITLEMENTS_REQUIRED = NO`).
  Xcode would otherwise add `com.apple.application-identifier`, a restricted
  entitlement that, without a provisioning profile, can stop the helper
  from launching under Developer ID. Release builds keep the
  hardened-runtime flag.
- `HelperLocator` finds `ctty-exec` via `$ARMADALE_CTTY_EXEC`, then
  `Contents/Helpers/` of the main bundle, then next to the running `.xctest`
  bundle (SwiftPM and Xcode build the executable there for package tests).
- Only fds 0–2 reach the child (`CLOEXEC_DEFAULT`). This matters because the
  zmx daemon only closes inherited fds 3–63.
- Output is read with a `DispatchSource` on the non-blocking master fd into
  a 64 KB buffer and delivered as an `AsyncStream<[UInt8]>` of batches of at
  most 64 KB. Delivery is throttled rather than debounced: the first bytes
  after a quiet period go out at once, so echo is never delayed, and within
  16 ms of the previous batch more output waits until the 16 ms are up or
  64 KB have accumulated. The stream is pull-based. At 256 KB of
  undelivered output the read source is suspended, so the kernel's PTY
  buffer fills and the child blocks, as it would on any slow terminal; it
  resumes once the consumer has taken the backlog below 128 KB. A
  full 64 KB batch is handed over at once, whatever the interval. Under a
  flood (`yes`, a million-line `seq`) the main actor is therefore busy;
  the consumer yields after every batch (while output keeps coming, the
  stream hands over the next batch without ever suspending, so without the
  yield it would hold the main actor for the whole flood). For an
  **ephemeral** session, memory stays bounded by the backpressure: the
  child blocks. A hard limit of one batch per 16 ms is not used: it would
  cap output at about 4 MB/s.
- **zmx floods.** Backpressure cannot reach a program inside a persistent
  session: zmx 0.8.1's client copies everything the daemon sends into an
  unbounded stdout buffer (`loop.zig`), so a pane that falls behind only
  grows that client. When the session client's buffered backlog grows past
  ~16 MB, Armadale drops that client and reattaches to a bounded snapshot
  (10,000 scrollback lines plus the screen), so output produced in that
  window is skipped. This only happens when the renderer is genuinely far
  behind, not on fast output that is being rendered.
  The backlog is measured directly as the client process's memory
  footprint (`proc_pid_rusage`, `ri_phys_footprint`), sampled off the main
  actor every 500 ms while attached, after a 1 s grace period following
  each attach; two consecutive samples over the limit trigger the
  reattach. There is no rate or "consumer behind" heuristic: a rate
  threshold misfires on fast output that renders fine (a 30 fps
  full-screen redraw). 16 MB sits well above a client that keeps up
  (about 1.4 MB) and well below what one that falls behind reaches within
  a second (about 35 MB), so it triggers reliably without touching normal
  output. The ephemeral backend needs none of this: there the child
  blocks, as on any slow terminal.
- The stream finishes at EOF/EIO. If a leftover background job keeps the
  terminal open after the process exits, it finishes 100 ms after the exit
  instead, and the master is closed.
- Input and resizes go through a serial queue in call order.
  `ProcessHandle.write` and `resize` are synchronous enqueue calls rather
  than `async`, because separate tasks calling async methods could reorder
  keystrokes. Partial writes and `EAGAIN` are retried without blocking reads.
  Process exit is observed with `DispatchSource.makeProcessSource(.exit)`
  and `waitpid`. For zmx clients the exit status is meaningless (always 0);
  the session state is decided by `exists(id)` afterwards.
- `terminate()` sends SIGHUP to the child, its process group and the
  terminal's foreground job, sends SIGKILL to the same set if anything is
  still running 2 s later, then closes the master. Signals are only sent
  before the child is reaped, on the same queue that reaps it, so a reused
  pid is never signalled.
- Dropping a `PTYProcess` closes the master and also sends SIGHUP itself.
  The kernel's hangup on master close only reaches a child that has already
  acquired the terminal, and one dropped right after spawn may not have done
  so yet. The child is still reaped when it exits, so neither fds nor
  zombies leak.
- `PTYProcess` is Sendable with all mutable state in
  `Synchronization.Mutex`, and uses no `nonisolated(unsafe)` or
  `@unchecked Sendable`.
- One‑shot commands (`zmx ls`, `kill`, ssh control) go through an
  `actor CommandRunner` built on `Process` with async `run() -> (status,
  stdout, stderr)` and a timeout. It can feed stdin from a pipe (uploads),
  with `F_SETNOSIGPIPE` so a command that exits early cannot kill the app.
- `SessionController` (`@MainActor`) is the per‑session glue: owns the
  surface (made on first use: section 5), the `ProcessHandle`, the state
  machine, and forwards title / cwd / bell / notifications through a
  delegate (the registry, which records
  them in `AppModel` and passes bells and notifications to the app's
  `AttentionCenter`; attention is kept there, per session, not in the
  controller, so it outlives views and needs the app's focus). An optional
  `OutputFilter`, made fresh for each attach, rewrites output before it
  reaches the surface. It is the identity for ephemeral sessions; zmx uses
  it to strip the RIS sequence at end of stream. The filter's `finish()`
  runs exactly once per attach, however the session ends. The session ends
  when the process has exited and its output has drained, or 500 ms after
  the exit if the stream stays open.
- **Sizes given to the PTY.** A connect gives the client the surface's
  grid (`currentPTYSize()`: columns and rows, and the text area in pixels
  at the window's backing scale, or the main screen's outside a window).
  After the connect, and on every resize the surface reports, a size is
  sent only when its columns or rows differ from the last one given
  (`appliedSize`): a different pixel size alone (another backing scale)
  would reach the program as a SIGWINCH for nothing (section 4). Each size
  given is reported to the delegate (`didApplySize`), which records it as
  the session's last grid size (`Session.gridSize`, section 8). So the
  pixel size the program has can be stale: a session attached while its
  pane was not on screen (at the main screen's scale) and first shown on a
  screen of another scale keeps the old pixel size until its grid next
  changes; re-sending it alone would cost the program a SIGWINCH
  (accepted).
- `respawn()` is not re-entrant: a second call while one is in progress
  does nothing, so a double click cannot retire one session twice. A
  connect that `close()` or `respawn()` overtakes is killed in the backend
  when it completes, not just disconnected, so no daemon is left
  unreferenced.
- ⌘K clears the surface's scrollback and sends ^L to the program, the
  conventional redraw key. A shell clears and redraws its own prompt, so
  its idea of the cursor stays correct. An ended pane is cleared locally.
- **One feed path.** Everything a controller shows on its surface goes
  through one private method (`SessionController.feedSurface`): the
  output pump, the reset before an attach's replay and a respawn
  (`resetSurface`, RIS), the output filter's tail (`finishFilter`), and
  ⌘K on an ended session. That method also hands the bytes to a running
  recording, so a recording holds exactly what the pane showed.

### Recording a pane

A pane can be recorded to a file (section 8, "Recording a pane", has the
menu, the save sheet and what the pane shows). The format is asciicast
v2, the asciinema `.cast` format that `asciinema play` and SwiftTerm's
`termcast playback` read; Armadale writes it itself (`Asciicast`,
`UTF8StreamDecoder`, `RecordingFileWriter`, `PaneRecording`,
`TerminalStreamTracker` in `ArmadaleSessions`).

- **The file.** The first line is the header, one JSON object with its
  keys in this order: `{"version":2,"width":<columns>,"height":<rows>,
  "timestamp":<Unix seconds, whole>,"title":<the pane's title>,"env":
  {"TERM":"xterm-256color"}}`. Then one event per line, a JSON array:
  `[<seconds>, "o", "<text>"]` for output and `[<seconds>, "r",
  "<COLS>x<ROWS>"]` for a resize. Seconds are since the start, from a
  monotonic clock (`ContinuousClock`), written with six decimals, and
  never go backwards. Every line ends in a newline and holds no other:
  every control character (C0, DEL and C1) and U+2028 and U+2029 (which
  termcast's player splits lines on) are escaped in JSON, so are `"` and
  `\`; the rest is written as UTF-8. Each line is written whole or not at
  all (below), so the file is playable at every moment.
- **Output only.** There is never an `"i"` (input) event or anything
  taken from keystrokes: a typed password does not echo, and so never
  reaches a file. Only what the surface is fed is recorded.
- **Where the stream stands.** Every byte the surface is fed also goes
  through a `TerminalStreamTracker`, recording or not: a copy of SwiftTerm
  1.99.0's parser framing (its transition table, built the same way, and
  the parse loop's runs of text and of string payload; the type's comment
  lists what was copied), which says whether the stream is *between
  sequences*: in the ground state with no UTF-8 character half written.
  It costs about 2 µs per kilobyte of colourful output in an optimized
  build (31 µs in a Debug build; `TerminalStreamTrackerTests` prints it).
- **The start.** When Record is confirmed with the session attached and
  the stream between sequences, the recording starts at once. It may also
  be confirmed while a session attached in this run is being attached
  again (a flood reattach, the automatic reattach after a lost client, a
  reconnect's attach or an automatic retry under way); it is then pending
  and starts at the reset that attach feeds, so the file holds the
  snapshot and then the helper's replay. If that attach finds the session
  gone, the recording ends with its header alone; if it ends
  disconnected, the recording stays pending, as through any disconnect.
  Otherwise, inside a sequence, it is *pending* too:
  the file is created (so a file that cannot be made is told at once),
  the pane shows as recorded (`recording` is set,
  `isRecordingPending` true), nothing is written, and it starts at the
  first point between sequences in the output that follows: that batch
  is fed to the surface up to that point without being recorded, the
  snapshot is taken there, the header and the first frame are written,
  and the rest of the batch is fed and recorded. There is no timeout. A
  recording that ends while still pending writes its header alone, with
  the grid size of that moment, and no snapshot. So the snapshot's
  queries (section 5) never land inside a sequence the program left
  unfinished, and the recording never begins with a sequence's tail or
  half a character.
- **The first event**, at time 0, is the surface's `screenSnapshot()`
  (section 5), so a recording started in the middle of a session starts
  from what the pane shows, not from a blank screen.
- **What is recorded**: every batch the surface is fed (the single feed
  path above), as text. Bytes are decoded as UTF-8 across batches: an
  incomplete sequence at the end of a batch (at most three bytes) is held
  for the next event, bytes that are not UTF-8 become U+FFFD, and what is
  held is written when the recording ends. So a reset and the replay that
  follows a reattach (the automatic one, the flood reattach, a reconnect,
  a Retry) are in the recording: such a replay puts the session's
  replayed screen and scrollback into the file, as the pane shows them.
  The grid size given to the program (`appliedSize`: at every attach and
  every resize that changes it) is an `"r"` event whenever it differs
  from the last one recorded; the header's size is the surface's grid
  when the recording starts.
- **Writing.** The main actor hands `RecordingFileWriter` raw bytes and
  their times; decoding, escaping and writing happen on a serial dispatch
  queue of its own, off the main actor and in order. **Backlog cap**: more
  than 32 MB handed over and not yet written (a disk or a network volume
  that does not keep up) ends the recording as a failure. **Whole lines
  only**: the writer keeps the file's length at the end of the last whole
  line, and a write that fails or is cut short is truncated back to it.
  The file is created (or emptied) with `open(O_CREAT | O_TRUNC |
  O_CLOEXEC)`, mode 0644; when that fails, the start throws
  (`RecordingError.cannotCreateFile`, with the system's reason) before
  any recording state exists. A failure (a write error, a full disk, the
  cap) closes the file, drops what follows and is reported once
  (`failures`): the controller ends the recording and tells its delegate
  (`recordingDidFail`), and the app says so (section 8).
- **Lifetime** (`SessionController.startRecording(to:title:)`,
  `stopRecording()`, `stopRecordingNow(until:)`, `recording`, observed;
  `recordingWriter`, the writer of the running or last recording). One
  recording per pane at a time: a start while one runs throws
  `alreadyRecording`, and a start with no live terminal throws a reason
  that is true (`recordingRefusal`, which `canStartRecording` follows):
  `sessionEnded` ("There is nothing to record: the session has ended.")
  for an ended or closed session, `notConnected` ("…: the session is not
  connected right now.") for one disconnected or unavailable with no
  attach under way, or detached after having been attached, and
  `stillStarting` ("There is nothing to record yet: the session is still
  starting.") while its first attach has not finished (a respawn's new
  session counts as new). A
  recording ends when the user stops it, when its session ends (the state
  becomes ended, after the filter's tail is fed), when its pane is closed
  (`close()`), when the session is respawned (`respawn()`, before the
  reset: the fresh session is not recorded), when the session can no
  longer be reached (its host removed: `detachAsUnavailable`; a
  disconnected pane becoming unavailable: `markUnavailable`), and when
  Armadale quits. None starts while a respawn is under way (the old
  session's state can still read attached while it is killed, and the
  recording would run on into the fresh session): it is refused as
  still starting. It goes on while its tab is in the background, while
  its window is closed, in menu bar mode, and through disconnected,
  reconnecting and reattaching. Ending a recording closes the file on the
  writer's queue once what was handed over is written.
- **The quit.** A quit never waits long: `SessionRegistry.detachAllNow`
  (run by every quit that goes through, End Sessions and Quit's included)
  ends every running recording and then waits for the files of all
  recordings of the run that are not closed yet, those already ending
  (a stop, a closed pane, an ended session, End Sessions and Quit) too:
  the registry keeps their writers until they are closed
  (`finishRecordingsForQuit`, `RecordingFileWriter.waitForWriters`).
  `applicationWillTerminate` waits for them again. All these waits
  together last at most **one second** from the first. A file whose
  writer is done by then is complete; one that is not (a disk or volume
  that stalls) keeps what was written, whole lines, unless the app exits
  in the middle of a write. A running recording adds no question to
  quitting or to closing a pane.
- Tested in `AsciicastTests` (the header, events, escaping, U+2028 and
  U+2029, a 2-, 3- and 4-byte character and a combining one split at
  every pair of boundaries, invalid bytes, at most three bytes held, the
  writer's order and its decoding across batches, a file that parses
  after every event, a file that cannot be created, a failed write
  reported once, a write cut short truncated to the last whole line, the
  backlog cap, a bounded wait on a write that never returns),
  `TerminalStreamTrackerTests` (every state, sequences of every kind and
  characters split at every byte, SwiftTerm's quirks with CAN, SUB, ESC
  and C1 bytes, whole batches against single bytes, the cost) and
  `RecordingDifferentialTests` in `ArmadaleAppTests`, the guard for the
  next SwiftTerm bump (54 kinds of token, each alone between text, and
  ten seeded mixes, fed in random batches of 1 to 17 bytes; a recording
  asked for at every byte offset and handled as the controller handles
  it; the screen and the titles compared with a control fed the same
  batches with no snapshot; the RIS quirk above named and expected), and
  `SessionRecordingTests` (output after the snapshot, typed input never in
  the file, a reset and a replay recorded, resize events, a recording
  asked for inside a sequence starting after it, a pending recording
  ended by a stop, the session's end, a close and a quit with its header
  alone, the end with the session, a close, a respawn, a host's removal,
  a disconnected pane becoming unavailable, no start while a respawn is
  under way,
  `detachNow()` and `stopRecordingNow()` with the file closed before they
  return, refusals, a write failure).

### Concurrency rules

- All model and UI state is `@MainActor`. Backends and the command runner
  are actors; data crossing the boundary is `Sendable` value types or
  `[UInt8]`.
- No `DispatchQueue.main.async` from library code; everything surfaces as
  `async` functions or `AsyncStream`s consumed on the main actor.

---

## 8. Windows and views

AppKit owns lifecycle and windows; SwiftUI is hosted where it is the better
tool.

```
WorkspaceWindowController (NSWindowController, one per open workspace;
│                          menu commands land here)
├── WorkspaceWindow (NSWindow; reports first-responder changes)
├── WorkspaceActions                                    select / create / close (confirmed) / drops
│   └── InlineRename (@Observable)                      the window's one inline rename
└── NSSplitViewController
    ├── Sidebar: NSHostingController<SidebarView>       SwiftUI List, drag & drop
    └── Content: ContentViewController
        ├── TabBarHostingView<TabBarView>              SwiftUI, ⌘N badges, "+"
        └── PaneContainerView (NSView)                 8 pt gutter, or an empty-group state
            └── SplitTreeView (nested PaneSplitViews mirroring PaneLayout; 8 pt gaps)
                └── PaneView per leaf with a session   a card; paneMenu(): PaneMenu
                │   ├── surface.view                   terminal, below the header
                │   ├── NSHostingView<SessionPlaceholderView> Session Ended / Disconnected
                │   ├── PaneHeaderHostingView          header: glyph, title, directory, "…"
                │   └── focus overlay                  hairline / focus border, no hit testing
                └── EmptyPaneView per empty leaf       a card; first responder when focused
                    ├── NSHostingView<NewSessionPaneView> the New Session chooser
                    ├── PaneHeaderHostingView          header: "New Session", "…"
                    └── focus overlay                  hairline / focus border, no hit testing
```

- Window uses `titlebarAppearsTransparent`, `toolbarStyle = .unified`, and
  `title` / `subtitle` set to "Workspace name" / "Tab group name", which
  produces a two-line title bar header. The toolbar holds the sidebar
  toggle and, at its trailing end, Pane Overview, Search (the command
  palette) and Activity, whose badge is the number of sessions needing attention.
- `SplitTreeView` diffs the new `PaneLayout` against the current view tree
  and reparents existing `PaneView`s rather than rebuilding, preserving
  terminal views and first responder. The diff is `SplitTreeReconciler`
  (section 2); containers whose identity survives keep their `NSSplitView`,
  and only changed children are moved. Frames are assigned top-down before
  anything is laid out inside a view: a new container gets its final
  frame, and a pane its final size, before the pane is moved into it, and
  a split with no size lays nothing out. (A new container starting at zero
  size would otherwise squeeze the pane moved into it to 0×0 first,
  sending its program an extra resize through a tiny grid;
  `ArmadaleAppTests` checks that a split resizes each affected terminal
  exactly once.) Panes left in a dropped container are detached from it.
  Each `PaneSplitView` lays its two panes out from the model's ratio in one
  pass (its own frames, then `setPosition` at the same place so
  NSSplitView's divider drawing follows; letting `super` resize
  proportionally first gives nested panes two sizes per layout pass, and
  their programs two SIGWINCHes). Its delegate is a separate object: an
  `NSSplitView` that is its own delegate recurses forever in
  `respondsToSelector:`. Ratios stay within 0.1–0.9 while dragging. A drag
  updates the view at once and is written to the model 400 ms after the
  last move (`setSplitRatios`), or at once when the tab changes, a
  keyboard resize comes, or the window closes.
- The selected tab shows its layout, or only its zoomed pane. After every
  change the visible sessions are started (after layout, so they start at
  their real size), and keyboard focus moves to the focused pane when the
  tab or the focused pane changed, or when reparenting left no responder; it
  is never taken from the sidebar or a sheet otherwise. In the other
  direction `WorkspaceWindow.makeFirstResponder` reports every change, so a
  click into a pane (or its padding) focuses it in the model.
- Closing a window stops its content controller: pending divider positions
  are written, it stops following the model, and its pane views are taken
  out of the closed window (the registry keeps them). The app delegate then
  drops the window controller, and both controllers deinit (logged in debug
  builds; `ArmadaleAppTests` checks it).
- Hierarchy commands are nil-targeted menu items handled by
  `WorkspaceWindowController`, which is in the responder chain whether a
  terminal, a pane's chooser or a sidebar rename field has focus (the
  sidebar's list itself never takes focus, section 1); the tab bar, the
  sidebar and the menu all go through one `WorkspaceActions` per window, so
  closing asks the same question everywhere (running or disconnected
  sessions, honouring the "don't ask again" default; unreachable ones
  always). App-wide commands (new workspace, font size) are on the app
  delegate.
- An app-level `SessionRegistry` owns one `SessionController` per session
  in the model, independent of views: for restored sessions from its
  initializer, for a new session from the moment the registry sees it (its
  observation of the model's sessions, or its pane being shown, whichever
  comes first). A `PaneView` is made when a pane is first shown, around the
  controller that already exists, and kept separately (`PaneViewStore`);
  both are kept until the session leaves the model, so tab switches and
  window closes never destroy a terminal. A pane view starts at the size
  that holds the terminal view as it is and lays the terminal out itself,
  so making it, putting it in a window or laying it out at the same grid
  never resizes a session attached before it was shown. The registry is
  the controllers' delegate, and records titles, directories, grid sizes
  and respawns in `AppModel`; a bell or notification reaches
  `AttentionCenter` whether or not the pane was ever shown. Its files, by
  seam: `SessionRegistry.swift` (stored state, controllers, starting a
  shown pane's session, Retry), `SessionRegistry+Ending.swift` (clean
  exits, closing and ending, Respawn All Ended),
  `SessionRegistry+Status.swift` (status, close risk, the running count,
  the header's content), `PaneViewStore.swift`,
  `SessionRegistry+LaunchAttach.swift` (section 4, "Restore at launch"),
  `SessionRegistry+Remote.swift` (backends and listings per host, host
  edits and removals, test connection and deploy),
  `SessionRegistry+Delegate.swift`, `GridSizeRecorder.swift`.
- **Grid sizes** (`GridSizeRecorder`): each size a controller gives its
  program's PTY (section 7) is held until it has settled, 500 ms without a
  change, then all pending sizes go to the model in one change
  (`AppModel.setGridSizes`), which saves through the usual debounce. A live
  window resize changes many panes' grids many times a second; recording
  every step would save and re-evaluate every view observing the model's
  sessions each time. An attach at the recorded size records nothing. The
  pending sizes are flushed before the synchronous save at quit and before
  every client is hung up (`detachAllNow`), so a crash loses at most the
  settle time plus the usual save window. A respawn's fresh session takes
  over the pane's size; a respawn of a session whose pane view was never
  made (Respawn All Ended) creates it at that size, and one whose pane
  view exists at that pane's grid. A terminal hosted in a pane view gets
  its grid only from that pane's layout, and the pane puts its terminal
  back at its place whenever it is laid out or enters a window, so a
  mismatch never lasts.
- The pane area is pinned to the content view's safe area. On macOS 27 the
  content view extends under both the transparent title bar and the
  floating sidebar.
- Keyboard focus follows `focusedPaneID`; the focused pane has a subtle
  accent border (only while more than one pane is on screen; every other
  card has a hairline, "Pane cards" below). Unfocused panes are not
  dimmed: they keep their terminal's own background.
- The tab bar is custom SwiftUI (not `NSTabView`): it needs shortcut badges,
  status glyphs, drag reordering, and dragging a tab onto a sidebar tab group
  to move it. Tabs share the track's whole width equally (at least 110 pt)
  and scroll when they do not fit; each shows its status glyph, title
  (custom, else session title, else profile name), a small steady red dot
  while any of its panes is recorded and the window's sidebar is hidden
  ("Recording a pane" below), a split/zoom hint, and
  ⌘1…⌘8 badges on the first eight tabs and ⌘9 on the last tab when it is
  the ninth or later, which turn into a close button on
  hover. Click selects; dropping a tab on another takes its position (from
  any group or window); middle click (handled by the hosting view, SwiftUI
  has no gesture for it) and the close button close it with the ⌘W
  confirmation; double-click or the context menu's Rename Tab edits the
  title in place; the context menu also has Close Tab, Close Other Tabs.
  For accessibility a tab is one button, as a sidebar row is (section 1,
  "Sidebar semantics"): its text is the status, the title and the
  shortcut, with "Recording" while a pane records (in the text when the
  dot shows, as the tab's accessibility value when it does not:
  "Recording a pane" below); its default action selects the
  tab, as a click does, and Rename is its other action
  (`TabItemView`'s `accessibilityAction`s). While its rename field is up
  its children stay separate, so the field can be reached.
- **Tab bar look.** The bar is drawn like the native macOS 27 window tab
  bar (Terminal's Window › Show Tab Bar), in light and dark, and takes its
  height: **36 pt** (a native window grows by 36 pt when it shows its tab
  bar). The "+" sits at the bar's right end, where native puts it, also
  when there are no tabs. One capsule **track** 28 pt high, centred in the
  bar with 8 pt at either end, a 0.5 pt border; the **selected tab** is a
  pill 24 pt high (fully rounded, inset 2 pt in the track) with a hairline
  border and a faint shadow, its title in the primary colour and medium
  weight; the other titles are dimmer, though stronger than the native
  bar's (at least 4.5:1 on the track, the badges 3:1, tested), and the ⌘N
  badges and the split/zoom hint are never
  brighter than an unselected title; plain tabs are separated by 1 × 16 pt
  **dividers**, none next to a pill (`TabBarStyle.showsDivider`, tested);
  the **"+"** is a 28 pt circle (fill and hairline ring) 4 pt to the right
  of the track, outside it. A hovered tab is a faint pill, darker than the
  track in light and a little lighter in dark, clearly below the selected
  pill in both; a tab needing attention is the pill shape in purple
  (fill and border); both hide the dividers beside them like the selected
  pill. In a window that is not key the selected pill goes flat (lighter
  than the track in light, darker in dark, as native) and every title,
  badge and the "+" glyph turn tertiary. The drop indicator is a 2 × 16 pt
  accent bar just inside the target tab's leading edge, so the track's
  rounded end does not clip it. **Tabs fill the track**, as native: the
  track's whole inside, less the 2 pt insets and the 2 pt gaps between
  tabs, is shared equally (one tab fills it, two take half each), with no
  maximum width. When the tabs would go below 110 pt the track scrolls,
  clipped to its capsule (`TabBarStyle.tabWidth`, tested).
  **Scrolling the track.** The track's offset is driven through a
  `ScrollPosition` and read back with `onScrollGeometryChange`; every
  target is computed by `TrackScroll` (tested) from the tab count, the
  selected tab's index and the bar's width (all tabs share one width),
  never from measured frames. Two kinds of change are told apart. When the
  *selection* changes (a new tab, ⌘1…⌘9, a click in the sidebar, the
  attention reveal, a close that selects a neighbour) the track scrolls
  the least amount that shows the selected tab wholly with the 2 pt inset
  beside it, so the track's rounded end never clips the pill (for the
  first tab that is the start, for the last the end), and not at all when
  it already shows; animated, 0.2 s. When only the bar's *width* or the
  *number of tabs* changes (a resize, a tab closed or added with the same
  selection) the user's offset is left alone and only clamped: the start
  when every tab fits, the new end when the content shrank under the
  offset (the scroll view does not always clamp by itself), otherwise
  unchanged; so closing a tab never jumps the track to the selected tab or
  to the start. A resize (the width changed, the number of tabs did not)
  also keeps the selected tab in view if it showed wholly before: when the
  clamped offset would cut it off, the least scroll shows it again; a
  selected tab already out of view stays out of view
  (`TrackScroll.resizedOffset`, tested). Quick selection changes (⌘9 then
  ⌘2, or ⌘5 ⌘9 ⌘1, within the animation) are safe. The offset a decision
  starts from is the target of a scroll still under way, and each scroll
  is asked for on the main actor's next turn, reading the tabs, the
  selection and the width when it runs, so the last state wins whatever
  order those turns run in (usually a tab added with the selection is laid
  out by then; nothing depends on it, since targets are computed rather
  than measured). The bookkeeping is `PendingScroll` (pure, tested event
  by event, kept in `TabFrameStore`): the target counts as reached only
  when the track comes to rest at it, or is reported at it while no
  animation runs; an offset reported at it during an animation is only
  passing through (the animation towards the end for ⌘9 passes the start
  and tab 2 on its way). The scroll view can drop a target asked for just
  after an animated scroll began and come to rest at the earlier one; an
  animation coming to rest away from the pending target therefore asks for
  it once more, at most once per requested scroll. The user's own
  scrolling (tracking, interacting, decelerating) drops the target, so no
  retry ever follows it. Known and not fixed: dragging a tab does not
  scroll the track, so only visible tabs can be drop targets.
  **Middle click.** The hosting view's `TabFrameStore` also records the
  track's visible frame and only resolves a point inside it, so a tab
  scrolled out of view, whose stored frame lies under the "+" or the bar's
  ends, cannot be closed by a middle click there
  (`TabFrameStore.tab(at:)`, tested).
  Colours (`TabBarStyle`) are black tints in light and white tints in
  dark, chosen per appearance through a dynamic `NSColor`, so the bar
  follows the window's appearance; their strengths match the native bar on
  screen (track, track border, divider and "+" within a few levels of
  8-bit grey in both appearances). They are tints of our own because the
  native bar's tints are not exposed as named system colours and SwiftUI
  renders the same alpha lighter than AppKit does in light mode. With
  Increase Contrast (SwiftUI's `colorSchemeContrast`) the track border,
  pill border, dividers and "+" ring are clearly stronger
  (`TabBarStyle.tint`, tested). Not native, kept on purpose: our tab
  content (status glyph, host badge, title at 12 pt, left-aligned and
  truncated in the middle, split/zoom hint, ⌘N badge and hover close
  button) instead of the native centred title and left-hand close button;
  the bar sits under the title bar's title and subtitle rather than inside
  the title bar.
- **Inline rename.** The editing state is `InlineRename`
  (`Windows/InlineRename.swift`, `@Observable`), one per window, owned by
  its `WorkspaceActions` (`actions.rename`): that is already the one object
  per window that the sidebar, the tab bar and the window controller share,
  and committing applies `AppModel` intents (`renameWorkspace`,
  `renameTabGroup`, `renameTab`) like its other operations. Its `edit`
  names the item and the surface it is edited on (sidebar or tab bar), so a
  tab being renamed in the tab bar is not also a field in the sidebar; both
  views read `edit(of:on:)` and show a field instead of the title for the
  matching row or tab. `text` is written by the field as the user types and
  is not observed (no redraw per keystroke). Each edit has an id, and a
  field can only end the edit it was created for, so a field going away
  late never ends a newer edit; asking again for the edit under way keeps
  it (a double click inside the field). The commit rules are section 1's
  and are unit-tested. `WorkspaceActions.beginRename(_:on:)` starts an
  edit; from the sidebar, an item of another workspace whose window is now
  key is handed to that window's `InlineRename` (the first click of the
  double click brought it forward; this hand-off is not unit-tested, as
  it needs a key window), and the sidebar expands the workspace and tab
  group containing the row being edited. Keyboard focus after an edit
  goes to `returnFocus`: what had it when the first field of a chain of
  edits appeared (an edit started while another is open keeps it; a fresh
  edit forgets it; a rename field, its field editor or the window is never
  recorded), else, when that is gone or in another window, to the
  window's focused terminal (`focusFallback`, set by the window
  controller). `AppDelegate.applicationShouldTerminate` commits every
  window's open edit before the state is saved, on every quit path.
  The field is `InlineRenameField` (`Support/InlineRenameField.swift`), an
  `NSViewRepresentable` over a borderless `NSTextField`, chosen over a
  SwiftUI `TextField` so that each way an edit ends is explicit on macOS:
  Return (`insertNewline:`) and Escape (`cancelOperation:`) are taken in
  the delegate's `control(_:textView:doCommandBy:)` before the field editor
  acts on them; `controlTextDidEndEditing` (a click elsewhere, Tab) commits;
  the window's did-resign-key notification commits too, since the field
  keeps first responder in a window that is no longer key; a mouse down
  anywhere in the tab bar outside the field commits too
  (`TabBarHostingView.mouseDown`: the bar never takes keyboard focus, so
  the field would not notice that click). Whenever SwiftUI tears a field
  down (its row deleted, or whenever `List` discards it), the teardown only
  does bookkeeping; on the next turn of the main actor the edit is
  committed unless another field has registered for it by then (SwiftUI
  can recreate a field mid-edit, which must not end the edit), and focus
  left on the window itself is put back as below. So no model change
  happens inside SwiftUI's view update; for the same reason the commit
  from `controlTextDidEndEditing` runs on the next turn, and only if the
  field is still in its window. After Return, Escape or resign-key,
  keyboard focus goes back (see `returnFocus` above; the terminal, or the
  pane's chooser); after a click elsewhere it stays where the click put
  it. Names are taken literally: the field has its own field editor
  (`RenameTextFieldCell.fieldEditor(for:)`) with text replacement,
  spelling correction, completion, quote and dash substitution and all
  text checking (data detection, the double-space period) turned off, so
  the window's shared field editor is never changed; should AppKit hand
  the field the shared one anyway, the same settings are turned off for
  the edit and put back when it ends. The window's delegate
  (`windowWillReturnFieldEditor`) hands out the private editor for a
  rename field too, and `controlTextDidBeginEditing` logs (debug level,
  subsystem `com.tinylittleapps.armadale`, category `rename`) which editor
  an edit uses. The system's period-on-double-space substitution is
  intercepted in the private editor (`RenameFieldEditor.insertText`, which
  puts back the space it would replace), because the text view's flags do
  not stop it. The field takes keyboard focus
  with its text selected on the turn after it enters the window (SwiftUI
  has laid it out by then). Its font is the title's SwiftUI font resolved
  in its environment (`Font.resolve(in:)`, `ctFont`): body, semibold where
  the title is, and 12 pt in the tab bar. While a row or tab is being
  edited it is not `draggable` (dragging in the field selects text). In
  the sidebar and the tab bar alike the double click is a
  `TapGesture(count: 2)` added as a `simultaneousGesture` beside the single
  click's tap, so the single click's action is not delayed waiting for a
  second click (the sidebar's `SidebarRowActions`, over the whole row
  width; the sidebar's List has no selection). In the sidebar both taps
  are off while the row's field is up, so a click in the field neither
  starts another edit nor takes its focus; a mouse down in the sidebar
  outside the field commits the edit (`WorkspaceWindow`).
- **Attention.** An app-level `AttentionCenter`
  (`Sessions/AttentionCenter.swift`, `@Observable`) owns the pure
  `AttentionTracker` (section 10). The registry forwards every bell and
  notification sequence to it; the tab bar, the sidebar and the Dock badge
  read it. The app delegate keeps its `isAppActive` (application
  did-become/resign-active) and `keyWorkspaceID` (window did-become/
  resign-key, mapped to the window's workspace; nil for Settings or no
  window) current. The tab bar tints a tab needing attention (a purple
  pill, fill and border) and shows ◐; the sidebar shows ◐ on the tab row
  (its title's weight is the shown path's, section 1) and a purple count
  capsule (`AttentionCount`) on the tab group and workspace rows. The Dock
  badge (`NSApp.dockTile.badgeLabel`) is the total, nil when zero
  (`AttentionBadge.label`). Window titles are unchanged.
  Notifications go through `NotificationService` (`UserNotificationService`
  in the app, a fake in tests); the app delegate is the
  `UNUserNotificationCenterDelegate`, set in
  `applicationWillFinishLaunching` (no permission is asked then): a click
  reveals the session from `userInfo["armadale.sessionID"]`
  (`AttentionCenter.reveal`: select its group and tab, focus its pane, bring
  its window forward, opening it if closed), or only activates the app if
  the session is gone; banners also show while Armadale is active (the pane
  is elsewhere), unless the session is looked at by the time the banner
  would appear (`willPresent` asks `AttentionCenter.shouldPresent`). When a
  session's attention clears (looked at, Clear All, closed), its delivered
  notification is removed. A sheet (a close or delete confirmation) takes
  key status from its window; the key workspace is resolved through
  `sheetParent`, and that of the command palette and the Activity popover
  through their parent window (`AppDelegate.sheetOwner(of:)`), so the
  focused pane under them is still looked at.
- **Pane context menu.** Each pane has a context menu, an AppKit `NSMenu`
  built by one pure builder, `PaneMenu.make(_:actions:)`
  (`Panes/PaneMenu.swift`, tested): `PaneMenu.Inputs` holds what the items
  show and `PaneMenu.Actions` what they do, so a later pane item adds a
  field to each and a few lines to the builder. It holds **Split Right**
  and **Split Down** (the header's way to split, see "Pane cards" below),
  a separator, for a pane that has a session **Save as Favorite…** and
  **Record Pane…** (which reads **Stop Recording** while the pane is
  recorded; "Recording a pane" below) and another separator (an empty
  pane's menu has none of them), then **Theme**.
  Save as Favorite… (`PaneMenu.Inputs.showsSaveAsFavorite`,
  `Actions.saveAsFavorite`, reached through
  `PaneThemeBinding.saveAsFavorite` and `SessionRegistry.saveAsFavorite(fromSession:)`)
  opens the New Favorite sheet of the window showing the pane
  (`WorkspaceActions.saveAsFavorite(fromSession:)`, "New sessions"
  below); it has no shortcut and is not in the application's Pane menu.
  Record Pane… / Stop Recording (`PaneMenu.Inputs.recording`, a
  `PaneMenu.RecordingItem`: `.record(isEnabled:)` or `.stop`;
  `Actions.record`, `Actions.stopRecording`, reached through
  `PaneThemeBinding.record` and `SessionRegistry.recordPane(session:)`)
  has no shortcut either and is not in the application's Pane menu, so
  the shortcut table does not change.
  The split items show the Pane menu's
  shortcuts (⌘D, ⇧⌘D, the same keys and modifiers; a test keeps the two
  equal; ⌘D with the menu open splits once) and split *the pane the menu
  was opened for* (`AppModel.splitPane(_:axis:)`, Split Right horizontal,
  Split Down vertical), not whichever pane is focused; the rest is as ⌘D.
  Theme is a submenu: "Default" first, a separator, the built-in themes in
  catalog order, then, if any, a separator and the imported themes; the
  pane's current choice is checked ("Default" when it has none, or when
  its ID is unknown). Choosing an item calls
  `AppModel.setTheme(_:forPane:)`.
  *Preview*: while a theme is highlighted in the submenu (`ThemeMenu`) the
  whole pane shows it: the card in its colours and, over the terminal, a
  picture of what the terminal shows in that theme (`TerminalPreviewView`,
  section 5). The terminal is not touched, since applying a theme to it
  would replace colours its program has set; the picture stands still while
  the highlight stays. It goes 60 ms after nothing is highlighted, so
  crossing a separator does not flash and a chosen theme is there first,
  and 100 ms later still when its theme was chosen, until the terminal has
  redrawn. An empty pane recolours itself. The command palette's themes
  have no preview. `PaneView.paneMenu()` and
  `EmptyPaneView.paneMenu()` build it fresh from the pane's theme and the
  theme catalog; its items are `ActionMenuItem`s (their own target,
  running a closure).
  *Its entry point is the pane card's header* ("Pane cards" below): the
  header's "…" button and a right-click (or Control-click) on the header
  open it; nothing over the terminal does. Programs such as vim and Emacs
  get every mouse event exactly as the renderer reports it:
  `SwiftTermSurface` uses SwiftTerm's `TerminalView` unchanged (a
  right-click goes to a program that asked for the mouse; otherwise
  SwiftTerm calls `super`, and NSView passes it up the responder chain
  where no view has a menu for it, so nothing happens), the pane views
  override neither `menu(for:)` nor any mouse method for it (`menu(for:)`
  would make AppKit show it on a right-click), and a Control-click is a
  left click with Control, as the program sees it. The menu focuses the
  pane first, as a click would, and neither takes keyboard focus nor
  changes the focused pane: the header focuses the pane (its terminal, or
  the pane itself while a placeholder or the chooser shows), then opens
  the menu; after a choice, typing goes on in the pane.
  *The pane's theme* is `Pane.themeID` in the model (section 2): one
  explicit theme shown in light and dark system appearance alike, not a
  light/dark pair; `nil` ("Default") follows the Settings choice, which
  keeps following the system appearance. Because it lives on the pane
  record, it survives relaunch, a respawn (the session is replaced, the
  pane stays), a tab moved between groups or windows and a drag; a split's
  new pane starts on Default. It is saved only when set (files without it
  load unchanged). `AppSettings.terminalAppearance(for:paneThemeID:)` uses
  the pane's theme when the catalog knows it, and the Settings choice for
  the appearance when it is `nil` or unknown (a theme removed outside the
  app, a typo in the state file); removing an imported theme in Settings ›
  Appearance (`AppSettings.removeUserTheme(_:model:)`) also returns every
  pane naming it to Default (`AppModel.forgetTheme(_:)`).
  `PaneView` and `EmptyPaneView` read the pane's theme through a
  `PaneThemeBinding` (a `PaneView` by its controller's current session,
  an empty pane by its pane ID) and observe it together with the Settings
  inputs (`PaneAppearanceChange`), so a choice recolours the terminal, the
  padding and an empty pane's background at once, only in that pane. A
  pane with its own theme also sets its view `appearance` to dark or light
  aqua to suit the theme's background (luminance below 0.4 is dark), so
  the placeholder card and the New Session chooser stay legible; on
  Default the pane follows the window. A context menu popped up for the
  pane is drawn in that appearance too, so a light-themed pane in dark
  mode shows a lighter menu than the rest of the app (accepted as
  cosmetic). The surface a pane's session is created with starts with the
  pane's theme, so nothing flashes in the Settings theme first.
- **Pane cards.** Each pane is drawn as a rounded card with a margin
  around it and a header on top. This makes splits legible without a
  divider line, makes two differently themed panes look chosen rather than
  broken, and gives the pane context menu (above) its entry point: a
  header no program can take.
  *Geometry.* The pane area keeps a **gutter of 8 pt** (the tab bar's
  margin, `TabBarStyle.margin`) on all four sides, and sibling panes in a
  split are **8 pt apart**: that gap is the split's divider
  (`dividerThickness` 8, drawn as nothing so the window background shows
  through; the whole gap is the drag target and shows the resize cursor).
  Each leaf is a card with **10 pt corner radius** (continuous curve),
  filled with the pane's theme background (the pane's own theme or the
  Settings one), clipped to its corners. Inside the card: the **header,
  28 pt** tall (the tab bar's track height), then 4 pt, then the terminal
  grid, with 10 pt of padding left, right and bottom; since the padding is
  at least the radius, no corner cell is clipped. The gutter and the gaps
  show the window background. A zoomed pane and a tab with one pane show
  one card with the same gutter and header, for consistency with every
  other tab. The empty tab group state fills the whole pane area.
  *Header.* Drawn in the pane's appearance over the theme background, in
  the theme's foreground colour at reduced opacity so it suits any theme:
  left, the session's status glyph (`StatusGlyph`, as in the tab bar),
  then the **title** (the session's title, else the profile's name, else
  "Shell" when the profile is gone; a tab's
  custom title is the tab's, not the pane's) in the system font at 12 pt
  semibold at 70 % opacity, then the **working directory** (`~`-abbreviated,
  from the directory the registry records; nothing while unknown) in
  12 pt regular at 55 %, both truncated in the middle; right, while the
  pane is recorded, a **red dot that pulses** ("Recording a pane" below;
  the "…" menu's Stop Recording stops it), and a **"…" button** (`ellipsis` symbol,
  shown at 55 %, full opacity on hover) that opens `paneMenu()` as a
  pull-down below itself. A **right-click anywhere
  on the header** (or a Control-click, `menu(for:)`, standard AppKit; the
  header is never the program's) opens the same menu at the pointer; a
  click on the header focuses the pane as a click on the padding does; a
  double-click does nothing (a pane has no title of its own to rename). No
  split, zoom or close buttons in the header: split buttons beside "…"
  made the header look busy, so the splits are reached from the pane menu
  (its first two items, ⌘D, ⇧⌘D) and the application's Pane menu; zoom
  and close are in the tab bar and on the keyboard. An empty pane's header
  shows no glyph and the title "New Session"; a pane showing the *Session
  Ended* or *Disconnected* placeholder keeps its glyph and title, and the
  placeholder covers the card below the header
  (`PaneCardStyle.contentFrame`) rather than the whole pane, so the header
  (glyph, title, "…") stays clear of it (no dimming; section 4, "Ended").
  *Focus and attention.* Every card has a **0.5 pt hairline border** in the
  theme's foreground at 16 % (so a light card has an edge on a light
  window, and a dark one on a dark window); the **focused card** replaces
  it with a **2 pt accent border at 90 %**, following the rounded edge,
  and only while more than one pane is on screen (a lone card keeps the
  hairline). Its header's title is at full strength, the others' at 70 %;
  nothing below a header is ever dimmed. Increase Contrast makes the
  hairline 1 pt at 50 % and the accent border 3 pt at full strength. A pane needing attention shows ◐ in its header and tints the
  header's title with the attention colour (`StatusGlyph.attentionColor`,
  the tab bar's purple), cleared as the tab bar's is when the session is
  looked at.
  *Cost.* Against a layout without cards (4 + 10 pt pane padding and a
  1 pt divider), a 2 × 2 split loses about 60 pt of height (two headers
  and the top and bottom gutters) and about 24 pt of width (three
  gutters), roughly four rows and three columns at the default font; a
  single pane loses about 40 pt of height and 16 pt of width. A "Show pane
  headers" preference (cards and gutters
  stay, the header row goes) is deferred, noted in section 13.
  *Menus and chooser.* The pane context menu's entry point is the header
  ("…" and right-click). The New Session chooser's compact widths (340
  and 180 pt, below) are measured against the card's area under the
  header (`GeometryReader` in `NewSessionPaneView.swift`).
  *Implementation.* All of the numbers are `PaneCardStyle`
  (`Panes/PaneCardStyle.swift`, pure: gutter, gap, radius, header height,
  insets, border width and colour for each focus state and appearance;
  tested in `PaneCardTests`, as `TabBarStyle` is, which also checks the
  views in a window: title precedence, directory, attention set and
  cleared, the card's borders, the "…" button and a right-click reaching
  `paneMenu()` and focusing the pane first, that a header point hit-tests
  to the header and a grid point to the terminal, and that `PaneView` and
  `EmptyPaneView` are released with their headers). The gutter is
  `PaneContainerView.splitTreeFrame`, which insets the split tree
  (applied in `resizeSubviews`, so a zero-sized pane area never gets a
  negative frame); the empty-group state fills the whole area.
  `PaneSplitView.dividerThickness` is `PaneCardStyle.gap` and
  `drawDivider(in:)` draws nothing (`dividerColor` unused); the ratio
  layout subtracts `dividerThickness` (the split test expects
  `(width - 8) × ratio`). `PaneView` and `EmptyPaneView` set
  `layer.cornerRadius` and `masksToBounds`, put the border on their focus
  overlay layer (same radius) and host the header. The header is
  `PaneHeaderView` (SwiftUI, sharing `StatusGlyph` with the tab bar) in a
  `PaneHeaderHostingView` (an `NSHostingView`;
  `Panes/PaneHeaderView.swift`); its inputs are a
  small `PaneHeaderModel` struct (glyph status, title, directory,
  attention, pane appearance, whether it is recorded) that the pane view keeps current from the
  model the way the tab bar does. `mouseDown` focuses the pane then lets
  SwiftUI handle the click (the "…" button), `rightMouseDown` and
  `menu(for:)` (AppKit's Control-click) focus the pane and return its
  menu, the button pops the menu up under itself
  (`PaneCardStyle.menuOrigin`): its leading edge at the button's leading
  edge, or, when the menu would run past the window's right edge (the
  rightmost pane), its trailing edge at the button's trailing edge
  (tested). A pane view's header content comes from
  `SessionRegistry.headerModel(for:)` through an `Observations` loop
  (`PaneView.headerSource`, set by the registry), so it follows the
  model's title and directory (`AppModel.setTitle`, `setWorkingDirectory`;
  the directory is abbreviated with `AppModel.abbreviatedDirectory`, which
  is public, so a host's path is shown as it is), the controller's state
  and `AttentionCenter`. The header's theme foreground is added when the
  pane applies its appearance.
  *Working directory.* *The directory is shown only once the session's
  program has reported it with OSC 7* since this launch
  (`SessionRegistry.reportedDirectories`; restored and respawned sessions
  count as unreported until they report again): `Session.workingDirectory`
  is otherwise the directory the session started in, and a shell that
  sends no OSC 7 (section 8, "New sessions") would show
  it after every `cd`. An unreported directory is "unknown", which the
  design shows as nothing. Once reported, a session stays reported, so a
  program that reports once and hands back to a shell that never does
  leaves the last reported path in the header; a shell with OSC 7
  integration reports at every prompt, so this is accepted. The directory
  is not shown when it equals the title (zsh and fish title themselves
  with the directory, which would read "~ ~";
  `PaneHeaderModel.shownDirectory`, tested). The title and the directory
  share the header's text width by a rule
  (`PaneCardStyle.headerTextWidths`, laid out by `HeaderTextLayout`,
  tested): both whole when they fit; else the title whole and the
  directory truncated in the middle to what is left, when that leaves the
  directory at least 40 % of the width (or 40 pt, or all it needs if
  less); else the title truncated in the middle and the directory given
  40 % of the width (at least 40 pt); and the directory dropped only when
  that would leave the title under 40 pt, so a narrow pane never shows a
  stray one-character fragment of it and a long title never hides it in a
  normal pane.
  *The "…" button and splitting.* The header has one 24 × 20 pt "…"
  button, 4 pt from the trailing edge (`PaneCardStyle.menuButtonFrame`, `headerButtonSize`,
  drawn by `PaneHeaderButton`); the title and the directory share what the
  row leaves them (`PaneCardStyle.headerTextSpace`: the header less 68 pt
  with a glyph, 10 leading, 12 glyph and 6, 6 on each side of the flexible
  space, 24 for "…" and 4 trailing; less 50 pt without a glyph; a
  recording pane's dot takes 16 pt more, 10 for it and 6 after it) by the
  rule above. That is the arithmetic of the
  header's row with everything shown: the view lays out its parts in an
  `HStack` with those fixed widths and gaps and a flexible space (at
  least 12 pt after the text), and the text gets what is left; which
  parts show at a given width is `PaneCardStyle.headerParts` ("Recording
  a pane" below), so nothing overlaps in a narrow pane. The pane's split travels with its theme in
  `PaneThemeBinding.split` (a `PaneView` by its session's current pane,
  an `EmptyPaneView` by its pane ID; detached: nothing), which ends in
  `WorkspaceActions.split(pane:axis:)` of the pane's window (the
  registry's `actionsOfWorkspace`, set by the app delegate, or the content
  controller's actions for an empty pane): it notes the split pane's
  session for the New Session dialog's directory, as ⌘D notes the
  focused one, then calls `AppModel.splitPane(_:axis:)`, which focuses the
  new empty pane; the content controller then gives it keyboard focus and
  it shows the chooser, as after ⌘D. Tested in `PaneMenuTests` (outline
  Split Right, Split Down, separator, Theme, with Save as Favorite… and a
  separator before Theme for a pane with a session; the shortcuts equal
  the main menu's; the menu of an unfocused pane splits that pane and
  focuses the new one; a terminal pane's Save as Favorite… opening its
  window's New Favorite sheet) and `PaneCardTests` (the "…" frame, the text space, the "…"
  menu's split items splitting their own pane after focusing it, through
  the window's actions, and an empty pane's).
- **Recording a pane.** A pane that has a session can be recorded to an
  asciicast v2 file (`.cast`; the format, what is recorded and when a
  recording ends are section 7, "Recording a pane").
  *The menu item.* The pane menu's **Record Pane…** is enabled when a
  recording can start (`SessionController.canStartRecording`, section 7,
  "Lifetime"): the session is attached, or a session attached in this run
  is being attached again, so the item does not flicker while a flood
  makes the session reattach again and again. It is shown disabled for a
  session that has ended, one disconnected or unavailable with no attach
  under way, and one still starting or being respawned; a confirm that
  lands in such a state
  is told with the controller's reason under "The recording could not
  start." While the pane records, the item
  reads **Stop Recording**, always enabled. An empty pane's menu has
  neither. One recording per pane; several panes may record at once.
  *The save sheet.* Record Pane… opens an `NSSavePanel` as a sheet on the
  window showing the pane (`WorkspaceActions.recordPane(session:)`,
  `WorkspaceActions+Recording.swift`), every time: there is no default
  folder and no preference. Its suggested name is "<pane title>
  <yyyy-MM-dd> at <HH.mm.ss>.cast" in the local time zone
  (`RecordingFileName.suggested`): the title is the header's (the
  session's title, else the profile's name), with `/` and `:` made `-`,
  control characters and runs of whitespace made one space, leading
  dots, dashes and tildes (what a title that is a path, as a shell's
  often is, would start with), trailing dashes and surrounding spaces
  dropped, cut on a character boundary to 227
  UTF-8 bytes (a file name holds 255; the date, time and extension take
  28), "Pane" when nothing is left. The panel is given the type of the `.cast` extension
  (`UTType(filenameExtension: "cast", conformingTo: .data)`, a dynamic
  type; nothing is declared in Info.plist), other types are not allowed
  and the extension is shown; its button reads Record. The recording
  starts when the sheet is confirmed (Cancel records nothing; a recording
  asked for inside a sequence waits for its end, section 7, and shows as
  recording meanwhile). A file another pane is being recorded into is
  refused ("Another pane is being recorded into “<name>”. Choose another
  file."; `RecordingError.fileInUse`, compared after resolving `..` and
  symbolic links), and so is a file whose earlier recording has ended but
  whose writer has not closed it yet (the registry keeps every writer of
  the run until it is closed). Opening it
  does nothing while another sheet is up on the window or when there is
  nothing to record. The sheet is taken down, recording nothing, when its
  pane leaves the window (closed, or its tab moved to another workspace;
  `WorkspaceActions.recordSheetIsWanted`, observed), when the window
  closes, and before a quit (`AppDelegate.endSheetsForQuit`, "App
  lifecycle" below), so ⌘Q, the Quit item and SIGTERM work with it up.
  A file that cannot be created or is in use, or a recording that stops
  because its file cannot be written (a write error, a full disk, the
  backlog cap), is told in an alert sheet ("The recording could not
  start." / "The recording stopped.", then the reason as a sentence of
  its own; for a stop, that what was recorded until then is in the file).
  The registry keeps these in order and shows one at a time
  (`SessionRegistry.queueRecordingProblem`, `showNextRecordingProblem`):
  on the window showing the pane when it is open, otherwise on the next
  workspace window that opens or becomes key; each is also logged
  (category `recording`). The alert ends before a quit and when its
  window closes; a problem whose alert is taken down that way, not
  answered, goes back to the head of the queue and is told on the next
  window that becomes key. The save panel and the alert go up and down through
  `WorkspaceActions.recordPanelPresenter` (sheets on the window), which
  the tests replace so they put nothing on screen.
  *The header.* While the pane records, its header shows, right of the
  text and left of "…", a red dot (8 pt, in a 10 pt frame,
  `PaneCardStyle.recordingDotFrame`) that pulses (its opacity swings
  between full and 25 % and back every 1.6 s, `RecordingPulse`), in the
  system red, not the theme's foreground; its tooltip and accessibility
  label are "Recording". There is no stop button: a recording is stopped
  with the pane menu's Stop Recording ("…" or a right-click on the
  header). The pulse is a Core
  Animation opacity animation on the dot's layer (`PulsingDotView` in
  `Panes/PulsingDot.swift`, through the `NSViewRepresentable` `PulsingDot`),
  which the render server runs with no SwiftUI
  update per frame; the view is kept when the header's root view is
  replaced (a title or directory change), so the pulse goes on. The
  layer's own opacity is full and the animation runs from full down to
  25 % and back, so a dot whose animation is not running is a steady full
  red, never the dim end: a recording never looks like no recording. The
  pulse is added afresh whenever the dot can be seen again: the view back
  in a window, its window's occlusion changing
  (`NSWindow.didChangeOcclusionStateNotification`), the app unhidden
  (`NSApplication.didUnhideNotification`). The dot pulses in a window
  that is visible but not key. It is steady with Reduce Motion, following a change of
  that setting (`NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`).
  *One clock.* Every pulsing dot (the header's, every sidebar row's, in
  any window) pulses in step: each pulse is begun at the last multiple
  of the period in media time (`RecordingPulse.alignedBeginTime`, from
  `CACurrentMediaTime()`, converted to the layer's time), so any two
  dots are in phase however and whenever each was started or restarted,
  and a restart does not show.
  *A narrow header.* As the header narrows, things give way in this
  order: the directory, the title (below 24 pt), the dot, the status
  glyph; "…" always stays. Nothing ever
  overlaps (`PaneCardStyle.headerParts(width:hasGlyph:isRecording:)`,
  `headerWidth`, which the header reads from its width through a
  `GeometryReader`; at 140 pt everything shows with the title
  truncated, at 100 pt the glyph, the dot and "…", at 70 pt the glyph
  and "…", at 50 and 40 pt "…" alone). So below 78 pt the header shows
  nothing of a recording: the tab's dot is what says it then (the
  sidebar's, or the tab bar's with the sidebar hidden), and the "…"
  menu's Stop Recording stops it.
  `SessionRegistry.headerModel(for:)` reads the controller's `recording`,
  so the header follows it.
  *The tab.* While any of a tab's panes is recorded
  (`SessionRegistry.isRecording(_ tab:)`), also with the tab in the
  background, its row in the sidebar shows a small red dot that pulses
  (`RecordingDot(pulses: true)`, 6 pt, after the title, a `PulsingDot`
  with the header's pulse, restarts and clock; each SwiftUI update makes
  sure it pulses, so a row the List reuses pulses too; steady with Reduce
  Motion). The tab bar's tab shows a small steady red dot (6 pt, after the
  title) only while the window's sidebar is hidden
  (`TabBarStyle.showsRecordingDot`): with the sidebar showing, one mark
  per recording in the window's chrome is enough; hidden, the tab bar's
  dot is all that shows a recording in a background tab. It follows the
  sidebar live: the window controller observes its sidebar split view
  item's `isCollapsed` (key-value observing) into the window's
  `WindowChrome.isSidebarShowing`, which the tab bar reads. "Recording"
  is in the row's accessibility text either way (the dot's label, or the
  tab's accessibility value when the dot is not shown). Tab group and
  workspace rows show nothing. It is not a `SessionStatus` and takes no
  part in the glyph's precedence.
  The words of the menu item and the dots are Record Pane…, Stop
  Recording and Recording; the runtime is never named.
  Tested in `PaneRecordingTests` (the item's title and state per case and
  its absence in an empty pane and in the application's menus, the save
  sheet opened from a terminal pane's menu and ended by a quit and by its
  pane closing, the header following the recording through a title change
  and the menu's Stop Recording, the give-way rule and the header drawn at
  140, 100, 70, 50 and 40 pt, the dot's animation kept through a title
  change, the common clock (two dots started apart and a restart in
  step), the sidebar's pulsing dot, the tab bar's rule following a
  sidebar toggle, the tab's dot, problems told one at a time, a file in use refused, the
  suggested name with an emoji title, five recordings asked for inside a
  sequence or a character (the pane undisturbed, playback equal to it),
  and two scripted sessions through a real controller and SwiftTerm
  surface, recorded from the middle, whose files played on a fresh surface
  give the pane's screen cell by cell).
- Settings is an `NSWindowController` hosting SwiftUI tabs:
  **General** (notifications, "Ask before closing a pane with a running
  process", the picker "When quitting with running sessions", and
  Updates: "Updates" below),
  **Appearance** (font, size, theme, cursor, renderer), **Profiles** and
  **Hosts**. Favorites are made and managed where they are used, in the
  New Session chooser, the dialog and the pane menu ("New sessions"
  below), not in Settings. Keyboard shortcuts are under **Help ›
  Keyboard Shortcuts** (below), not in Settings: Settings is for what can
  be changed, and Armadale has no shortcut editor (section 9).
  `SettingsWindowController` (one instance, owned by the app delegate,
  opened by ⌘,) is a split view of 940 × 640 pt: a sidebar of 200 pt with
  a search field over the four tabs (`SettingsSidebar`), and the selected
  tab, a SwiftUI view (`SettingsNavigation` holds what is shown). The
  window's title is "Settings" on every tab, with no line under it: the
  automatic one would stop at the lists of Profiles and Hosts. **Search** (⌘F, or typing when
  the window opens) lists the settings that match (`SettingsEntry.all`, a
  table by hand: a new setting gets its entry there); choosing one, or
  Return for the first, shows its tab scrolled to its section
  (`SettingsAnchor`). Escape clears it. The tabs are in an
  `NSTabViewController` without tabs of its own, which keeps each one's
  view: a selection, or a Test Connection under way, survives going to
  another tab. The window remembers its position
  and last tab in preferences (not with `setFrameAutosaveName`, which
  would write to the standard defaults even when a test suite is in use).
  - **Preferences** (`Settings/Preferences.swift`) is a typed,
    `@Observable` store over an injected `UserDefaults`; the app's is the
    standard domain, or the suite named by `ARMADALE_DEFAULTS_SUITE` /
    `-ArmadaleDefaultsSuite <name>`. It holds `confirmClosingRunningSession`,
    `quitWithRunningSessions`, the notification settings
    (`notifyOnAttention`, `notifyOnlyForAgents`, `notificationPlaysSound`),
    font name and size (6–48, stored; ⌘= / ⌘- / ⌘0 write through it), the
    theme choice (one theme, or a light and a dark one that follow the
    system appearance), cursor shape and blink, the renderer, and the
    Settings window's position and tab. Profiles stay in the model
    (`state.json`).
  - `AppSettings` bundles `Preferences`, `ThemeCatalog` and the
    `SurfaceRegistry` and turns them into a `TerminalAppearance` for a
    light or dark view. Each `PaneView` observes it, so every appearance
    change, including a re-imported user theme, applies to all panes at
    once, shown or not. A session attached before its pane view was ever
    made (section 4, "Restore at launch") keeps the appearance its surface
    was made with until then; the pane view applies the current one when
    it enters a window. A changed font or size then resizes the program
    once when the font is applied, and the pane's layout can resize it
    once more: up to two resizes when such a pane is first shown
    (accepted). A pane can override the theme from its context
    menu (above, "Pane context menu"); the Settings theme then applies
    only to panes on Default, while font, size and cursor still apply to
    every pane.
  - `ThemeCatalog` (`Support/ThemeCatalog.swift`) holds the built-in
    themes as data (Armadale Light/Dark, Solarized Light/Dark, Dracula,
    Nord, One Dark, Gruvbox Dark; IDs `builtin.*`) and user themes stored
    as JSON in `<state dir>/themes/<name>.json` (IDs `user.<name>`). Import
    reads a Ghostty theme file with `GhosttyTheme.parse` (a pure function
    in `TerminalSurface`, next to `TerminalTheme`; it uses only
    Foundation): `palette = N=#hex`, `background`, `foreground`,
    `cursor-color`, `selection-background`, `selection-foreground`;
    comments, quotes and missing `#` are accepted, bad lines are reported,
    other keys ignored. Importing the same name again replaces it. An
    unknown theme ID falls back to Armadale Light or Dark.
  - Appearance offers the theme browser with a sample above it, Import
    Ghostty Theme…, a popup of installed fixed-pitch families (regular
    face, SF Mono first) plus the system font panel, a size stepper,
    cursor shape and blink, and the renderer picker.
  - The **theme browser** (`ThemeBrowser`) shows every theme as a card in
    its own colours, those made for the appearance being chosen first. A
    click uses the theme at once in every pane on Default; the sample shows
    the one under the pointer. The sample (`ThemeSample`) is the focused
    pane of the frontmost workspace window, up to 200 pt of it in whole
    rows, with the cursor's row on view, over the 16 ANSI colours; a line of made-up text stands in
    when there is no such pane. It is taken again when the window comes
    forward. With different themes for light and dark, a
    segmented control says which of the two is being chosen, at first the
    one in use. An imported theme's card has Remove in its context menu,
    beside the Remove menu below. Over 12 themes there is a filter field.
  - Profiles: list with add / duplicate / delete (built-ins cannot be
    deleted) and an editor (name, SF Symbol icon with preview, kind,
    program, arguments one per line, environment table); edits go through
    the `AppModel` intents. A Claude Code or Codex profile has an
    **Attention** section. For Claude Code it is the toggle "Signal
    attention when Claude Code needs input (sets the notification channel
    for this session)" (`attentionIntegration`, editable on the built-in
    too) with text saying plainly that it overrides the user's own
    `preferredNotifChannel`, `notifications_disabled` included, for
    sessions started from that profile, and that turning it off keeps their
    own. For Codex it says no arguments are needed and why. **Configure…**
    opens a sheet with the exact optional settings to add to the agent's own
    file (the Claude `Stop` hook; Codex's `notify` and
    `tui.notification_method = "osc9"`), pointing at the bundled helper,
    with Copy. Armadale never edits those files.
  - General › Notifications: "Notify when an unfocused pane needs
    attention" (`notifyOnAttention`, default on), "Only for agent profiles"
    (`notifyOnlyForAgents`, default on), "Play sound"
    (`notificationPlaysSound`, default off).
  - **Hosts** (`Settings/HostsSettingsView.swift`): a list with
    add / remove and an editor like Profiles: name, destination (`user@host`
    or an alias; a blank or `-`-prefixed one is flagged), port, identity
    file and SSH config file (each with Choose…, an open panel showing
    hidden files from `~/.ssh`), remote folder. **Test Connection** runs
    `uname -sm` through the transport and reports the platform and whether
    the persistence helper is installed (or ssh's error); **Deploy Now**
    uploads and verifies it even if it is there. Edits are saved when a
    field's editing ends (focus leaves it, Return, Choose…), before Test
    Connection or Deploy Now, and when the tab closes, never per keystroke,
    so a half-typed destination never reaches the sessions. Removing a host
    that sessions run on asks first ("Host removal", below); those
    sessions become unavailable, never killed. Nothing user-visible names
    the runtime: it is "the persistence helper". Hosts are saved with the layout (`state.json`).
  - **New sessions on hosts**: the New Session dialog's SSH choice, where
    New Host… adds a host by its destination alone (below).
    Remote tabs carry a small host badge (a network glyph; with the host's
    name in the sidebar; orange when not persistent). The window subtitle
    is unchanged by remote tabs, except that it shows the existing
    "Sessions won’t survive quitting" warning while one of the workspace's
    sessions is a non-persistent fallback (section 6). Remote sessions
    restore on relaunch like local ones.
  - **Help › Keyboard Shortcuts** (`Help/ShortcutsWindowController.swift`,
    one window, kept by the app delegate like Settings) shows the table
    generated from the menu bar `MainMenu` builds
    (`Help/ShortcutTable.swift`): every item with a key equivalent, hidden
    alternates folded into their visible item, numbered runs collapsed
    (⌘1…⌘8), so it cannot drift from the real bindings. Only items
    `MainMenu` created are listed (it gives each an `armadale.menu.*`
    identifier); what AppKit adds later, the Services menu's contents and
    the Window menu's tiling commands (🌐⌃C Center, …), is not Armadale's
    and is left out. The Globe modifier is shown as 🌐. The Help item
    itself has no key equivalent, so it is not a row. The window is
    resizable, centred, titled "Keyboard Shortcuts"; ⌘W closes it as it
    does Settings; in menu bar mode it is ordered out with Settings and
    closing it hides the app the same way. A `settingsTab` preference
    reading `shortcuts` or `favorites`, which name no tab, opens
    General.
  - **Help › Acknowledgements** (`Help/AcknowledgementsWindowController.swift`)
    shows the third-party notices bundled as
    `Contents/Resources/Acknowledgements.txt` (source
    `Armadale/Resources/`): SwiftTerm's and the persistence helper's
    copyright lines and MIT license texts, verbatim from
    `THIRD_PARTY_LICENSES.md`, and the colour-scheme credits. The MIT
    license requires the notices in every copy, and the DMG is one. The
    helper is named "the persistence helper" there, never by its
    runtime's name (`AcknowledgementsTests` checks that, and that every
    copyright line, license text and credit of `THIRD_PARTY_LICENSES.md`
    is in the bundled file, so the file cannot gain a notice the bundle
    lacks; the texts are compared with upstream by hand on a SwiftTerm or
    helper bump). One window, kept by
    the app delegate like Keyboard Shortcuts: a read-only, selectable,
    plain-text `NSTextView` in the small monospaced system font, 560 × 520
    points, resizable, centred, titled "Acknowledgements", no document;
    choosing the item again brings the same window forward, ⌘W closes it,
    and in menu bar mode it is ordered out and its closing hides the app
    as for Settings. The item has no key equivalent, so it is not a row
    of the shortcut table.
  - The window is titled "Settings" whatever the tab, and ⌘W (File ›
    Close Pane, which only workspace windows otherwise handle) closes it.
  - A profile's environment variables must have a non-empty name without
    `=`, spaces or NUL, and may not start with `ARMADALE_` or `ZMX_`
    (`Profile.environmentNameProblem`); the editor shows why a row will not
    be saved and `updateProfile` drops it. `LaunchResolver` applies the
    same rule and removes every `ZMX_*` variable after merging, so nothing
    from a profile reaches the session runtime.
  - **Re-applying the appearance keeps the program's modes.** Re-applying
    the appearance (every tab switch, every theme change) resets neither
    the cursor style nor the program's modes. The surface only pushes the
    cursor style when the preference changed, so a program's own DECSCUSR
    choice (vim's insert-mode bar) stays. SwiftTerm 1.99.0's
    `font` setter calls `resetFont()`, which calls `resize(cols:rows:)`
    (`AppleTerminalView.swift`, about line 4470), which ends in
    `terminal.softReset()` (`cmdSoftReset`, `Terminal.swift`, about line
    5739): application cursor keys and keypad mode off, the cursor shown,
    scroll region, origin mode, wraparound, charset and attributes reset,
    and `resetAllColors()` (mouse reporting, the alternate screen and
    bracketed paste survive). A pane applies its appearance whenever it
    enters a window (a split, a tab switch, a zoom), so the surface sets
    the font only when its name or size changed (`appliedFont`, as
    `appliedCursor`); the colours and the cursor style soft-reset nothing
    and still apply every time, though installing the theme's palette
    replaces one the program set with OSC 4 (`installPalette`,
    `Terminal.swift` about line 1174), accepted for a theme change.
    `PaneView` also skips the surface entirely when the appearance it
    computes is the one it last applied to the same surface (it still
    updates its own card and header), so re-entering a window does not
    even reinstall the palette. A font or size change (⌘= / ⌘- / ⌘0,
    Settings) still soft-resets the program's modes: a SwiftTerm property,
    accepted; under a placeholder the pane hides the cursor again after
    the font is applied (section 4, "Ended"). Tested with DECRQM in
    `SwiftTermSurfaceTests` (same appearance, theme and cursor-style
    changes keep mode 1; a size change resets it) and
    `PlaceholderKeyboardTests` (a pane re-entering a window applies nothing
    and keeps modes 1 and 25; ⌘= on an ended pane keeps the cursor hidden).
  - Ghostty import also accepts the basic X11 colour names (black … white,
    bright/light variants, grey), meaning the default palette's entries;
    the default palette is the light one when the background is light
    (luminance > 0.5). A rejected file reports its bad lines. User theme
    IDs are lower-case and matched case-insensitively; Appearance ›
    Remove deletes an imported theme, and choices using it fall back to
    the defaults (and panes using it to Default).
    A font picked in the font panel that is not fixed-pitch
    is refused with a message.

### Command palette

View › Command Palette… (⇧⌘P) finds anything by typing: sessions, tabs,
tab groups, workspaces, favorites, the menu bar's commands and the
Settings tabs. Everything in it can be reached some other way too.

- **The panel** (`PalettePanel`) is a clear, borderless child panel of
  the window it was opened over, holding a glass card (`PaletteView`):
  a search field over a list. It takes the keyboard and closes when it
  loses it (a click elsewhere, another app), on Escape, on ⌘W and on a
  second ⇧⌘P; the window under it then has the keyboard as before. While it is
  open the pane under it still counts as looked at (section 10). It does
  not open while a sheet or an alert is up, and closes the Activity list.
- **Keys**, taken before the field sees them: ↑/↓ and ⌃P/⌃N move the
  selection, going round at the ends; Page Up/Down move by eight; Return
  runs the row. An input method that is composing keeps its keys. A
  pointer selects a row only when it moves, not when the list scrolls
  under it.
- **With nothing typed** it lists the last five choices, then every
  session with its status glyph, workspaces, favorites and commands.
  Tabs, tab groups and Settings are found by typing.
- **Searching** (`FuzzyRanking` in `ArmadaleCore`): the letters of each
  word typed must appear in order in the title or in one of the details
  (the place, the menu, the profile, the host, the directory, and a few
  other names people know a command by). Runs of letters and starts of
  words score higher, a title counts more than a detail, and hits far
  below the best one are dropped. Matched letters are bold. Only the
  first 200 characters of a text are searched.
- **The commands** (`PaletteCatalog`) are Armadale's own items of the
  menu bar that are enabled for the window in front, with their
  shortcuts, so palette and menus cannot disagree. The application
  menu's (About, Hide, Quit) come last. Left out: Edit's text
  commands, whose target is whatever has the keyboard, and hidden items.
  A session is listed once; its tab only when it has a title of its own,
  several panes or no session.
- **Start a Session** lists the favorites and, for every profile, New …
  Session, which starts it on this Mac in the directory the dialog would
  propose. Either starts in the focused pane when that is empty, else in
  a new tab. With no workspace window in front it starts in the
  first workspace that has a window (else the first there is), which
  comes to the front. A favorite that cannot start is not listed.
- The recent choices are identifiers in the preferences
  (`paletteRecents`).

### Activity

View › Activity (⌥⌘A), or the bell in the toolbar, lists every session of
every workspace by what it needs (`ActivityList`, `ActivityView`), in a
popover under the bell (`ActivityPopover`).

- **Groups**, in this order, empty ones left out: Needs Attention; Failed
  or Disconnected (disconnected, unavailable, a known exit status other
  than 0, or an error the program reports as its progress); Working (it
  reports progress, section 10); Running (no more is known, or it is
  starting); Ended (cleanly, or nobody knows how).
- **A row** has the session's glyph (a red cross for a failure), its
  title, what it said (its notification's text on one line, at most 300
  characters, which a later bell does not replace; "Rang the bell", the
  exit status, the percentage with a bar), and its workspace and tab
  group; one needing attention also how long ago it first asked. The
  longest waiting is first; the other groups are in sidebar order. The list follows changes
  while it is open.
- **Choosing a row** closes the popover and brings the session's pane
  forward, as Next Pane Needing Attention does. ↑/↓ select, going round;
  Return runs the selected row, or the first one when none is, so
  ⌥⌘A Return goes to whatever has waited longest: a pointer at rest over
  a row selects nothing. Escape and ⌘W close.
- **Clear All**, in the first heading while anything needs attention, is
  Window › Clear All Attention.
- The popover is a child window of the workspace window, whose focused
  pane therefore still counts as looked at. It does not open while the
  window has a sheet.

### Pane Overview

View › Pane Overview (⇧⌘\), or the grid in the toolbar, shows every pane
as a picture of its terminal, as App Exposé shows an app's windows. It
takes the place of the window's tab bar and panes, which are hidden
meanwhile; the sidebar stays (`PaneOverviewContainer`, `PaneOverviewView`,
`PaneOverviewModel`, `PaneOverviewLayout`).

- **What it lists**: every pane with a session in every workspace, this
  window's workspace first, then in sidebar order, under the workspaces'
  names when there is more than one. Empty panes are left out. A card has
  the picture in the pane's own theme (section 5), the session's glyph and
  title, and its tab group and tab. A session whose terminal was never made
  in this run has a symbol instead; none is made for the picture.
- **Size**: the largest cards with which everything fits, 200 to 520 pt
  wide; when even the smallest do not fit, it scrolls, and opens with the
  selected card on view.
- **Pictures** are taken when it opens, the selected pane's first, and
  looked at again every second; only a pane that changed is drawn again,
  and nothing while the window cannot be seen.
- **Keys**: the arrows select, through all the workspaces; Return goes to
  the pane, Escape, ⌘W and ⇧⌘\ go back. The window's focused pane is
  selected at first. The pointer selects when it moves, and a click goes to
  the pane. Going to a pane is `AttentionCenter.reveal(_:)`, so one in
  another workspace brings that window forward. Other keys do nothing, and
  the commands that act on the panes (splits, focus, dividers, zoom, Close
  Tab, Close Tab Group, Clear Screen) are disabled.
- **It also closes** on a click between the cards or in the sidebar, and
  when the selected tab or the focused pane changes or something goes to a
  pane of this window (a notification, Activity, the palette, another
  window's overview), focused already or not. It does not open while
  the window has a sheet. The focused pane still counts as looked at.
- **The change is animated** (`PaneOverviewTransition`), 0.32 s: each pane
  on view shrinks into its card and grows out of it again, its text lying
  on the card's picture of it when it lands; the tab bar, the other cards
  and empty panes fade. Going to a pane of another tab grows that tab's
  panes. What moves are pictures in a view of their own that takes no
  events: the keyboard, the model and clicks are at the end from the
  start. Toggled in between, it turns back from where it is. With Reduce
  Motion, or while the window cannot be seen, the two change places at
  once.

### New sessions: the chooser, the dialog and favorites

A new pane never starts a local shell by itself. It asks.

- **Every new pane is empty** (`Pane.sessionID == nil`) and shows the
  **New Session chooser** in place of a terminal: File › New Workspace
  (⌘N), New Tab Group (⇧⌘N), New Tab (⌘T), Split Right / Down (⌘D / ⇧⌘D),
  the tab bar's "+", the sidebar's New Tab / New Tab Group, and the fresh
  workspace a launch with nothing to restore makes
  (`ensureWorkspacesToOpen`). A split does not copy the pane's profile
  and directory; it asks like the rest. Respawn is untouched: it belongs to
  a pane that has a session.
- **The chooser** (`NewSessionPaneView`, SwiftUI hosted in the pane's
  place, one per empty pane, owned by the content controller rather than
  the `SessionRegistry`, which only knows sessions) shows the heading
  "New Session", the list of favorites (profile icon on an accent-tinted
  tile, name, a return mark on the one Return would start, host badge
  for a remote one, directory in secondary text; a broken favorite is
  dimmed with its reason and does nothing; broken means its host or
  profile was removed, or its host has no usable destination, which
  `AppModel.favoriteProblem` reports as "Host has no usable destination",
  as the dialog refuses Start for it), and two buttons: **Cancel** and
  **New Session…**. A single click on a favorite starts it in this pane.
  Keyboard: the empty pane is first responder when focused (as a pane with
  a placeholder is); ↑/↓ move a selection through the favorites, Return
  starts the selected favorite or, with none selected, opens the dialog,
  and Escape cancels. **Favorites are managed here**: a favorite dragged
  onto another row takes that row's place, as a tab does in the tab bar,
  and a right-click on a favorite offers **Edit…** (the dialog in edit
  mode), a separator, **Move Up** and **Move Down** (disabled on the first
  and the last row), a separator, and **Remove** (no question). The order
  is the model's, so every chooser shows it. With no favorites the
  rows are **starters** (`NewSessionChooser.starters`), one for each
  profile, on this Mac and in the directory the dialog would propose:
  started like a favorite, but not saved, so without the drag and the
  context menu. A line below them (not in a compact card) says what the
  dialog adds: a folder, a host, a favorite. The first favorite takes their place. Cancel closes the pane through the
  normal close path with no confirmation (nothing is running), so when it
  was the tab's only pane the tab, group and workspace cascade as a clean
  exit does (section 4): New Workspace then Cancel closes the new window
  again. An empty pane's tab is titled "New Session" and has no status
  glyph; it needs no attention, counts as no session for the quit question
  and menu bar mode, and does not block anything.
- **The New Session dialog** (`NewSessionSheet`, a SwiftUI form in a sheet
  on the workspace window; `WorkspaceActions.newSession(in: PaneID)`) has:
  - **Location**: Local or SSH (segmented). SSH shows a picker of the saved
    hosts (`Host.displayName`) whose last item is **New Host…**, after a
    divider when any item is above it (a saved host, "Choose a Host" or
    "Host removed"). New Host… shows a **Destination** field in the same sheet
    (`user@host` or an alias from the user's ssh configuration, which are
    offered while typing) and gives it keyboard focus; Start (Save in the
    favorite modes) adds the host and uses it, Cancel adds nothing. With
    no host saved, choosing SSH chooses New Host… at once. The picker
    follows the model, so a host added in Settings › Hosts while the sheet
    is up can be picked. The destination is the only host detail the
    dialog takes: port, identity file, config file and remote directory,
    and Test Connection, Deploy Now and removal, stay in Settings › Hosts.
  - **Working directory**: a text field, prefilled with the directory of
    the window's focused pane that has a session, else of the session
    focused before the new pane was made ("Directory prefill" below), else
    the home directory; empty or `~` means home. Local shows **Choose…**
    (an open panel for a folder; the home folder is shown as `~`). Remote
    directories are the host's and are passed through untouched.
  - **Profile**: a picker of every profile (icon and name), built-ins and
    the user's own, in Settings order; the shell is preselected.
  - **Options**, shown for a profile whose flavor Armadale knows (section
    10) and otherwise only the arguments field: for **Claude Code** "Skip
    permission checks (--dangerously-skip-permissions)", "Continue the most
    recent conversation (--continue)", and a **Model** text field (empty:
    Claude's default; the flag is `--model`); for **Codex** "Skip approvals
    and sandbox (--dangerously-bypass-approvals-and-sandbox)", a
    **Sandbox** picker (Default, read-only, workspace-write,
    danger-full-access; `--sandbox`) and **Model** (`--model`). A free
    **Additional arguments** field (one line, split like a shell: spaces
    separate, single and double quotes group, `ShellWords.split` in
    `ArmadaleCore`, pure and tested) for any profile with a program. The
    flag names come from `claude 2.1.304 --help` and `codex-cli 0.163.0
    --help` (Codex has no `--full-auto` and no resume flag; `resume` is a
    subcommand), and live in `AgentIntegration` with the other researched
    facts, so an upgrade re-check covers them. The text next to each option
    says the flag, as the Profiles editor does for the attention setting.
  - **Add to Favorites**: a checkbox that reveals a **Name** field
    prefilled from the choices ("Claude Code in ~/work", "Shell on
    lima-default in ~"), editable. The favorite is saved when Start is
    pressed, in addition to starting the session.
  - Buttons **Cancel** and **Start** (Return; disabled while the form is
    invalid: SSH with no host, New Host… with an unusable destination, a
    directory containing NUL). Escape cancels.
    Start calls `startSession(in:request:)`; the pane's view becomes the
    session's `PaneView` and takes keyboard focus. The dialog's Cancel
    closes the sheet only: the pane keeps its chooser (only the chooser's
    own Cancel closes the pane). In **edit mode** (from a favorite's
    Edit… in the chooser) the title is "Edit Favorite", the name field is
    always shown, the buttons are Cancel and **Save**, and nothing is
    started. A broken favorite shows its reason there and lets the user
    pick another host or profile.
- **Save as Favorite…** in the pane context menu of a pane that has a
  session (section 8, "Pane context menu") opens the same dialog as **New
  Favorite**, a sheet on the workspace window through the same sheet slot,
  filled in from that session (`AppModel.favoriteRequest(fromSession:)`):
  its location, profile, options (the defaults for a session saved
  without any) and its current working directory (`Session.workingDirectory`,
  a local one with the home folder as `~`, a host's as it is). The name
  follows the proposal until typed. Save adds the favorite; nothing is
  started. A session whose profile or host is gone shows "Profile
  removed" or "Host removed", and Save waits for a valid choice.
- **Where favorites live.** They are made in the dialog (Add to
  Favorites) and from a running pane (Save as Favorite…), and edited,
  reordered and removed in the chooser; Settings has no Favorites tab.
  Removing a host or deleting a profile leaves the favorites that used
  it, broken; the host removal question counts them ("Host removal",
  below).
- **No profile or host menus.** A new session's profile, host and
  directory are chosen only in the chooser and the dialog (the pane
  menu's Save as Favorite… records a running session's as a favorite and
  starts nothing): there is no
  File › New Tab with Profile, no File › New Tab on Host (nor an Add
  Host… item under it), no context menu on the tab bar "+" (its help text
  is just "New Tab"), and no default profile or directory in Settings ›
  General (the preference keys `defaultProfileID` and
  `defaultWorkingDirectory` are left in the defaults domain, unread).
  Nothing here has a key equivalent of its own (section 9).
- **Persistence**: an empty pane is saved as a pane without a session and
  comes back as an empty pane showing the chooser (section 3).
  The repair step keeps it, and turns a pane whose `sessionID` names a
  session missing from the file into such an empty pane (logged like the
  other repairs: "Emptied pane … whose session … is missing"), so it shows
  the chooser instead of a blank view.

What the code decides beyond the above, for the chooser:

- **Views.** `NewSessionPaneView` (`Panes/NewSessionPaneView.swift`,
  SwiftUI) is the card; `EmptyPaneView` (`Panes/EmptyPaneView.swift`, an
  `NSView` hosting it) is what `ContentViewController` puts in the split
  tree for a pane without a session, one per empty pane on screen, made
  when the pane is first shown and dropped once it has a session or is no
  longer shown (switching tabs makes a fresh one, so a selection does not
  survive a tab switch). The decisions are `NewSessionChooser`
  (`Panes/NewSessionChooser.swift`, `@Observable`, no view code;
  `NewSessionChooserTests`). `PaneContainerView.blankView(for:)` is left
  only for a pane whose session has no pane view, which the repair makes
  impossible. The card is the placeholder's (material, 14 pt corners,
  shadow, at most 440 pt wide; smaller in a narrow pane, below) over the
  terminal theme's background,
  as the placeholder's is (neither dims the pane); the focus border is the
  same as a terminal pane's. A split counts all its leaves for the border,
  so a terminal next to an empty pane shows focus as in any split. In a
  pane narrower than 340 pt the card is compact (`PaneCard`, shared with
  the *Session Ended* placeholder: 12 pt horizontal and 14 pt vertical
  padding inside the card and 8 pt around it, instead of 32, 26 and 24;
  10 pt corners instead of 14 and a smaller shadow (radius 10 instead of
  18); no big icon, a one-line heading that scales down, rows of icon and
  one-line truncated name and reason without the host or directory line, buttons
  labelled "New…" or stacked when the full labels do not fit, and small
  below 180 pt).
- **Rows.** Profile icon (a warning triangle for a broken favorite), name,
  and below it, for a remote favorite, the tab bar's `HostBadge` with the
  host's name, then the directory (local ones `~`-abbreviated, remote ones
  as typed, `~` when blank); a broken one is drawn at 55 % opacity with
  its reason in orange and ignores clicks, but keeps its context menu so Edit…
  can repair it; it can be moved and dragged like any other. The rows
  are a plain stack when they fit the pane and a
  scroll view (following the selection) when they do not (`ViewThatFits`).
  The pointer highlights a startable row; the selection is an accent tint.
  Every row is one accessibility element whose default action starts it
  (a startable one is a button; a broken one's does nothing), with the
  named actions Edit…, Move Up and Move Down (each only where the move is
  possible) and Remove.
- **Order.** A row is `draggable` with a `FavoriteDragItem`, of
  Armadale's own type `com.tinylittleapps.armadale.favorite` (declared in
  Info.plist; not text, so a favorite dropped on a terminal types nothing,
  and not the tab bar's and sidebar's `HierarchyDragItem`, so neither
  takes it, nor does a favorite row take a tab). The click keeps its tap
  gesture beside the drag, as in the tab bar. A drop on a row gives the
  dragged favorite that row's index (`NewSessionChooser.dropIndex`,
  counted after removal as `AppModel.moveFavorite(_:to:)` counts), so it
  lands below the row when it came from above and above it when it came
  from below; a 2 pt accent bar on that edge of the row shows where while
  the drag is over it (`NewSessionChooser.dropEdge`, from
  `FavoriteDragItem.lastDragged`, the favorite whose drag SwiftUI started
  last). Move Up and Move Down (`NewSessionChooser.move(_:by:)`,
  `canMove(_:by:)`) swap a favorite with its neighbour. The selection
  is a favorite's ID, so it follows a moved favorite. Known limit: a drag
  does not scroll the scrolling variant of the list, so only rows in view
  are drop targets (the tab bar has the same limit); Move Up and Move Down
  reach the rest.
- **Keys.** They reach the chooser only through `EmptyPaneView.keyDown`
  while the pane is first responder; neither button has a SwiftUI
  keyboard shortcut (unlike the placeholder, which keeps its
  default-action shortcut for the look), so Return or Escape typed
  anywhere else (the sidebar, another pane) can never press them. New
  Session… is drawn prominent (`.borderedProminent`) while Return would
  press it: the pane takes keys and no favorite is selected. ↑/↓ move
  through the favorites that can start, skipping broken ones, and
  **clamp**: ↓ from no selection picks the first, ↑ from the first goes
  back to no selection (where Return opens the dialog), neither end wraps.
  A selection whose favorite is removed or breaks counts as none. Return
  and keypad Enter (not repeats) and Escape act only when the pane is not
  an unfocused pane of a split (`isKeyTarget`, from the focus style, as
  `isDefaultActionEnabled` for the placeholder); other keys are ignored.
- **Focus.** Every path that focuses a pane focuses an empty one too:
  the model's focus changing (a new tab, split or window focuses its
  empty pane), the window appearing, the rename fallback
  (`ContentViewController.focusFocusedPane()`), a click on the pane
  around the card (the chooser's clear background has the tap gesture
  that focuses the pane and so the model; the hosting view covers the
  whole pane, so `EmptyPaneView` itself takes no mouse down, and a click
  on the card's own padding does nothing, as on the placeholder), and the
  window's first responder being lost when a view is replaced. When the
  pane gets its session the chooser view leaves the window and the
  terminal takes focus (`focusPaneWhenShown` as well). ⌘K and other
  terminal commands stay disabled (`focusedPaneView` is `nil` there).
- **Actions.** `WorkspaceActions.startFavorite(_:in:)` resolves the
  favorite, refuses a missing or broken one (`favoriteProblem`) or a pane
  that is gone or has a session, starts it with `startSession(in:request:)`,
  focuses the pane and its terminal. `editFavorite(_:)` presents the form
  in `.editFavorite` mode as a sheet on the window, and
  `saveAsFavorite(fromSession:)` in `.newFavorite` mode filled in from the
  session (Save saves and closes; Cancel closes). `removeFavorite(_:)`
  removes without a question. `newSession(in:)`, `editFavorite(_:)` and
  `saveAsFavorite(fromSession:)` share one sheet slot: one sheet
  at a time per window, none while another sheet (a close question) is up,
  and none while the window is closing or entering or leaving full screen
  (`WorkspaceWindowController.canPresentSheet`): New Session… and Return
  then do nothing, and work again once the transition has ended. A sheet
  is taken down by itself when its pane is closed, given a session
  elsewhere, or leaves the window's workspace (its tab dragged into
  another workspace from another window's sidebar; that window shows its
  chooser), or its favorite is removed (in another pane's chooser), and
  when its window closes; a New Favorite sheet stays, needing nothing
  more from its session. The Edit Favorite sheet's Save follows a looser
  rule than Start (`NewSessionForm.canConfirm`: `canSave` in the favorite
  modes, `isValid` for Start), so a broken favorite can be renamed from
  the chooser while it stays broken.
- **Nothing opens a sheet by itself.** The dialog opens only from New
  Session…, Return, a favorite's Edit… or a pane menu's Save as
  Favorite…. At launch, restored empty panes and the fresh workspace show
  the chooser.
- **Quit.** The chooser is a view, so it never holds up a quit, and an
  empty pane has no session, so the quit question and menu bar mode count
  nothing for it. A sheet up at quit is ended first ("App lifecycle",
  below). `scripts/check-quit.sh`'s first case is the chooser up ("App
  lifecycle", below).

And for the dialog:

- The form's rules are `NewSessionForm` (`Panes/NewSessionForm.swift`, an
  `@Observable` class in the app target with no view code; unit-tested in
  `NewSessionFormTests`); `NewSessionSheet` and `NewSessionFormFields`
  (`Panes/NewSessionSheet.swift`) are its views. Modes: new session
  (Start), new favorite (Save as Favorite…, filled in from a `prefill`
  request; Save via `addFavorite`), edit favorite (Save via
  `updateFavorite`).
- **Directory prefill.** The source is the window's focused session, or,
  when the focused pane is the new empty one, the session focused before
  it was made: `WorkspaceActions.lastFocusedSessionID`, noted by every
  intent there that makes a pane (and by the target window's actions when
  the pane is made in another workspace from the sidebar). A window made
  by ⌘N takes it from the window it was made from (the new window has no
  focused pane with a session). The directory is that session's
  `Session.workingDirectory`, which only OSC 7 updates (there is no
  separate registry record): with a shell that does not send OSC 7 (zsh
  without OSC 7 integration sets the title but sends no OSC 7) it is the
  directory the
  session started in. A remote session gives `~` and the form starts
  Local.
- **Hosts.** The picker's selection is `NewSessionForm.hostChoice`
  (a saved host, New Host…, or nothing: "Choose a Host", shown only then).
  It preselects the only saved host; with several it reads "Choose a
  Host" and Start waits for a choice; with none, SSH chooses New Host…
  (`isRemote` sets `isAddingHost`). It follows `model.hosts` (a host can
  still be added in Settings › Hosts while the sheet is up): a host added
  while the dialog is open and SSH is selected becomes the selected host
  (it was added for this session), except while New Host… is chosen,
  which keeps what is typed; otherwise an explicit choice is kept, the
  only host, chosen implicitly, becomes an explicit choice when a second
  appears, and SSH left with no host and none chosen goes to New Host…
  (`NewSessionForm.hostsDidChange`). A saved host whose destination is
  blank or unusable (`Host.destinationProblem`, e.g. one just added with
  "+" in Settings › Hosts) disables Start with a note to set it in
  Settings › Hosts. A removed host that an edited favorite names, or the
  session a favorite is being saved from, shows as "Host removed" in the
  picker (and a removed profile as "Profile removed").
- **New Host….** `newHostDestination` is the Destination field; its
  surrounding whitespace is trimmed and `Host.destinationProblem` decides
  whether it is usable and gives the message shown. Nothing is added
  while the sheet is up: `request` names the plain host already saved for
  the destination (`AppModel.plainHost(withDestination:)`) or an empty
  host ID, and `start()` and `save()` first call
  `AppModel.ensureHost(forDestination:)`, which uses that plain host or adds one
  named after the destination (so no duplicate is made), then select it.
  The proposed favorite name names a host to be added as it will be named
  (`AppModel.newHostName(forDestination:)`), so the name shown is the name
  saved, and it equals the proposal for the saved request. Return
  in the Destination field confirms like the other fields; choosing New
  Host… moves keyboard focus to it. While aliases are offered (below)
  Return still confirms: with none highlighted, with the text as typed;
  after ↓ has highlighted one, with that alias, taken and confirmed by
  the same keystroke.
- **Aliases.** Choosing New Host… reads the host aliases of the user's
  ssh configuration once per form, off the main actor
  (`NewSessionForm.loadAliases()`, a detached task), with the loader the
  form is given: the app passes `SSHConfigAliases.aliases(home:)` on the
  home folder (`WorkspaceActions.sshAliasLoader`, set by the app
  delegate); the defaults of both find none, so no test reads the real
  `~/.ssh/config`. Nothing is read at launch. They are offered with
  SwiftUI's text input suggestions on the Destination field (a list under
  the field, shown as soon as the field has focus, in the sheet too), matched by
  `SSHConfigAliases.suggestions(for:in:limit:)` (pure, tested): all of
  them while nothing is typed, else those starting with the text, then
  those containing it, ignoring case, at most 20, leaving out an exact
  match. `SSHConfigAliases` (`ArmadaleCore`, pure, tested with strings
  and temporary folders) takes a home folder or a file and only reads:
  `Host` lines (the keyword in any case; several patterns; `Host=name`
  and quoted patterns), keeping as aliases the patterns that name one
  host (no `*` or `?`, not negated) and that `Host.destinationProblem`
  accepts (no spaces, not starting with `-`); `Include` followed in place
  (several paths per line; relative to `~/.ssh`; `~/` the home folder,
  any other path starting with `~`, such as `~user/x`, naming nothing;
  globs, sorted), each file read once (a cycle ends) and at most 16
  deep, as ssh; everything else ignored (`Match` included), comments and
  blank lines. Words are split as OpenSSH's `argv_split` does: a
  backslash escapes a following `'`, `"` or `\` in every quote state and
  a following space only outside quotes, and before anything else stays
  a backslash; a `#` ends the line only where a word would start; a line
  with an unterminated quote is dropped, as ssh rejects it. Only regular files are read, checked with `stat`
  before opening (a FIFO or a device is never opened); a file larger than
  1 MB (`maximumFileSize`) is skipped, and one read opens at most 256
  files (`maximumFiles`), the top file included. A missing or unreadable
  file or folder gives nothing; aliases are deduplicated in first-seen
  order. It never runs `ssh -G` or connects; `${VAR}` and `%` tokens in
  `Include` are not expanded.
- **Options.** Rows come from the flag table (`OptionFlags`): a row is
  shown when the profile runs a program and its agent has that flag, its
  footnote and help name the flag. Titles: Claude Code "Skip permission
  checks", Codex "Skip approvals and sandbox". A hidden field adds
  nothing to the request; switching between agent flavors clears
  everything agent-specific (skip, continue, sandbox, model; the
  additional arguments stay), so neither a dangerous flag nor a model name
  the other agent does not know carries over unseen; a favorite whose
  profile is gone keeps its options until another profile is picked. In
  edit mode the additional arguments are shown re-quoted
  (`NewSessionForm.joinedShellWords`, which `ShellWords.split` turns back
  into the same words).
- **Name.** It follows `proposedFavoriteName` until the user types one; a
  saved favorite whose name equals the proposal for its request keeps
  following when edited.
- **Validity.** `problem` is, in order: SSH without a host (none chosen,
  or New Host… with a destination `Host.destinationProblem` refuses), a
  NUL in the directory, `requestProblem` (host or profile removed; for a
  host New Host… will add, the profile only), a saved host without a
  usable destination. The problem is shown beside the buttons. Edit
  Favorite saves a broken favorite's other edits (`canSave`: only SSH
  without a host and a NUL refuse), so it stays broken until a host or
  profile is picked; New Favorite saves only a valid form.
- **Keys.** Return presses Start / Save, Escape cancels. A focused text
  field takes Return before the default button sees it, so the fields'
  `onSubmit` confirms the sheet too; confirming twice is harmless (the
  pane already has its session; a favorite sheet saves once, and New
  Host…'s host is found again rather than added twice).
- **Layout.** The sheet is a `.columns` form (it sizes to its content),
  in an `NSHostingController` with `sizingOptions = [.preferredContentSize]`
  presented with `presentAsSheet` on the workspace window, so it grows and
  shrinks with its rows (SSH's Host row, New Host…'s Destination row); a
  SwiftUI `.sheet` with `.presentationSizing(.fitted)` does not grow (SSH's
  Host row squeezes the title's top margin). Choose… opens its folder
  panel as a sheet on the window the form is in, so the panel cannot
  outlive the dialog.
- **Respawn** keeps the session's options on the fresh session too
  (`SessionController.respawn`), so every respawn composes them, not only
  the first.
- **Host removal.** The question (asked only when sessions run on the
  host) adds how many favorites will be broken
  (`HostsSettingsView.removalMessage(sessions:favorites:)`); a host with
  no sessions is removed without a question.

### App lifecycle

- **First, the state directory's lock** (section 3, "One process per state
  directory"), taken in `AppDelegate.init` before `StateStore.load`, since
  loading deletes stale temporary files and may quarantine a file. When
  another process holds it, this one loads and saves nothing, installs no
  helper, prepares no persistent runtime, reads no themes folder, lists or
  ends no session and opens no window: it is built with empty state, the
  plain PTY backend and no remote support, logs the holder (os.Logger,
  category `state`, and one line on standard error naming the lock file and
  `ARMADALE_STATE_DIR`), shows "Armadale is already running" (another copy
  uses the same saved layout and sessions in that directory, perhaps from
  the menu bar; this copy quits so the two don't overwrite each other's
  layout) and quits like a fatal load (`LoadReport.isFatal`). After the
  alert it brings the other copy forward, best effort, only when that pid
  is a running app with Armadale's bundle identifier and a regular
  activation policy (one in menu bar mode is left alone: activating it with
  hidden windows would send keystrokes nowhere). `InstanceLock` holds the
  decision and wording, unit-tested. A lock that is unavailable is logged
  and the app runs without one. The scheme's Run action sets
  `ARMADALE_STATE_DIR=/tmp/armadale-dev` and `ARMADALE_DEFAULTS_SUITE=armadale-dev`,
  so Run in Xcode never shares the installed app's directory; its test
  action does not inherit them, but its Profile action does (Instruments
  runs against `/tmp/armadale-dev` and the `armadale-dev` suite too).
- **A fatal launch** (another copy holds the lock, a newer or unreadable
  state file) shows its alert and quits without opening a window. It
  brings itself forward with `AppActivation.bringForward()` ("Activation",
  below) rather than the plain `NSApp.activate()`, which macOS 27 refuses
  for a copy started from a shell or a script while another app is
  active (its alert would stay behind the frontmost app). Whatever made it
  fatal, the launch is built the way the locked-out one is
  (`AppDelegate.LaunchPlan`, keyed on `LoadReport.isFatal`): empty state,
  the plain PTY backend, no helper installed or removed, no persistent
  runtime prepared, no remote support, no themes folder read, nothing
  listed. `LaunchStateTests` check the three fatal cases and a normal
  launch against a temporary directory. A normal launch activates with
  the plain `NSApp.activate()`, which macOS 27 refuses the same way for a
  copy started from a shell (it stays behind the active app). A reopen
  (Dock click, `open -a`) while the report is pending opens nothing
  (`AppDelegate.ignoresReopen`).
- `NSApplicationDelegate` loads `StateStore` (after the lock; a launch
  that read `state.json` itself then keeps it as the launch backup, and any
  other non-fatal load marks the state `sessionListIncomplete`, section
  3), builds `AppModel`, probes each
  backend's live sessions once, then opens every workspace whose window was
  open at last quit (else the first workspace; with none at all, a fresh
  one: `AppModel.ensureWorkspacesToOpen()`) and attaches its visible
  panes first, when shown, at their laid-out size; right after opening the
  windows it starts the launch pass (`SessionRegistry.startLaunchPass()`),
  and every other live restored session follows once its location's first
  listing has answered, a few at a time (section 4, "Restore at launch"). When the local probe answers, the orphan reclaim
  runs, its result is recorded in the model and saved at once, and the log
  and exit files are collected (section 4, "Housekeeping"). Before
  any of that, before a pane is closed, the last quit is checked when it
  is due, and a loss it finds is told after the other launch alerts
  ("Background App Activity" below). Last, after the launch alerts, the
  updater starts when the run allows it ("Updates" below).
- A plain quit never kills sessions (with sessions running, the quit asks
  first; see "Quitting with running sessions" below; only *End Sessions
  and Quit* ends them). `applicationShouldTerminate` writes the grid sizes
  not yet recorded to the model, hangs every client up synchronously
  (SIGHUP and closing its terminal; no waiting; panes on screen or not)
  and returns `.terminateNow`, then the state is saved synchronously,
  followed by the last quit record (section 3, "The last quit"). It never returns `.terminateLater`: SIGTERM's handler
  would reply from inside a main-queue block, where AppKit's nested run
  loop starves the main actor, so the reply never comes and logout hangs.
  SIGTERM quits from the run loop, performed in the common **and
  modal-panel** modes, so an app-modal alert (a launch or save-failure
  warning shown with `runModal()`) does not hold the quit until someone
  clicks OK; the terminate path (`applicationShouldTerminate` →
  `.terminateNow`, then the synchronous save) runs from inside the modal
  session. `scripts/check-quit.sh` checks three cases, each a SIGTERM
  that must quit within 2 s, each launch with a defaults suite of its own
  (so the real defaults domain is not used; the suites are deleted at the
  end): a fresh launch with the chooser up and no
  sheet (the pane is saved empty); a launch attached to a session the
  helper created beforehand (no client left, the daemon alive); and the
  fallback alert up (the state saved on the way out). AppKit's
  `terminate(_:)` does
  nothing at all, without asking the delegate, while any window has a
  sheet attached (macOS 27), so the app's `NSApplication` subclass
  (`ArmadaleApplication`, the principal class) lets the delegate end every
  window's New Session, Edit Favorite or New Favorite sheet, its Record
  Pane… save sheet and its alert about a recording first, and any
  sheet in Settings (`AppDelegate.endSheetsForQuit`, tested with a sheet of
  each kind in three windows and one in a Settings window, and with a save
  sheet in `PaneRecordingTests`; the hook from
  `terminate` to it is not
  unit-tested); the panes stay empty, are saved so and show the chooser again
  at the next launch. No sheet comes back when the quit is cancelled (the
  pane's chooser is still there). Every quit path goes through it (⌘Q, the
  quit Apple Event, SIGTERM, the status menu's Quit and End Sessions and
  Quit). A close confirmation sheet holds a quit up. Closing a pane kills its
  session after a confirmation if it is still running or disconnected
  (configurable), through its controller, and also kills a restored
  session that may be alive although it was never attached; an
  unavailable session (no persistent runtime, a removed host) is never
  killed. Closing a window keeps the workspace.
- Closing the last tab in a tab group removes the tab group. Closing the
  last tab group in a workspace (⌘W on its last pane, Close Tab, Close Tab
  Group, the placeholder's Close Pane), or dragging its last tab into
  another workspace, **deletes the workspace**. It has
  no sessions left, so nothing is ended (a dragged tab's sessions go with
  the tab); its window closes and its row leaves every sidebar. A
  confirmation that is asked anyway names it (section 1). This holds for
  the only workspace too: the model may then hold none, the app keeps
  running with its Dock icon
  (`applicationShouldTerminateAfterLastWindowClosed` is false), and a Dock
  click (`applicationShouldHandleReopen` with no visible window), ⌘N,
  *Open Armadale* from menu bar mode or the next launch makes a fresh
  workspace (named "Workspace" again, the name being free). The model
  returns `CloseResult.deletedWorkspace`. The window closes the way Delete
  Workspace closes it: its controller sees the workspace leave the model,
  closes once, reports its close (which the app delegate does not record,
  the workspace being gone) and is released; `ArmadaleAppTests` checks
  this, for ⌘W and for a clean exit. A clean exit in a workspace's last
  pane gets here too (section 4, "Ended"), through the same `closePane`
  followed by the registry's close, which retires the session and removes
  its log and exit file; in menu bar mode the hidden window closes the
  same way and *Open Armadale* with no workspace left makes a fresh one. A
  workspace closed *with* tab groups (the window's close button, ⇧⌘W)
  stays, dimmed, its sessions running, and can be reopened.
- A new workspace's window (⌘N), or a reopened one without a saved frame,
  cascades from the key window. Open windows, their frames, sidebar width,
  and every workspace's selected group, tab and focused pane are in the
  state file, so a relaunch restores them. Window geometry is recorded when
  a move or live resize ends, and, debounced by 500 ms, after a sidebar
  drag or collapse and after a resize that is not live (zoom), so a crash
  loses at most that half second.
- **Full screen.** A full-screen frame is never recorded: while the window
  is in full screen, or entering or leaving it, the recorded frame stays
  the normal one (the frame from just before full screen, else the last
  saved one; `WindowGeometry.recordedFrame`), and `WindowState.isFullScreen`
  (default false; state saved before it decodes as false) records the
  state the window is in or going to. Entering and leaving full screen
  each save once the transition ends, so leaving it records the normal
  frame again. At launch a window that was in full screen opens at its
  normal frame and is shown, its visible sessions start at that size
  (after layout, as always), and then, from the default run-loop mode (so
  after any launch alert is dismissed), it enters full screen. Several
  such windows enter one after another, each when the previous one's
  transition ends (two toggles in the same turn leave the second window
  normal); each becomes its own Space. Every full-screen toggle Armadale
  makes goes through one app-wide serializer
  (`FullScreenSerializer`, owned by the app delegate): launch entries,
  entries on return from menu bar mode, exits for menu bar mode and exits
  before a close. A step starts only when the previous one has finished
  (its transition's completion has run and, for a close, the window has
  closed) and no window is in a transition, a toggle by hand included
  (every window reports its transitions), and always from the default
  run-loop mode on a later turn. A close goes ahead of queued entries; an
  entry whose turn comes in menu bar mode, or for a workspace deleted
  meanwhile, is skipped; a refused toggle still ends its step. Every path
  ends its step, a window closing ends whatever step waited on it, and a
  transition AppKit never ends would hold the queue (no timeout exists).
  A window closed in full screen from outside Armadale's own path
  (⇧⌘W in a full-screen window) still gets AppKit's exit after
  `windowWillClose`, which the serializer does not see. When Armadale
  itself closes a window in full screen it notes the end of that exit, so
  the next step still waits the settle time. Entries are never retried: a
  refused or failed restore entry leaves the window normal, and it is
  then saved as not in full screen. Worst-case timings: entries end about
  0.6 + 0.9 × (N − 1) s after launch for N windows; a close of a
  full-screen window can take about 4–5 s in the worst case (its turn,
  failed exits retried, the closing exit); a return from menu bar mode can
  wait up to 2 s more per window for its Space. From being queued until
  its entry starts a window reports `isFullScreen` true, so a quit before
  then (under a launch alert, say) keeps the flag although showing the
  window at its normal frame reports a move. Entering full screen resizes
  the panes once (one SIGWINCH; a resize while a client is still
  connecting is applied when it attaches), so a window relaunched in full
  screen gives its panes the full-screen grid. A window reopened later
  (from the sidebar) after being closed in full screen opens as a normal
  window, and is recorded so.
- **Closing in full screen.** AppKit sends `windowWillClose` while the
  window is still in full screen and only then `windowWillExitFullScreen`,
  a resize and `windowDidExitFullScreen` (the window no longer visible).
  So a controller reports nothing after `windowWillClose` (its
  `isOpen: false` report is the last), and the app delegate ignores
  reports from a controller that is no longer the workspace's. A window
  whose workspace leaves the model (or is marked closed) **while it is in
  full screen or in a transition** is never closed as it is: closed
  mid-transition, AppKit finishes the transition on its own and puts the
  window back on screen at its normal frame, titled and empty, and the
  launch queue, waiting for that transition, stalls; closed in full screen
  while another window's transition runs, it comes back the same way (the
  close brings an exit, and the two overlap). So such a window takes its
  turn in the serializer (no transition anywhere), leaves full screen, and
  closes when that has ended, as a normal window. Such a window is not
  entered into full screen again while it waits, and leaving menu bar
  mode does not show it. The exit of a
  full-screen window that is not on the active Space fails
  (`windowDidFailToExitFullScreen`, with the style mask already reading
  normal, and AppKit then puts the window back into full screen), so such
  a window is closed in full screen instead, as its own step, which stays
  open until the exit AppKit runs after the close has ended (about 0.1 s;
  at most 1.5 s). A failed exit on the active Space is tried again after
  0.3 s, up to four attempts in all, then the window is closed in full
  screen. The serializer also waits 0.3 s after the last transition before
  starting a step: an exit started just after another window's entry
  fails. The app delegate keeps the controller until
  `windowWillClose`, and the step holds it too. A normal window closes at
  once.
- **Saved frames and screens.** A saved frame whose title bar (the top
  40 pt of the frame) overlaps any screen's visible frame is applied as
  saved: Armadale does not constrain it. AppKit still does, when the
  window is shown: with the default separate Spaces per display, a frame
  spanning the built-in display and an external one comes back entirely
  on the built-in one, and one half off an external display's right edge
  is moved fully onto it; a window cannot be made to span displays by
  restoring its frame. One whose title bar is on no screen but which still
  overlaps one is constrained by Armadale (`constrainFrameRect(_:to:)`)
  to the screen it overlaps most, which brings the title bar on screen
  and fits an oversized frame to the visible area. One that overlaps no
  screen that still exists (a disconnected display) opens like a window
  without a saved frame: the default size, centred (and cascaded when
  reopened from another window). `WindowGeometry.placement` makes the
  decision; it is unit-tested. A state file holding a screen-sized frame
  (saved in full screen by a build before this rule) still opens as a
  screen-sized normal window fitted to the visible area; it is not
  healed. A miniaturized window needs nothing: AppKit keeps its normal
  frame, and minimizing reports no move or resize.
- Reboot or daemon loss simply yields panes in the ended state on next
  launch, with "Respawn All Ended" one click away.

### Quitting with running sessions: menu bar mode

Background (section 13, "macOS 27 background attribution"): any process
that originates from Armadale and outlives it makes the Dock show
Armadale as "Running in Background", prompts the user once to allow or
disallow it, and offers a Dock menu item that SIGTERMs every such
process at once. Nothing a child does after spawn escapes this. What
does escape it is a visible presence: an app that stays running with a
status item is not in the Dock at all, and a quit from that state leaves
no Dock item either. So Armadale does not quit silently with sessions
running; it asks, and the "keep running" answer keeps the app alive in
the menu bar.

- **The question.** `applicationShouldTerminate` counts the sessions
  that may still have a process, by the close-confirmation rule ("What
  counts as running" below): running, disconnected or attention; pending
  only if it may exist; ended or unavailable only while its client still
  reports a live process. With none, quit proceeds plainly
  (detach every client, `.terminateNow`, save). With some, and the
  preference set to *Ask*, an app-modal alert: "N sessions are still
  running" (singular for one), informative text explaining that Armadale
  can keep them running from the menu bar, where it can be reopened or
  the sessions ended later, and that ending them stops every program
  running in them (for one session it says "the session" and "it",
  `MenuBarText.alertInformative(running:)`). Buttons: **Keep Running in
  Menu Bar** (default), **End Sessions and Quit** (destructive),
  **Cancel**. The alert never offers a plain quit that leaves sessions
  behind: that is the path where the Dock's "Stop Running in Background"
  ends them all.
- **Preference.** Settings › General, "When quitting with running
  sessions": *Ask* (default), *Keep running in the menu bar*, *End
  sessions*. The alert has no "don't ask again" checkbox; the setting is
  the only way to skip it. Stored in `Preferences` with the other
  settings.
- **SIGTERM** (logout, `pkill -x Armadale`) never asks and never stays:
  it quits plainly, sessions kept, within the two seconds
  `scripts/check-quit.sh` checks. The handler sets a flag before calling
  `terminate`.
- **Menu bar mode.** Every workspace window is ordered out (not closed:
  the workspaces stay "open" for the next launch and their controllers
  stay alive), the Settings window too; the activation policy becomes
  `.accessory`, so the Dock icon and the main menu go away; a status item
  appears. Panes stay attached (output keeps flowing into their
  surfaces, attention keeps being tracked). Each window's recorded state
  is frozen when it is hidden and reported unchanged until it is shown
  again, so a quit from menu bar mode saves what was on screen. A
  full-screen window first leaves full screen and is ordered out when
  that ends; shown again, it is queued to re-enter full screen, one
  window after another as at launch. (A full-screen window ordered out
  and shown again does come back in full screen, but its title bar and
  toolbar do not: AppKit's full-screen toolbar window comes back
  zero-sized.) Each such exit is a step of the full-screen serializer
  ("Full screen"). A full-screen window on another Space cannot be taken
  out of full screen (its exit fails and AppKit puts it back), so it is
  ordered out as it is, and on return it is brought forward (its Space
  becomes the active one), leaves full screen and re-enters it, which
  restores its title bar and toolbar. This is the usual case, not a rare
  one: switching to the accessory activation policy moves the frontmost
  full-screen window off the active Space too, so after ⌘Q → Keep
  Running every full-screen window gets this treatment on *Open
  Armadale*, one after another, each with a visible Space switch, plus up
  to 2 s per window waiting for its Space to become active. The status
  item shows the app icon's three-pane glyph as a template image,
  generated by `scripts/render-app-icon.swift` into the asset catalog as
  a `StatusItem` image set (18 pt, 1x and 2x), with the attention count
  as text next to it when it is non-zero. Its menu: "N sessions running"
  (disabled), then **Open Armadale**, **Settings…**, a separator,
  **Quit, Keep Sessions Running**, **End Sessions and Quit**. Its tooltip
  names attention when there is some, else "Armadale: sessions running",
  or just "Armadale" when none is running. Menu bar mode stays when the
  last session ends (a clean exit may even delete every workspace
  meanwhile): the status item remains, reading "0 sessions running", and
  the app never leaves menu bar mode or quits on its own. Attention
  notifications still post, and clicking one reopens the app on that
  session. Reopening (the status item, a notification, `open -a`,
  Finder, `applicationShouldHandleReopen`) restores the regular policy,
  removes the status item and shows the windows again, activating the
  app. Attention counts while in menu bar mode are not lost: the Dock
  badge resumes on return.
- **Quit, Keep Sessions Running** is a plain quit from accessory mode:
  clients detached, sessions alive, state saved. The Dock shows nothing
  afterwards (no tile to decorate). Whether launchd lists the daemons
  under Background App Activity in System Settings is not known.
  **The sessions survive only while Armadale is allowed to run in the
  background** (System Settings › General › Login Items & Extensions ›
  Background App Activity, the decision the first-quit prompt records).
  While no decision is stored (Armadale is not in that list yet) nothing
  is ended: about 30 s after the first quit that leaves sessions behind,
  macOS adds Armadale to the list, switched on, and posts a notification
  (macOS 27.2.1; a later quit posts none). One entry governs copies of
  the app at different paths that share Armadale's bundle identifier
  (seen with two ad hoc builds; a Developer ID build was not tried).
  With Armadale switched off there, `loginwindow` asks Background Task
  Management when the app exits, is told no, and force-quits the app's
  coalition, which SIGTERMs every daemon and shell: 5 s after a quit from
  menu bar mode (the exited accessory app counts as "never
  user-visible"), 1 s after a regular quit such as SIGTERM. No prompt
  appears for an accessory-mode quit, switched on or off. Switched on,
  nothing is touched. The app has no way to read that setting, so the
  status menu's promise holds only while Armadale is switched on; the app
  detects the loss afterwards and tells the user, and asks before the
  next such quit ("Background App Activity" below).
- **End Sessions and Quit** ends every session that may be alive, then
  quits, each through its controller (`close()`: its backend's kill, then
  its client), attached or not, shown or not; unavailable sessions (no
  persistent runtime, a removed host) cannot be reached and are left. The quit is cancelled while this runs
  (`.terminateCancel`), then `terminate` is called again with a flag
  that skips the question; `.terminateLater` is not used (the SIGTERM
  deadlock above). The kills run concurrently, so the wait is the
  longest single kill: about 10 s at most for a local session (the
  helper's command timeout), about 10 s for an unreachable host (ssh's
  `ConnectTimeout`; the kill fails and nothing else is tried), and up to
  about 60 s for a host that connects but stalls (30 s for the kill, 30 s
  for removing its log). The alert's text does not promise more.
- **Window close** does not enter menu bar mode; only quit does.

Implementation: `App/MenuBarMode.swift` holds the pure rule,
`QuitDecision.decide(running:preference:context:)` → *quit now*, *ask*,
*keep in menu bar*, *end sessions*, *cancel* or *confirm leaving
sessions* ("Background App Activity" below), the wording
(`MenuBarText`), the status item (`MenuBarStatusItem`) and bringing the
app forward (`AppActivation`, "Activation" below);
`AppDelegate.applicationShouldTerminate` acts on the decision.
`Preferences.quitWithRunningSessions` (key `quitWithRunningSessions`,
values `ask` / `keepInMenuBar` / `endSessions`, anything else reads as
`ask`) backs the General picker. In detail:

- **What counts as running** is the close-confirmation rule
  (`CloseRisk.mayBeRunning`, `SessionRegistry.runningSessionCount()`), not
  the bare status list: a *pending* session counts only if it may exist
  (restored from the last run, or a start was attempted), and a session
  of any status counts while its controller reports a live attached
  process (`CloseRisk.Item.isRunning`). A tab created in
  this run and never shown has no process and is not counted. Every
  session's status comes from its controller; only a restored session that
  is not attached takes it from the launch listing (section 1), which is
  not refreshed until it is attached, so such a session that has ended
  still counts until its pane is first shown. Remote
  sessions count as well, although after a quit they leave no local
  process (the Dock never shows them): the question is about sessions,
  not about the Dock.
- **Forced quits** skip the question: SIGTERM, a launch that cannot go on
  (the fatal state-file alert), and a quit Apple event that carries a
  reason (`kAEQuitReason`: log out, restart, shut down; logout sends this
  event before any signal, and an alert there would hold logout up).
  ⌘Q has no Apple event; the Dock's Quit and AppleScript's `quit` send one
  without a reason, so they ask (`AppDelegate.isSystemQuit`).
- **A quit while in menu bar mode** is a plain quit that keeps the
  sessions, whatever the preference: the status menu's *Quit, Keep
  Sessions Running*, and ⌘Q with the Settings window in front (an
  accessory app still handles key equivalents). While a loss has been
  seen, it asks first when it would leave local sessions running
  ("Background App Activity" below).
- **The quit Sparkle sends to install an update** that Armadale agreed
  to just before (`QuitDecision.Context.isUpdateQuit`, "Updates" below)
  is a plain quit that keeps the sessions, whatever the preference and
  in menu bar mode too, after the forced quits and End Sessions and
  Quit's own quit and before everything else, except that while End
  Sessions and Quit runs it is cancelled like any other.
- **While End Sessions and Quit runs**, every other quit is cancelled
  (*cancel*) except a forced one. The kills run in one task group
  (controllers' `close()` and backend kills), so the wait is the bound
  given above (about 10 s local or unreachable, about 60 s for a stalled
  host). In menu bar mode the status menu's count line reads "Ending
  sessions…" and every item is disabled meanwhile; on the alert path the
  windows stay up, their panes showing *Session Ended* as each finishes.
  Before the final quit the running sessions are counted again
  (`SessionRegistry.sessionsStillRunning()`): a session the pass did not
  cover (a tab opened meanwhile) or one whose pane runs again (a Respawn)
  gets one more pass, then the app quits regardless; a covered session
  shows its controller's state like any other, so one that ended is not
  counted again. A relaunch afterwards shows the ended panes, as after a
  reboot.
- **Showing a workspace window leaves menu bar mode** (`openWindow` calls
  `leaveMenuBarMode()`), so every path back is covered: *Open Armadale*,
  `applicationShouldHandleReopen` (`open -a`, Finder), a notification click
  (revealing its pane opens the window; with no pane left it reopens the
  app), and ⌘N or ⌃⌘A pressed in the Settings window. Leaving restores the
  regular policy, removes the status item, shows every hidden window, and
  sets the Dock badge again from `AttentionCenter.total`.
- **Activation.** The quit alert (a quit sent from the Dock or a script
  comes while another app is active), a fatal launch's alert, *Settings…*
  and *Open Armadale* from the status menu, and Help › Keyboard Shortcuts
  and Help › Acknowledgements, bring the app forward with
  `AppActivation.bringForward()`: when another app is frontmost it calls
  `NSRunningApplication.current.activate(from:options:)` with that app
  (as if it had yielded; *Open Armadale* adds `.activateAllWindows`),
  else `NSApp.activate()`. On macOS 27 the plain `NSApp.activate()` is
  refused while another app is active (cooperative activation, macOS 14
  and later), so a window would open behind the active app's front
  window, drawn inactive, and switching to the regular policy before
  `activate()` is refused the same way; `activate(from:)` is let through.
  `activate(ignoringOtherApps:)` also works but is marked to be
  deprecated and is not used.
  Settings and the Help windows shown from menu bar mode keep the
  accessory policy (no Dock icon), so the menu bar stays the previous
  app's while they are in front; their key equivalents still work (⌘W,
  ⌘Q, editing). Testing artefact: System Events' `frontmost` reports
  false for an accessory app even while it is active (use
  `NSWorkspace.frontmostApplication`).
- **Closing Settings in menu bar mode** (⌘W, the close button) would
  leave an active accessory app with no window, so keystrokes would go
  nowhere: once the close is done the app hides (`NSApp.hide`), which
  gives the previously active app its menu bar and keyboard back
  (`NSApp.deactivate()` does not: the accessory app stays the frontmost
  application). The status item stays while hidden, and every way back
  (`leaveMenuBarMode()`, *Settings…*) unhides. Testing artefact:
  `NSRunningApplication.isHidden` stays false for an accessory app after
  a successful `hide` (`NSApp.isHidden` is true), so the check is that
  the previously active app is frontmost again.
- **Status item glyph**: the lit pane solid, the two idle panes as 1 pt
  outlines, so the lit one stands out in one colour; the panes' bounding
  box is 16 pt inside the 18 pt image, edges snapped to each scale's pixel
  grid (`StatusItem.imageset`, `status_item.png` and `status_item@2x.png`).
  The menu has no separator under the count line, as listed above. The
  button's tooltip names the attention count when there is one.
- **Persistence unavailable** (the fallback runtime): the question is
  still asked, and *Keep Running in Menu Bar* does keep local sessions
  alive (the app keeps running), but any quit ends them then. The status
  menu therefore omits *Quit, Keep Sessions Running* while the runtime is
  not persistent (checked each time the menu opens); *End Sessions and
  Quit* stays.

### Background App Activity

With Armadale switched off under System Settings › General › Login Items
& Extensions › Background App Activity, macOS ends every local session a
few seconds after Armadale quits ("Quit, Keep Sessions Running" above).
No API reads that setting (ServiceManagement's `SMAppService` describes
services an app registers). So Armadale detects the loss after the fact
and tells the user; the wording is hedged on purpose: it says what
happened and what makes macOS do it, never that the switch is off.
`App/LastQuit.swift` holds the record and the pure rule,
`App/AppDelegate+LastQuit.swift` the file reading around it and the
alert, `BackgroundActivityText` (`App/MenuBarMode.swift`) the wording.

- **The record.** Each quit that goes through writes `last-quit.json`
  (section 3, "The last quit"): when, what kind, the boot and login
  session, and the local persistent sessions it left running.
- **The check** (`LastQuitCheck.verdict`, pure, tested as a table), once
  per record, no earlier than 12 s after the recorded quit
  (`LastQuitCheck.delay`). At launch, before any pane is closed, it runs
  at once when that time has passed; a relaunch sooner than that (the
  system's kill comes up to 5 s after the quit, so the sessions may still
  be alive at launch) runs it when the time comes (at most 12 s later,
  also when the clock was set back: `LastQuitCheck.schedule`). It needs only files: for each
  recorded session whether it is alive by the local rule without a
  listing (`ZmxRuntime.isAliveWithoutListing`: a socket and no exit
  record) and the time of the last SIGTERM line in its helper log
  (`ZmxRuntime.lastTerminationSignal(for:)`, section 4, "Housekeeping").
  Verdicts:
  - **undetermined** (nothing said, `lossSeenAt` unchanged): the quit's
    kind is `system` or `endedSessions`; the boot time differs by more
    than 60 s (compared without overflow: the file may hold anything) or
    the audit session id differs, or either is unknown (the
    Mac was restarted or the user logged out since, which ends sessions
    anyway; `kern.boottime` moves a little when the clock is set); no
    session was recorded; the persistent runtime is not available in this
    launch; or no recorded session was ended by SIGTERM in the window and
    none is alive.
  - **ended**, with how many: at least one recorded session has its
    SIGTERM line between 1 s before the quit (the log has whole seconds)
    and 10 s after it. Not "every session": whether the force quit also
    reaches sessions started by an earlier run of the app is not known.
  - **survived**: none was ended that way and at least one is alive.
  Then `quit` is removed from the file (so a crash cannot run the check
  twice), `lossSeenAt` is set to the quit's time (ended) or cleared
  (survived), the file is removed when neither is left, and one `state`
  log line gives the verdict (with the reason when undetermined), whether
  the check ran late, the kind, the number of sessions recorded and the
  number ended. **A check that ran late never clears `lossSeenAt`**: its
  *survived* leaves it as it was (*ended* still sets it). After a quit
  from menu bar mode macOS does not end the old run's sessions when the
  app is running again before its check, 5 s after the quit: a quick
  relaunch finds them alive while the switch is still off (checked live;
  after a regular quit the kill comes within 1 s, before any relaunch).
- **Telling the user.** On *ended*, an app-modal warning alert
  (`runModal()`, after the other launch alerts; SIGTERM still quits under
  it): "macOS ended N sessions after Armadale quit" ("1 session" for
  one), that they were running when Armadale quit and macOS ended them a
  few seconds later, that macOS does this when Armadale is switched off
  in System Settings › General › Login Items & Extensions, under
  Background App Activity, and that switching Armadale on there keeps
  sessions running after a quit, or to keep Armadale running in the menu
  bar instead. Buttons: **Open System Settings**
  (`SMAppService.openSystemSettingsLoginItems()`; the default, answering
  Return) and **Not Now** (Escape). It is shown every time a loss is
  found; there is no "don't show again". A check that ran late shows the
  same alert from the default run-loop mode (so after any alert already
  up is answered), does not bring the app forward, shows nothing once a
  quit is under way, and has no button that answers Return (it can come
  up to 12 s after launch, while the user types into a pane; Escape still
  answers Not Now): `BackgroundActivityText.lossAlert(ended:late:)`. A
  late check that finds a loss decides whether to tell once, when the
  alert would show: if the app is in menu bar mode then, no alert at all
  (an accessory app's modal alert, shown while it is not active, may sit
  behind other windows) and one more `state` line, "loss not told (menu
  bar mode)"; `lossSeenAt` is set, so the next quit from the menu bar
  asks.
- **Before the next quit.** While `lossSeenAt` is set, any quit in menu
  bar mode that would leave local persistent sessions to the system asks
  first, unless it is forced (SIGTERM, the system's quit, a fatal launch)
  or follows End Sessions and Quit: the status menu's *Quit, Keep
  Sessions Running*; ⌘Q with Settings, Keyboard Shortcuts or
  Acknowledgements in front; a quit Apple event without a reason
  (AppleScript's `quit`; the Dock has no tile then) (`QuitDecision`
  `.confirmLeavingSessions(atRisk:)`; the flag and the number of local
  sessions at risk are in its `Context`). The alert, warning style,
  brought forward like the quit question: "macOS may end N sessions when
  Armadale quits", that after an earlier quit macOS ended sessions a few
  seconds later (not "the last quit": `lossSeenAt` outlives undetermined
  checks), where the switch is, and that if Armadale has been switched on
  there since, the sessions will keep running. Buttons: **Open System
  Settings** (default; the quit is cancelled and the app stays in the
  menu bar), **Quit Anyway** (marked destructive, as End Sessions and
  Quit is), **Cancel**. After Cancel (or Escape) the app hides again on
  the next turn if none of Settings, Keyboard Shortcuts or
  Acknowledgements is on screen, by the same rule as closing Settings in
  menu bar mode (`AppDelegate.hidesInMenuBarMode`, "Closing Settings in
  menu bar mode" above): the alert brought it forward, and an active
  accessory app with no window would take keystrokes nowhere. With
  Settings in front (⌘Q typed there) nothing is hidden. After Open System
  Settings it does not hide: System Settings takes activation by itself,
  and `NSApp.hide` hands activation to the previously active app, which
  may land after System Settings and put it behind (checked live with
  Finder in front: System Settings came forward at Login Items, and the
  app stayed in the menu bar). The ⌘Q question (Keep Running in Menu Bar / End Sessions
  and Quit / Cancel) is unchanged: neither answer leaves sessions to the
  system. Nothing is added to the status menu. Remote sessions do not
  count (no local process).
- **Known limits.** A loss is reported at the next launch, not
  prevented. A crash or force quit of Armadale leaves no record, so
  nothing is reported. A restart or logout between the loss and the next
  launch gives *undetermined*. A loss a late check finds while the app is
  in menu bar mode when its alert would show is not shown (above). A launch without the persistent runtime consumes
  the record with *undetermined*. A `kill` by hand, or the Dock's "Stop Running in
  Background", within 10 s of a quit is reported as if macOS's check had
  done it. A session whose pane is closed or respawned before a late check
  runs has lost its log. A quit within 12 s of the previous one, before
  that one's check has run, replaces its record: that check never runs. A
  later helper version may word its log differently; the test against
  the bundled helper pins the line.

### Updates

Armadale updates itself with Sparkle 2.10.1 (a Swift package, one binary
target; `project.yml`). The feed is `https://armadale.dev/appcast.xml`
(`docs/appcast.xml`, section 11), compiled into every build as `SUFeedURL`;
each item points at the notarized DMG of a GitHub Release, signed with
EdDSA (`sparkle:edSignature`) by the key under the keychain account
`armadale`, whose public half is `SUPublicEDKey`. Info.plist also sets
`SUVerifyUpdateBeforeExtraction` (the DMG's signature is checked before it
is mounted) and `SUAllowsAutomaticUpdates` false (nothing is downloaded or
installed without the user), and has no `SUEnableAutomaticChecks` (Sparkle
asks once, at the second launch, "Check for updates automatically?", then
checks once a day while that is on) and none of `SUSendProfileInfo`,
`SUEnableSystemProfiling` and `SUEnableJavaScript`. `SUPublicEDKey` is
set in `project.yml`, so a Release build starts the updater (below); a
build without it never does.
`App/SparkleUpdater.swift` is the only file that imports Sparkle (kept out
of `ArmadaleAppTests`, which does not link it); everything else talks to
the `AppUpdater` protocol and to `UpdateCoordinator` (`App/Updates.swift`),
which holds every decision and is tested through a fake.

- **When it runs** (`UpdaterPolicy`, a table test). Never in a fatal or
  locked-out launch, never without `SUPublicEDKey` (or `SUFeedURL`) in
  Info.plist, never in a Debug build (`UpdaterPolicy.isDebugBuild`, the
  one place that reads `DEBUG`, passed into the rule: a DerivedData copy
  started from the Dock, Finder or a plain `open` without the isolation
  variables would otherwise write Sparkle's settings into the real
  defaults domain, use the installed app's launchd labels and could offer
  to replace itself with the release DMG), and never in an isolated run:
  `ARMADALE_STATE_DIR` set, or a defaults suite (`ARMADALE_DEFAULTS_SUITE`,
  `-ArmadaleDefaultsSuite`), which covers Run in Xcode, test builds and
  `scripts/check-quit.sh`. `ARMADALE_UPDATER_FOR_TEST=1` (for a test
  copy's `LSEnvironment`) lifts the Debug build and the isolated run,
  never a missing key or feed or a fatal launch. The updater (`SPUUpdater` with
  `SPUStandardUserDriver`) starts at the end of
  `applicationDidFinishLaunching`, after the launch alerts; a run where it
  is off logs why (`state`: "updates are off in this run (reason)", the
  reason one of `fatalLaunch`, `noPublicKey`, `noFeed`, `debugBuild`,
  `isolatedRun`), and
  one where Sparkle refuses to start logs the error and stays off. Sparkle
  keeps its own settings (`SULastCheckTime`, its automatic-check answer)
  in the app's standard defaults domain, not in a defaults suite.
- **What a check sends.** One GET of the feed whose user agent is
  `Armadale/<version> Sparkle/2.10.1`; no system profile, no added
  parameters. Sparkle sends a profile when `SUSendProfileInfo` is true
  (in Info.plist or in the user defaults, where its own prompt would
  store the answer; `SUEnableSystemProfiling` only puts that checkbox in
  the prompt). Info.plist has neither, and the profile is made
  impossible in code: `SparkleUpdater` answers
  `allowedSystemProfileKeys(for:)` with an empty list, Sparkle keeps
  only profile entries whose keys are listed (`SPUUpdater.m`
  1299–1315), and with no parameter left the feed URL is used as it is
  (1270–1278). It is the second of the two possibilities: the setting
  could still be on, but there is nothing to send. No
  `feedParametersForUpdater` delegate method exists. Release notes are embedded in the item, so showing them
  loads nothing; the full changelog opens in the browser only on a click.
  An empty feed answers "You’re up to date!" / "Armadale <version> is
  currently the newest version available." (Sparkle's
  `SPUBasicUpdateDriver`, no item counts as on the latest version).
- **Where it is offered.** Armadale › **Check for Updates…** under About
  (enabled while the updater runs and `canCheckForUpdates`; present and
  disabled in a run without it). Settings › General › **Updates**: "Check
  for updates automatically", bound to Sparkle's
  `automaticallyChecksForUpdates` (read again when Settings opens and
  when Sparkle reschedules), with one line, "A check downloads the list
  of versions from armadale.dev. Besides what every web request carries,
  it sends only the version of Armadale and of its updater."; in a run without the updater the
  checkbox is off and disabled and the line reads "Updates are off in
  this run of Armadale." The General tab is 620 × 640 pt.
- **Menu bar mode** (Sparkle's gentle reminders). Outside menu bar mode
  Sparkle shows a scheduled check's update itself. In menu bar mode
  (`standardUserDriverShouldHandleShowingScheduledUpdate` answers no) it
  opens no window: the status menu gains **Update Available…** (after
  Settings…, hidden otherwise; `UpdateCoordinator.reminderPending`),
  which unhides the app, brings it forward (`AppActivation.bringForward()`)
  and asks Sparkle to show the update (`checkForUpdates`, which brings
  the update in focus). The item goes when the update gets the user's
  attention or the session ends. Leaving menu bar mode with an update
  waiting shows it, as Sparkle does when a regular app comes back to the
  front. When an update session ends (Remind Me Later, Skip, Cancel, an
  error) with the app active in menu bar mode and none of Settings,
  Keyboard Shortcuts or Acknowledgements on screen, the app hides again
  by the rule for closing Settings there (`hideIfWindowlessInMenuBar`);
  not right after Open System Settings.
- **The update's quit.** Sparkle installs by quitting the app: its
  helper (`Updater.app`) calls `NSRunningApplication.terminate`, a quit
  Apple event without a reason, which would get the quit question.
  Armadale decides before Sparkle sends it. When the user chooses Install
  and Relaunch, Sparkle asks
  `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)` (once
  per install); Armadale always postpones, and on the next run-loop turn
  (default mode, outside Sparkle's main-queue block, so an alert's modal
  session does not hold up the main actor) decides by
  `UpdateQuitDecision` (`App/MenuBarMode.swift`, a table test):
  - **Nothing to tell** when every running session survives a quit
    (local persistent ones, those on hosts with the persistence helper).
  - **"N sessions will end when Armadale quits to update"** ("1 session"
    for one) when sessions that cannot survive a quit may be running
    (`SessionRegistry.sessionsThatEndAtQuit()`: local ones on the plain
    PTY fallback, ones on a host without the persistence helper, whose
    client carries a persistence note; never one made by the persistent
    runtime): that they cannot keep running while Armadale is closed and
    "If you cancel, the update stays ready and is normally installed the
    next time Armadale quits." Buttons **Install and Relaunch** (marked destructive) and
    **Cancel**.
  - **The loss warning** while `lossSeenAt` is set and local persistent
    sessions would be left to macOS ("Background App Activity" above),
    whether or not the app is in menu bar mode: "macOS may end N sessions
    when Armadale quits", its text, a sentence on sessions that end
    anyway when there are some, and the same last sentence. Buttons
    **Open System Settings** (cancels, and opens Login Items &
    Extensions), **Install Anyway** (destructive), **Cancel**.
  - **Refused**, without a question, while End Sessions and Quit runs or
    a quit is already going through (checked again after an alert).
  Both alerts are warnings brought forward like the quit question. Then
  Sparkle is resumed either way. On yes it calls
  `updaterShouldRelaunchApplication` (yes) and
  `updaterWillRelaunchApplication` just before telling its installer to
  go on and send the quit; that opens `UpdateQuitGate`, and
  `applicationShouldTerminate` lets the quit through
  (`QuitDecision.Context.isUpdateQuit`, after a forced quit and End
  Sessions and Quit, before everything else): clients hang up, sessions
  keep running, nothing enters menu bar mode or ends a session, and the
  last-quit record is written as a user's quit (no new kind; one `state`
  line says the quit installs an update). The gate is one-shot: the
  first `applicationShouldTerminate` that consults it closes it, whatever
  that quit's outcome (`UpdateCoordinator.takeQuitThrough()`; every quit
  path reaches that method once per quit, and End Sessions and Quit's
  second quit is a new one that goes through as its own). It also closes
  when Sparkle's update cycle ends (`didAbortWithError`,
  `didFinishUpdateCycle`) and is never open longer than 60 s, so a later
  ⌘Q gets the usual question even if Sparkle's quit never came or was
  cancelled; without Armadale's yes it never opens. A no is one-shot too:
  the first `updaterShouldRelaunchApplication` after it answers no and
  clears it, since Sparkle asks that before the postpone hook on every
  attempt (`SPUInstallerDriver.m` 515–519) and a no left standing would
  abort the next install unasked. Two limits remain: End Sessions and
  Quit chosen in the moment between Armadale's yes and Sparkle's quit
  cancels Sparkle's quit (closing the gate), ends the sessions and quits,
  and the waiting installer then installs and relaunches Armadale; and
  Sparkle's own retry (Install and Relaunch again after a quit that did
  not happen) does not call `updaterWillRelaunchApplication` again
  (`_notifiedDelegateInstallationWillFinish`, `SPUInstallerDriver.m`
  551–554), so the retry's quit gets the ordinary quit question.
- **Cancel** (and Open System Settings, and a refusal): Armadale answers
  `updaterShouldRelaunchApplication` no, which makes Sparkle abort the
  install session: its "Ready to Install" window (which has no close
  button) closes and nothing is left waiting on the user. Sparkle's
  installer has already prepared the update by then and stays, waiting
  for Armadale to terminate: the update is normally installed **the next
  time Armadale quits, by any path, and Armadale is not reopened**; that
  quit asks and behaves exactly as it would without an update (the
  question, menu bar mode, End Sessions and Quit). Not always: the
  installer's launchd jobs do not outlive a logout or restart; Skip This
  Version at a later check cancels the waiting installer (Install Update
  there asks again); and a waiting installer was not tried with
  Armadale switched off under Background App Activity (section 13 has
  what was seen of an install in that state). Hence "normally" in the
  alert.
- **The relaunch** is a normal launch of the new build through Launch
  Services (`NSWorkspace.open`): it attaches every restored session as any
  launch does, comes up with its windows shown (menu bar mode is never
  restored), and runs the last-quit check on the update's quit like any
  user quit's (usually late, being within 12 s of the quit). Nothing in
  the launch path knows it was an update.
- **Helper copies.** Nothing new: session daemons run from the state
  directory's `bin/`, never from the bundle, so replacing the bundle
  touches no running session; section 13 has the constraint for a later
  helper version.

---

## 9. Keyboard shortcuts

Ghostty's macOS defaults, plus Armadale's hierarchy keys. Armadale-specific
bindings are marked ✱.

| Shortcut | Action |
|---|---|
| ⌘N | New workspace (window) |
| ⇧⌘N ✱ | New tab group |
| ⌘T | New tab in current tab group |
| ⌘D / ⇧⌘D | Split pane right / down |
| ⌘W | Close pane (last pane closes tab) |
| ⇧⌘W | Close window |
| ⌘1…⌘8, ⌘9 | Go to tab N, last tab |
| ⇧⌘1…⇧⌘9 ✱ | Go to tab group N |
| ⌃Tab / ⌃⇧Tab, ⇧⌘] / ⇧⌘[ | Next / previous tab |
| ⌥⌘← ↑ → ↓ | Focus pane in direction |
| ⌃⌘← ↑ → ↓ | Resize pane |
| ⇧⌘↩ | Toggle pane zoom |
| ⌃⌘= | Equalize panes |
| ⌥⌘R ✱ | Respawn all ended sessions in the workspace |
| ⌘↩ | Toggle full screen |
| ⌘K | Clear screen |
| ⌘= / ⌘- / ⌘0 | Font size up / down / reset |
| ⌘C / ⌘V | Copy / paste |
| ⌃⌘S ✱ | Toggle sidebar |
| ⌃⌘A ✱ | Next pane needing attention |
| ⇧⌘P ✱ | Command palette |
| ⌥⌘A ✱ | Activity |
| ⇧⌘\ ✱ | Pane Overview |
| ⌘, | Settings |

Rebinding is out of scope for v1; the table is shown read‑only under
Help › Keyboard Shortcuts. Every binding is a menu item key equivalent, so
System Settings › Keyboard › Keyboard Shortcuts › App Shortcuts can rebind
any of them by menu title without Armadale's help.

Every row is an `NSMenuItem` key equivalent (built in
`App/MainMenu.swift`, which is the shortcut table's source), so the
shortcuts appear in the menus and work whatever has focus, and keys not
bound there reach the terminal; the table shown in the app, Help ›
Keyboard Shortcuts, is generated from these menu items. ⌃Tab / ⌃⇧Tab and
⌘+ are hidden alternates (`allowsKeyEquivalentWhenHidden`) of ⇧⌘] / ⇧⌘[
and ⌘=. ⌘9 goes to the last tab, ⇧⌘9 to the ninth tab group. Show Tab
1…8, Show Last Tab and Show Tab Group 1…9 are hidden commands of the
Window menu (eighteen rows would crowd it; the tab bar shows ⌘N and the
sidebar ⇧⌘N instead); their key equivalents work and the table lists
them, but as they are not visible menu titles, rebinding them in System
Settings › App Shortcuts is unverified. ⌃⌘ arrows move the nearest
divider by 5 % of its split (`moveDivider`). ⌘= / ⌘- / ⌘0 change the font
size of every pane; the size is the stored Appearance setting, so it
persists across launches. ⌘, opens Settings. Commands also in the menus
without a default key: Close Tab, Close Tab Group, Delete Workspace, and
Window › Clear All Attention. (Renaming is inline, in the sidebar and the
tab bar, and has no menu command.)

In an empty pane (section 8, "New sessions") Return opens the New Session
dialog or starts the selected favorite, ↑/↓ select a favorite and Escape
cancels; the dialog's Return is Start. None of these is a menu item.

Window › Next Pane Needing Attention is ⌃⌘A. It is free in this table, in
Ghostty's macOS defaults (`src/config/Config.zig`: Ghostty binds ⌃⌘ only
with arrows, `=`, `f`, `[`, `]` and ⇧⌃⌘J) and in macOS's own shortcuts.
It goes to the next session needing attention after the key window's
focused pane, in sidebar order across every workspace, wrapping around:
its window comes forward (opened if closed), its tab group and tab are
selected and its pane focused, which clears it. Disabled when nothing
needs attention.

---

## 10. Agent sessions

A pane runs whatever the New Session dialog chose. The agent profiles
only add:

- a launch program (`claude`, `codex`) and arguments; the resolved
  `LaunchSpec` is stored on the session, and a respawn takes the profile
  as it is then plus the session's own `SessionOptions` (falling back to
  the stored launch if the profile is gone);
- the per-session options the dialog offers for the agents Armadale
  knows, as a flag table in `AgentIntegration` (section 8, "New
  sessions"); checked against `claude 2.1.304` and `codex-cli 0.163.0`
  (read October 24, 2026), to be re-checked with the rest of this section
  when either is upgraded;
- an **attention** rule: a bell (BEL) or an OSC 9 / OSC 777 notification
  from a session that is not looked at sets its attention (its tab and
  pane show ◐), counts towards the Dock icon's badge, and optionally posts
  a `UNUserNotification`;
- The sidebar's "running / ended / attention" glyphs make a dozen agents
  scannable at a glance.

Whether an agent is idle or waiting for approval would need
agent‑specific hooks and is explicitly left out of v1; the profile model has
room for it. That it is working is known only when it says so:

### Progress

A program reports its progress with ConEmu's OSC 9;4
(`9;4;state;percent`; `TerminalProgress` in `TerminalSurface`). It is the
only sign from which Armadale calls a session *working*; a program that
reports nothing is running, never guessed to be busy from its output.
States 1 and 3 are working (3 without a percentage), 4 is paused, 2 an
error, 0 the end. A report counts for 15 s unless another follows, as in
SwiftTerm's own bar at the top of the terminal, and ends when the session
is no longer attached (`SessionRegistry+Progress`). It is in memory only.

### Attention and notifications

**Attention rule** (`AttentionTracker` in `ArmadaleCore/Attention.swift`,
pure, unit-tested). A session is *looked at* exactly when Armadale is the
active app **and** the session is in the focused pane of the selected tab
of the key window's workspace (`AttentionFocus`). A signal from a session
that is looked at does nothing; from any other session (another pane of the
same tab, another tab, another window, any window while the app is in the
background, any pane while Settings is key) it sets attention. Signals are
BEL and the desktop notification sequences OSC 9 (`9;body`, except `9;4;…`
progress) and OSC 777 (`777;notify;title;body`), as parsed by the surface;
title changes (OSC 0/2) are not signals. Being looked at clears it (the app
coming back with that pane focused, a tab switch to it, a click into the
pane, a notification click, Next Pane Needing Attention). Attention lives
in memory for the app's lifetime: it survives tab switches and closing and
reopening windows, is not saved, and is forgotten synchronously when its
session leaves the model (closed, or retired by a respawn;
`AppModel.onSessionsRemoved`), so no count or badge can stick; a signal from
a session no longer in the model (a bell still in flight from a closed
pane) is ignored. Window › Clear All Attention clears everything. Counts
are sessions (panes), per tab group, per workspace and in total (the Dock
badge).

SwiftTerm delivers bells and titles to the main thread through its event
queue and lets at most one bell through per 100 ms per view; OSC 9/777 are
observed passively and hop to the main actor. None of this depends on the
pane being on screen, or on its pane view ever having been made: every
live restored session is attached after launch (section 4, "Restore at
launch"), so an agent that finishes in a tab nobody has visited since the
relaunch sets attention, badges the Dock and notifies like any other
(tested with a real SwiftTerm surface in no window). The exceptions are
restored sessions that are not attached: one without a saved size (saved
by an older build) until its pane is first shown, those on a host that
needs the user until one of its panes signs in, and those past their
host's cap of attached sessions until shown.

**Notifications** (`NotificationService`, `UserNotificationService`,
`NotificationPolicy`). A signal that sets attention may post a notification:
only when "Notify when an unfocused pane needs attention" is on, only for
sessions whose profile is `.agent` while "Only for agent profiles" is on,
and at most one per session per 2 s (later signals in that window are
dropped; each session's notification also replaces its previous one in
Notification Center). Title: the OSC 777 title when the program gave one,
else the session's title, else its profile's name. Subtitle: "Workspace /
Tab group". Body: the OSC body, else "Finished" (a bell, or no text).
"Play sound" adds the default sound. Permission (alert, sound, badge) is
requested the first time in a run that a session needs attention (once per
run, whatever the notification settings, because the Dock badge needs it),
or when a notification would be posted; never at launch. A denied
permission drops notifications (logged once). A banner is not presented if
the session is looked at by the time it would appear, and a session's
delivered notification is removed when its attention clears. On macOS 27
an app registered with UserNotifications only shows its Dock badge while
its "Badge application icon" setting is on, so the badge needs that
permission too; it is set again when permission arrives. A notification
prompt that is still on screen when the app quits is withdrawn by macOS
and counts as a denial; turning notifications on later is done in System
Settings › Notifications › Armadale.

### What the agents offer (researched, not assumed)

**Claude Code 2.1.292** (sources: `claude --help`; the shipped bundle's
JavaScript read with `strings` from
`/opt/homebrew/Caskroom/claude-code/2.1.292/claude`; the docs at
code.claude.com/docs/en/terminal-config ("Get a terminal bell or
notification"), /settings (precedence: managed, then command line
`--settings`, then local, project, user) and /settings-reference
(`preferredNotifChannel`)):

- Terminal notifications go through the setting `preferredNotifChannel`:
  `auto` (default), `iterm2` (OSC 9 with "title: message"),
  `iterm2_with_bell`, `kitty` (OSC 99), `ghostty` (OSC 777
  `notify;<title>;<message>`, title "Claude Code"), `terminal_bell` (BEL),
  `notifications_disabled`. `auto` picks a method only when `TERM_PROGRAM`
  is Apple_Terminal (bell, if that profile's bell is off), iTerm.app, kitty
  or ghostty; in any other terminal, Armadale included, it sends nothing.
- It notifies when it has waited for input for `messageIdleNotifThresholdMs`
  (60 000 ms by default; a key of the global config `~/.claude.json`, with
  no command-line form), on permission prompts (after a short delay), and on
  sign-in and usage-limit events. There is no terminal signal the moment a
  turn ends.
- `--settings <file-or-json>` loads settings for one session, above the
  user's own files (below managed settings), and `preferredNotifChannel` is
  read from it. **A Claude Code profile with "Signal attention when Claude
  Code needs input (sets the notification channel for this session)" on
  (the default, also for the built-in; `Profile.attentionIntegration`) is
  started with `--settings {"preferredNotifChannel":"ghostty"}`** in front
  of its own arguments; no user file is touched. This overrides the user's
  own channel for sessions started from that profile,
  `notifications_disabled` included; turning the toggle off (Settings ›
  Profiles) keeps theirs.
- Hooks (`hooks.Stop`, `hooks.Notification`, … in settings) run commands;
  `Stop` fires when Claude finishes responding. Claude Code runs hook
  commands in a session of their own **without a controlling terminal**
  (`/dev/tty`: "Device not configured"), while `claude` itself is on the
  pane's terminal. The helper below handles that.

**Codex 0.163.0** (sources: `codex --help` (`-c key=value` overrides
`config.toml` with TOML values); the binary's strings; the source at tag
`rust-v0.163.0`: `codex-rs/config/src/types.rs` (`Notifications` defaults
to enabled, `NotificationMethod` `auto|osc9|bel` defaults to `auto`,
`NotificationCondition` `unfocused|always` defaults to `unfocused`),
`codex-rs/tui/src/notifications/{mod,osc9,bel}.rs`, `codex-rs/tui/src/tui.rs`;
the docs at learn.chatgpt.com/docs/config-file/config-advanced and
config-reference):

- The TUI notifies on turn completion (`agent-turn-complete`; the message
  is a preview of the response or "Agent turn complete") and on approval
  requests, plan-mode prompts and questions, while `tui.notifications` is
  on (the default: `codex-rs/config/src/types.rs` 715–719).
- **The built-in profile passes nothing, and needs nothing.** What the
  defaults do in Armadale, from the source at `rust-v0.163.0`:
  - Method: `TERM_PROGRAM=Armadale` is not a terminal Codex knows, so it is
    `TerminalName::Unknown` (`codex-rs/terminal-detection/src/lib.rs`
    257–261, 377 ff.); `auto` (`types.rs` 721–728) uses OSC 9 only for
    Ghostty, iTerm2, Kitty, Warp and WezTerm and otherwise **BEL**
    (`codex-rs/tui/src/notifications/mod.rs` 22–26, 53–61; `bel.rs` writes
    `\x07`).
  - Condition: `unfocused` by default (`types.rs` 742–746);
    `should_emit_notification` emits only when the terminal is not focused
    (`codex-rs/tui/src/tui.rs` 117–121, used by `Tui::notify` 1018–1020).
    The TUI starts out assuming focused (`tui.rs` 752), turns on focus
    reporting, DECSET 1004 (`EnableFocusChange`, `tui.rs` 262), and
    tracks `FocusGained` / `FocusLost` (`codex-rs/tui/src/tui/event_stream.rs`
    305–313).
  - Armadale **does** answer focus reporting: SwiftTerm (v1.99.0) reports
    the current state as soon as 1004 is set (`Terminal.swift`, case 1004
    of DECSET, ~6638: "Report the current state right away"), and again
    whenever its view becomes or stops being first responder, its window
    becomes or stops being key, or it moves to or out of a window
    (`Mac/MacTerminalView.swift` 973, 1016–1060, 1766–1780). Focused there
    means first responder in the key window, which is Armadale's "looked at"
    rule (a background app has no key window; a pane of another tab is out
    of the window). zmx replays `ESC[?1004h` to a reattaching client, so
    this survives a relaunch.
  - So Codex rings BEL on turn completion and approval requests exactly
    when its pane is not looked at, which is when Armadale sets attention
    (derived from the source above, not run against a real Codex turn).
- Armadale passes no command-line override (`-c
  tui.notification_method=…`): with one, Codex 0.163.0 runs "without the
  shared background server" (a warning on every launch, and no `codex
  agents` or remote control). `tui.notification_method = "osc9"` (the
  message text instead of a plain bell) is offered as an optional user
  setting in the Configure… sheet.
- `notify = ["program", …]` in `~/.codex/config.toml` runs a command with a
  JSON payload (`type`, `thread-id`, `turn-id`, `cwd`, `input-messages`,
  `last-assistant-message`) appended as the last argument, on
  `agent-turn-complete` only. It is a single command, so setting it on the
  command line would replace the user's own `notify`: it is offered only
  as an optional hook.

### The notify helper and how to enable the hooks

`Contents/Resources/armadale-notify` (source `Armadale/Resources/`, POSIX
`sh`): `armadale-notify [--bell] [TITLE [BODY]]` writes
`ESC ] 777 ; notify ; TITLE ; BODY BEL` (or a BEL) to the pane's terminal:
`/dev/tty` if it has a controlling terminal, else the terminal device of its
nearest ancestor that has one (`ps -o tty=`; this is what makes it work
from Claude Code hooks). TITLE becomes the notification's title and BODY
its text. Inside tmux or screen running in a pane it writes to the
multiplexer's terminal, which swallows the sequence (tmux would need
passthrough and DCS wrapping), so it cannot reach the Armadale pane from
there; a bell rung inside tmux reaches it only if tmux passes bells on.
Arguments starting with `{` (Codex's JSON payload) are ignored; control
characters are removed, and `;` in the title becomes `,`; the body
defaults to "Finished". It does nothing outside an Armadale session
(`TERM_PROGRAM` is not `Armadale` and `ARMADALE_SESSION_ID` is unset), so
a hook in global agent settings stays quiet in other terminals, and it
always exits 0.

The Profiles editor's **Configure…** shows the exact text with the
helper's real path. For an app in `/Applications`:

```json
// ~/.claude/settings.json: attention the moment Claude stops
{ "hooks": { "Stop": [ { "hooks": [ { "type": "command",
  "command": "'/Applications/Armadale.app/Contents/Resources/armadale-notify' 'Claude Code' 'Finished'" } ] } ] } }
```

```toml
# ~/.codex/config.toml, optional. notify goes at the top, before any
# [table], and replaces any notify you already have.
notify = ["/Applications/Armadale.app/Contents/Resources/armadale-notify", "Codex", "Turn complete"]

# The message text instead of a plain bell (in your [tui] table).
[tui]
notification_method = "osc9"
```

Remote sessions get the same profile arguments (they work on any host);
the helper exists only on this Mac.

**Not supported:** tmux or screen inside a pane hide the helper's sequence
(above).

**Next Pane Needing Attention** (⌃⌘A) and **Clear All Attention** are in the
Window menu (section 9).

**Not built:** per-agent status beyond attention; changing the agents'
idle threshold; posting while the pane is looked at; a notification for a
session whose profile was deleted under "Only for agent profiles" (it is
not known to be an agent).

---

## 11. Repository layout

```
armadale/
├── project.yml                      XcodeGen spec
├── README.md                        build, run, test and release instructions
├── CLAUDE.md                        points at AGENTS.md
├── Armadale/                        app target (AppKit)
│   ├── App/                         main.swift, ArmadaleApplication (the quit hook), AppDelegate
│   │                                (the type, its state, init, the delegate's entry points) with
│   │                                AppDelegate+Launch, +Quit, +MenuBar, +Windows, +Actions,
│   │                                +Attention (and the notification centre's delegate), +Saving,
│   │                                MainMenu, MenuBarMode (QuitDecision, UpdateQuitDecision,
│   │                                MenuBarText, MenuBarStatusItem, AppActivation: quitting and
│   │                                menu bar mode), InstanceLock (a second process on one state
│   │                                directory), LastQuit (the record a quit leaves and the check
│   │                                at the next launch) with AppDelegate+LastQuit (sessions macOS
│   │                                ended after a quit), Updates (AppUpdater, UpdaterPolicy,
│   │                                UpdateCoordinator, UpdateQuitGate, UpdateSettings, UpdateText)
│   │                                with AppDelegate+Updates, SparkleUpdater (the only file that
│   │                                imports Sparkle; not in ArmadaleAppTests)
│   ├── Windows/                     WorkspaceWindowController, WorkspaceActions (+Recording: the
│   │                                Record Pane… save sheet and its alert; WindowChrome: whether
│   │                                the window's sidebar is showing), InlineRename,
│   │                                ContentViewController (+ PaneContainerView),
│   │                                FullScreenSerializer, WindowGeometry (saved frames and screens)
│   ├── Activity/                    ActivityList (groups, rows and their words), ActivityView,
│   │                                ActivityPopover
│   ├── Overview/                    the Pane Overview: PaneOverviewContainer (its place in the window,
│   │                                its keys), PaneOverviewView, PaneOverviewModel (what it lists, the
│   │                                pictures), PaneOverviewLayout (the grid),
│   │                                PaneOverviewTransition (the panes shrinking into their cards and back)
│   ├── Palette/                     PaletteItem, PaletteCatalog (what the command palette lists),
│   │                                PaletteModel (query, rows, selection), PaletteView, PalettePanel;
│   │                                opened by AppDelegate+Palette
│   ├── Sidebar/                     SidebarView (SwiftUI)
│   ├── Tabs/                        TabBarView, StatusGlyph (+ RecordingDot), HostBadge (SwiftUI)
│   ├── Panes/                       SplitTreeView, PaneView, SessionPlaceholderView,
│   │                                EmptyPaneView + NewSessionPaneView + NewSessionChooser (the
│   │                                chooser), NewSessionSheet + NewSessionForm (the dialog),
│   │                                PaneMenu (the pane context menu builder, PaneThemeBinding,
│   │                                ActionMenuItem), PaneCardStyle + PaneHeaderView (pane cards:
│   │                                geometry and borders, the header and its hosting view),
│   │                                ThemePreview (ThemeMenu, TerminalPreviewView),
│   │                                PulsingDot (a recording's pulsing dot and its common clock)
│   ├── Sessions/                    SessionRegistry (a controller per session, starting;
│   │                                RemoteSessionSupport), SessionRegistry+Ending (closing and
│   │                                ending), SessionRegistry+Status (status and close risk),
│   │                                PaneViewStore (pane views),
│   │                                SessionRegistry+LaunchAttach (restore at launch),
│   │                                SessionRegistry+Remote (a backend and listing per host),
│   │                                SessionRegistry+Delegate, GridSizeRecorder (last grid sizes),
│   │                                SessionRegistry+Recording (recording a pane: the registry's part,
│   │                                RecordingProblem, RecordingFileName),
│   │                                SessionStatus / CloseRisk,
│   │                                AttentionCenter (+ NotificationService, NotificationPolicy)
│   ├── Settings/                    SettingsWindowController, Preferences, SwiftUI tabs
│   │                                (General, Appearance, Profiles, Hosts)
│   ├── Help/                        ShortcutTable, ShortcutsWindowController (Help › Keyboard Shortcuts),
│   │                                AcknowledgementsWindowController (Help › Acknowledgements)
│   ├── Resources/                   AppIcon.icon (Icon Composer document), Assets.xcassets
│   │                                (AppIcon rasters, StatusItem template glyph), Info.plist,
│   │                                Armadale.entitlements,
│   │                                armadale-notify (helper for agent hooks → Contents/Resources),
│   │                                Acknowledgements.txt (third-party notices → Contents/Resources)
│   └── Support/                     ThemeCatalog (built-in + user themes), AppSettings
│                                    (+ SurfaceRegistry.standard), HierarchyDragItem,
│                                    FavoriteDragItem (a favorite dragged in the chooser),
│                                    InlineRenameField, UserNotificationService;
│                                    the shortcut table's source is App/MainMenu
├── ArmadaleAppTests/                tests of the app target's code (unhosted)
├── Packages/
│   ├── ArmadaleCore/                model, PaneLayout ops, SplitTree (+ SplitTreeReconciler),
│   │                                StateStore, StateSaver, StateLock, migrations, AttentionTracker,
│   │                                AgentIntegration, ShellWords, EndedSessionRule,
│   │                                SSHConfigAliases (the aliases of ~/.ssh/config)  (no AppKit)
│   ├── ArmadaleSessions/            PTYProcess, CommandRunner, ZmxSessionDriver (+ Local/RemoteZmxBackend),
│   │                                EphemeralBackend, SSHTransport, RemoteDeployer, ReconnectSchedule,
│   │                                SessionController, LaunchResolver, HelperLocator, HelperInstaller,
│   │                                OrphanReclaimer, RestorePolicy, LaunchAttachPlan (+ LaunchAttachQueue),
│   │                                Asciicast (+ UTF8StreamDecoder), RecordingFileWriter, PaneRecording,
│   │                                TerminalStreamTracker (recording a pane: the format, the writer,
│   │                                the events, where the output stream stands);
│   │                                Sources/ctty-exec
│   ├── TerminalSurface/             protocol, appearance types, SurfaceRegistry, GhosttyTheme parser,
│   │                                ScreenCapture (+ ScreenImageRenderer)
│   └── SwiftTermSurface/            SwiftTerm adapter (depends on SwiftTerm); ScreenSnapshot
│                                    (SnapshotTerminalView, the screen snapshot of section 5)
├── Vendor/zmx/                      fetched binaries (git‑ignored)
├── Vendor/dmgbuild/                 dmgbuild virtual environment for releases (git‑ignored)
├── scripts/                         fetch-zmx.sh, zmx.lock, embed-zmx.sh, check-quit.sh,
│                                    check-state-compat.sh, state-fixtures/ (state fixture
│                                    generators per release, run.sh, README; section 3),
│                                    render-app-icon.swift, release.sh, install-release.sh,
│                                    bump-build.sh, fetch-dmgbuild.sh, dmgbuild-requirements.txt,
│                                    render-dmg-background.swift, dmg/ (settings.py and the
│                                    generated window background), embed-sparkle.sh (build
│                                    phase), sparkle-tool.sh (Sparkle's tools from the pinned
│                                    package), appcast.sh + appcast.py (the feed's items),
│                                    ed25519-verify.swift (an update signature against a
│                                    public key)
├── docs/                            DESIGN.md (the contract), HISTORY.md (why and when),
│                                    index.html, changelog.html, appcast.xml (the update
│                                    feed), CNAME, .nojekyll (the
│                                    website, served by GitHub Pages at armadale.dev; README;
│                                    the changelog page is kept as AGENTS.md says),
│                                    icon/AppIcon.svg (generated master vector)
├── LICENSE, CONTRIBUTING.md         MIT license; contribution terms
├── THIRD_PARTY_LICENSES.md          bundled components' licenses, colour-scheme credits
│                                    (mirrored in Armadale/Resources/Acknowledgements.txt)
├── AGENTS.md                        how to work in this repository (process, rules, test hosts)
├── HANDOFF.md                       where development stopped (status, next step, open items)
└── HANDOFF.local.md                 git-ignored, one per Mac: what is installed and granted there
```

- `ArmadaleCore` and the layout operations are fully unit‑tested with Swift
  Testing and run in a few seconds without a UI.
- `ArmadaleAppTests` tests the app target's own code: the split tree view
  with real SwiftTerm surfaces, the close-confirmation rule, and window
  controller lifetime; `Preferences` (each test in its own defaults suite,
  removed afterwards), `ThemeCatalog`, the shortcut table, settings
  reaching existing panes, the renderer switch and the Settings window;
  the attention center (with a fake notification service), status
  precedence, notification policy, bells and OSC 9/777 fed to real
  surfaces reaching it, and the notify helper on a pseudo-terminal; the
  quit decision, the running-session count, End Sessions against a
  recording backend, system quit events, the menu bar wording and the
  status menu's items; the New Session chooser and form; pane cards, the
  pane menu, pane themes and recording a pane; the tab bar's style, track scrolling and
  middle click; inline rename; the sidebar's focus and shown path; the
  placeholder's keyboard; the clean-exit rule; remote sessions in the
  registry; restore at launch through the registry (`LaunchAttachTests`
  with a scripted local backend, `RemoteLaunchAttachTests` with a scripted
  SSH transport) and panes of sessions attached at their saved size
  (`SavedGridPaneTests`, `RelaunchResizeTests`); the instance lock, the launch's load and save safety, window
  geometry and the full-screen serializer; the acknowledgements file; and
  the DMG's layout and background; the updater's decisions and the feed
  (`UpdatesTests`, `AppcastTests`), the last quit's record
  (`LastQuitTests`) and the form of the changelog page
  (`ChangelogPageTests`). It is unhosted: it compiles the app's sources (all
  but `main.swift`) into the test bundle, so the app itself never
  launches, no state file of the user's is touched, and an inert backend
  starts no session. It is not invisible: a test that presents a sheet
  or an alert on a test window puts that window on screen for about a
  second (the recording tests go through a presentation seam and show
  nothing), and the notify helper's tests start that helper.
- `ArmadaleSessions` has integration tests that spawn a real local zmx
  session, kill it, and assert the state machine. The remote backend is
  tested three ways: with a scripted `FakeTransport` (command lines,
  parsing, 255 → unreachable, exit resolution, deployment), with a
  `LoopbackTransport` that runs "remote" commands on this Mac with a
  private `HOME`, so deployment, create/attach, reconnecting to the same
  shell, the plain-ssh fallback and the interactive sign-in run against the
  real zmx without a network, and against a real host when
  `ARMADALE_TEST_SSH_HOST` is set (README).
- No hosted CI: GitHub Actions is disabled for this repository. The full
  build and test command is run locally before every commit (see README).
- App icon: "Panes". A graphite tile (`#1E2228`) holding three panes, one
  tall on the left and two square on the right in `#4E5666`, with the
  top-right pane lit in the attention coral `#F26B4A`; pane corners are
  concentric with the tile's (radius 64 at inset 168 on the 1024 grid,
  tile radius 232). No cursor, sparkle or network glyph. The icon is
  generated, never drawn by hand: `scripts/render-app-icon.swift` holds
  the geometry and palette and writes `Resources/AppIcon.icon` (two
  layers, idle panes and the lit pane, over an automatic gradient of the
  ground colour; macOS 26 and later render it with the system shape,
  depth and dark/tinted variants), the `AppIcon` set in `Assets.xcassets`
  (16–1024 px rasters on the classic 824-in-1024 grid with a baked
  shadow, for everything else), the `StatusItem` template image set (the
  menu bar mode glyph, section 8) and `docs/icon/AppIcon.svg`. Change the
  script and rerun it; do not edit the generated files.
  `ASSETCATALOG_COMPILER_APPICON_NAME` is `AppIcon` in `project.yml`. The
  badge and status glyphs use their own colours; making the lit coral the
  in-app attention colour as well is an open item.
- Signing: no sandbox entitlement; `zmx` and `ctty-exec` are signed as
  part of the bundle. Release builds are signed with Developer ID, the
  hardened runtime and a secure timestamp by the release pipeline (next
  subsection). Debug builds are ad hoc ("Sign to Run Locally"), and Xcode
  then turns the hardened runtime off although `ENABLE_HARDENED_RUNTIME`
  is `YES`.

### Release pipeline

Team **YJ8LXVCB3T** (an individual Developer Program enrolment; Gatekeeper
names "Donny Kurniawan"); **no crash reporting** (macOS keeps crash
reports under `~/Library/Logs/DiagnosticReports`); the artifact is a
**notarized, stapled DMG**, which is also what the updater downloads
(section 8, "Updates"). The bundle identifier is
`com.tinylittleapps.armadale`, a chosen prefix, not a registered
organisation name.

- **Signing settings** (`project.yml`). `DEVELOPMENT_TEAM` is
  `YJ8LXVCB3T` on the app, `ctty-exec` and the test target. All three
  targets use `CODE_SIGN_STYLE = Manual`, Debug included, so Xcode never
  consults an Apple account or looks for a provisioning profile. Debug
  keeps "Sign to Run Locally" (`CODE_SIGN_IDENTITY = -`) so the build and
  test gate never depends on the keychain; Release sets
  `CODE_SIGN_IDENTITY = Developer ID Application` and
  `OTHER_CODE_SIGN_FLAGS = --timestamp` on the app and `ctty-exec`:
  Developer ID, hardened runtime, secure timestamp. The test target is ad
  hoc in every configuration; it never ships. Both helpers stay without
  entitlements (the `project.yml` comments explain why). `embed-zmx.sh`
  follows the build's identity and hardened flag: under Release it
  receives the Developer ID SHA-1 as `EXPANDED_CODE_SIGN_IDENTITY` and
  `ENABLE_HARDENED_RUNTIME = YES`, so `zmx` is signed with the same
  identity, `--options runtime` and `--timestamp`. The sign-on-copy of
  `ctty-exec` keeps its runtime flag and its empty entitlements.
  `armadale-notify` is a shell script in Resources and is not Mach-O; the
  Linux `zmx` binaries are data.
- **Sparkle in the bundle.** The package (exact 2.10.1, pinned in the
  committed `Package.resolved`; the binary target's checksum
  `4c2e48a3…023a` in Sparkle's `Package.swift` is what SwiftPM checks the
  downloaded XCFramework against) is a dependency with `link: false`:
  `import Sparkle` links the framework Xcode extracts into
  `BUILT_PRODUCTS_DIR`, and Xcode does not embed it. The app target's last
  phase, "Embed Sparkle" (`scripts/embed-sparkle.sh`), copies it into
  `Contents/Frameworks` without `Headers`, `PrivateHeaders`, `Modules`
  and `XPCServices` (Installer.xpc and Downloader.xpc are for sandboxed
  apps), and re-signs `Versions/B/Autoupdate`, `Versions/B/Updater.app`
  and then the framework with the build's identity, keeping Sparkle's
  identifiers, with `--options runtime` whenever the build has the
  hardened runtime and `--timestamp` for a real identity (ad hoc
  otherwise), never `--deep` and never with entitlements. Xcode signs the
  app after it. Xcode's own embed of a package framework was not used: it
  is not a build phase, so a script phase was seen running at the same
  time as its copy and its sign-on-copy (declared inputs did not order
  them), and its sign-on-copy re-signs the framework but not the code in
  it. The Debug bundle therefore has the Release bundle's shape (checked
  with `codesign --verify --deep --strict`). Nothing else in the bundle
  needs signing.
- **Architectures.** The app and `ctty-exec` are arm64 only: macOS 27 has
  no Intel support, and with a macOS 27 deployment target Xcode 27's
  `ARCHS_STANDARD` is `arm64`. `Contents/Helpers/zmx` stays universal, and
  the script checks that, because it is also the binary deployed to
  macOS SSH hosts (`HelperLocator.remoteZmx`, section 6); its x86_64 slice
  is what an Intel Mac host (macOS 26 or earlier) receives.
- **Profile action.** The scheme's Profile action builds Release, which
  needs the Developer ID certificate and carries no `get-task-allow`, so
  Instruments cannot attach to it; profile a Debug build instead, or
  change the action's configuration locally.
- **Third-party notices.** SwiftTerm (linked), `zmx` (bundled) and
  Sparkle (bundled; MIT, with the licenses of the code it carries: bsdiff,
  sais-lite, Ed25519, SUSignatureVerifier, verbatim from its `LICENSE` at
  the tag) require their copyright and license notices in every copy; the DMG is one. They ship in the bundle as
  `Contents/Resources/Acknowledgements.txt`, shown by Help ›
  Acknowledgements (section 8), with the colour-scheme credits; it is a
  plain resource and needs no signing of its own. When a bundled
  component or its notice changes, update `THIRD_PARTY_LICENSES.md` and
  the resource together (`AcknowledgementsTests` fails when the file
  gains a notice the resource lacks; nothing compares either with the
  upstream text, so re-read the upstream LICENSE on a bump). A Release
  build must launch and run sessions: the AMFI concern (a restricted
  entitlement on a helper) is what `scripts/check-quit.sh` against the
  Release app proves absent.
- **`scripts/release.sh`** builds the artifact from a clean working
  tree (refuses a dirty one unless `--allow-dirty`). A preflight, before
  anything is built, checks for `xcodegen`; runs
  `fetch-dmgbuild.sh --check` and stops with "run
  scripts/fetch-dmgbuild.sh" if it fails; checks that the DMG settings
  and background (`scripts/dmg/settings.py`, `scripts/dmg/background.tiff`)
  exist; fails with "a volume named
  Armadale is mounted; eject it first" if one is; checks the working
  tree with `git status --porcelain --untracked-files=normal` (so a
  `status.showUntrackedFiles` setting cannot hide untracked files);
  resolves the signing identity; and (unless `--skip-notarize`) checks
  that `xcrun notarytool history --keychain-profile armadale-notary`
  works; a missing profile prints the `store-credentials` command. It
  then checks the update feed and its key: `project.yml` must carry
  `SUFeedURL: https://armadale.dev/appcast.xml`,
  `SUAllowsAutomaticUpdates: false` and an `SUPublicEDKey` (32 bytes of
  base64), and none of `SUSendProfileInfo`, `SUEnableSystemProfiling` and
  `SUEnableJavaScript`; and Sparkle's `sign_update
  --account armadale -p` (through `scripts/sparkle-tool.sh`, so it needs
  the package fetched by a build) signs 4 KiB of random bytes in
  `build/release-preflight/` with the key in the login keychain, and that
  signature must verify against the public key
  (`scripts/ed25519-verify.swift`, CryptoKit's
  `Curve25519.Signing.PublicKey`), so a missing or wrong key fails before
  anything is built or submitted to Apple; `--skip-notarize` does not
  skip this, and `--skip-update-signature` (below) does. When
  `sign_update` cannot sign, its own output (both
  streams; it prints its errors on standard output) is shown; on success
  nothing of it is printed. It prints a reminder (again at the end) when
  `PersistedState.currentSchemaVersion` is higher than at the last `v*`
  tag: the release notes must say that older versions refuse what this
  one saves. It stops if it cannot read the current version from the
  source, and prints a warning (again at the end) when it cannot read the
  tag's or finds no tag. No option reads the private key from a file. The
  identity is the SHA-1 of the single valid
  `Developer ID Application: … (YJ8LXVCB3T)` identity; with none the
  script fails, and with several (a renewed certificate next to the old one) it fails asking
  for `ARMADALE_SIGNING_IDENTITY=<sha1>`, which is honoured when set
  and must name one of them. Then, in this order:
  1. `xcodegen generate`; `xcodebuild archive` (Release) into
     `build/release/` (git-ignored; the whole directory is removed at the
     start of every run), with its own DerivedData under
     `build/release/`, so a release never reuses development
     intermediates; its log is kept as `build/release/archive.log`. The
     app is taken from the archive's `Products/Applications` (no
     provisioning profile is involved, so `-exportArchive` adds nothing).
     The version and build number are read from the archived app's
     `Info.plist`; the script then fails if the tag `v<version>` already
     exists (bump the versions first) unless `--allow-existing-tag` is
     given.
  2. Verification before anything leaves the machine: `codesign
     --verify --deep --strict --verbose=2` on the app; the app, `zmx` and
     `ctty-exec` are signed by the Developer ID identity with the
     hardened runtime (`codesign -d -vv` shows `runtime`) and a secure
     timestamp, and all three name the same signer; the helpers carry no
     entitlements and the app carries only the sandbox-off entitlement;
     `Contents/Helpers/zmx` is universal. Sparkle's code gets the same
     signature checks (`Contents/Frameworks/Sparkle.framework`,
     `Versions/B/Autoupdate`, `Versions/B/Updater.app` and its executable)
     and must carry no entitlements, and no `XPCServices` (directory or
     link) may be left in the framework. The built Info.plist must carry
     the same `SUFeedURL` and `SUPublicEDKey` as `project.yml`,
     `SUAllowsAutomaticUpdates` false, `SUVerifyUpdateBeforeExtraction`
     true, and none of `SUSendProfileInfo`, `SUEnableSystemProfiling`
     and `SUEnableJavaScript`. Xcode picks the app's identity
     by name; the script requires the app's leaf certificate
     (`codesign --extract-certificates`) to be the resolved identity, and
     signs the DMG with its SHA-1.
  3. Notarize the app first: zip it (`ditto -c -k --keepParent`),
     `xcrun notarytool submit --keychain-profile armadale-notary --wait`,
     fail on anything but `Accepted` (print the log on failure), then
     `xcrun stapler staple` the app. The notary log is fetched for
     accepted submissions too, and any issues (warnings) in it are
     printed.
  4. Build the DMG from the stapled app with dmgbuild (volume "Armadale",
     the app and an `Applications` symlink, UDZO, HFS+, with the designed
     Finder window; see "The DMG window" below), check inside the image,
     sign the DMG with the resolved identity, check it with `codesign
     --verify --strict` and `hdiutil verify`, notarize it the same way,
     staple it. A notarized DMG is built as
     `Armadale-<version>-pending.dmg`.
  5. Final checks: `spctl --assess --type execute` on the app and
     `spctl --assess --type open --context context:primary-signature` on
     the DMG; `stapler validate` on both. Output
     `build/release/Armadale-<MARKETING_VERSION>.dmg`: the pending DMG is
     renamed to `Armadale-<version>.dmg` only after the final `spctl` and
     `stapler validate` checks pass (the
     stapled ticket is inside the file, so the rename does not affect
     it); a failed run never leaves a file with the release name. The
     script prints the suggested tag, an annotated `git tag -a v<version>`
     on the commit that was built, rather than tagging; after an
     `--allow-dirty` build it says to commit and rebuild instead of
     suggesting a tag (based on the tree's state at the start of the run).
  6. Before that rename, the update signature: `sign_update --account
     armadale` on the stapled DMG (the bytes GitHub will serve), its
     length checked against the file, the signature verified against the
     `SUPublicEDKey` **read from the built app** (what installed copies
     verify with), not the keychain's; then `scripts/appcast.py item`
     writes `build/release/appcast-item.xml`: title, `pubDate`,
     `sparkle:version` (the build number), `sparkle:shortVersionString`,
     `sparkle:minimumSystemVersion` (the app's `LSMinimumSystemVersion`),
     `sparkle:fullReleaseNotesLink` (`https://armadale.dev/changelog.html`)
     and the enclosure: `https://github.com/donny/armadale/releases/download/v<version>/Armadale-<version>.dmg`,
     its length and `sparkle:edSignature`. No release notes yet.

  Every check (signatures, stapling, `hdiutil`) fails with a message
  rather than ending the script silently under `set -e`.
  `--skip-notarize` stops after step 2 plus an unnotarized DMG, for
  checking the pipeline without credentials: it still signs the DMG and
  runs the Gatekeeper checks (which reject it with "source=Unnotarized
  Developer ID"), and names it `Armadale-<version>-unnotarized.dmg`, so
  it cannot be mistaken for a release; it signs nothing for the updater.
  `--skip-update-signature` is for a Mac that does not hold the update
  signing key (it stays on the Mac that releases): the key is not asked
  for, every other step runs (Developer ID, notarization, stapling,
  Gatekeeper, `stapler validate`), and the run ends before step 6 with
  `Armadale-<version>-local.dmg`, no update signature and no feed item.
  The app inside is what a release holds, with the feed and the public
  key, so the installed copy updates itself like any other; the DMG is
  for `scripts/install-release.sh` on that Mac and never for publishing,
  since installed copies would refuse it as an update.
- **The update feed** (`docs/appcast.xml`, served at
  `https://armadale.dev/appcast.xml`; section 8, "Updates"). An RSS 2.0
  file with Sparkle's namespace, a short neutral comment (the file is
  served: it names no script or test) and the marker
  `<!-- Items, newest first. -->` under which items go, newest first.
  Items are generated, never edited by hand. `scripts/appcast.sh`, for step 4 of the release
  checklist (after the GitHub Release exists and "Next release" on the
  changelog page has become the version's section), reads
  `build/release/appcast-item.xml`, downloads the release asset, checks
  that it has the signed length and that the item's signature verifies
  against `SUPublicEDKey` from `project.yml`, makes the embedded release
  notes from that version's section of `docs/changelog.html`
  (`scripts/appcast.py notes`: each day's date, then its `<h3>` and `<p>`
  items; an allowlist of what a day of the page holds, `time` with only
  its `datetime`, `div`, `h3`, `p` and `code`, and any other tag or any
  other attribute is refused with the tag named), and inserts the item
  with its `<description>` at the top (`scripts/appcast.py insert`, which
  refuses a build number not higher than the newest in the feed and
  writes a temporary file beside the feed, then renames it over the
  feed). It
  commits and pushes nothing; a push of the feed to `main` publishes the
  update. Options `--item`, `--dmg` (check a local file instead of
  downloading), `--feed`, `--changelog` and `--public-key` exist for
  checking the script on scratch files. `AppcastTests` holds the file's
  form: well-formed RSS 2.0, the namespace, one channel, items newest
  first by build number, each with an X.Y.Z version, a numeric build, a
  minimum system version, the title, a parseable `pubDate`, the
  changelog link, embedded notes with an `<h3>` and no script, style,
  image, frame or `src=`, and one enclosure whose URL is exactly the
  release asset's, with a positive length and a 64-byte signature; no
  "zmx" anywhere, and no script, test or design-document name in the
  served file. The feed with no item passes; its first item is
  0.1.2's. A second test runs `scripts/appcast.py` (`item` twice and
  `insert` into the feed as it was before its first item, in a
  temporary directory, and an older build refused) and checks the
  result with the same rule,
  so the script and the rule cannot drift.
- **`scripts/sparkle-tool.sh <tool> [args…]`** runs `generate_keys`,
  `sign_update` or `generate_appcast` from the pinned package's artifact
  (`SourcePackages/artifacts/sparkle/Sparkle/bin/` under
  `build/release/DerivedData` or the project's default DerivedData),
  passing the arguments on, and says how to fetch the package when it is
  not there. It never runs a tool by itself (`generate_keys` with no key
  creates one: the owner's to run).
- **The update key.** One EdDSA key for Armadale under the login
  keychain's account `armadale` (service `https://sparkle-project.org`),
  made and kept by the owner with `generate_keys --account armadale`,
  exported with `-x` and imported on another Mac with `-f`; its public
  half is `SUPublicEDKey` in `project.yml` (README, "Releasing").
- **`hdiutil` on macOS 27** prints a deprecation warning for `create`,
  pointing at `diskutil image create from` (whose folder images are
  APFS). `hdiutil` still works and is kept; the switch is a later chore.
  dmgbuild runs `hdiutil create`, `attach` and `convert`, and each prints
  the same kind of warning on stderr.
- **Credentials.** The keychain profile `armadale-notary` is created
  once, interactively, by the owner:
  `xcrun notarytool store-credentials armadale-notary --apple-id <id>
  --team-id YJ8LXVCB3T` with an app-specific password. The script
  explains this when the profile is missing. Nothing in the repository
  holds credentials.
- **Versions.** `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` live in
  `project.yml` and are bumped before a release (the build number must
  increase every release); `scripts/bump-build.sh` raises the build
  number by one, or sets it and the marketing version, and can commit the
  bump from a clean tree. The build number stays an integer, not a git
  commit hash: `CFBundleVersion` is compared numerically by Launch
  Services and by updaters; the commit a build came from is the one the
  release's suggested tag points at. A release is a commit; the tag is
  the owner's.
- **State file.** Before a release, `scripts/check-state-compat.sh` must
  pass: no released version answers the new file `unparseable`, and none
  reads it and would lose a key path not listed in
  `scripts/state-fixtures/accepted-drops`; once the tag exists, its state
  fixture is added with the tagged code (section 3,
  `scripts/state-fixtures/README.md`).
- **Identity change.** A Developer ID build has a different code
  identity (designated requirement) from the ad-hoc development build.
  Notification permission is kept per bundle identifier, so it carries
  over. Privacy (TCC) grants, which are keyed by the code requirement, may
  need granting again, and macOS 27's stored Background App Activity
  decision may be asked again. Not a defect; noted for testing.

**The DMG window.** Opening the DMG shows a laid-out Finder window
instead of two icons on white. It is built with
[dmgbuild](https://github.com/dmgbuild/dmgbuild) (MIT), which writes the
window's `.DS_Store` directly, so nothing drives Finder or AppleScript and
the build needs no logged-in UI.

- *Layout.* Icon view, 600 × 400 points (`window_rect` `((200, 250),
  (600, 400))`; dmgbuild documents y as running bottom to top, and Finder
  moves a window that would be off screen back onto it), no sidebar,
  toolbar, status bar or path bar, icon previews off, 128 pt icons with
  13 pt labels below. Positions are Finder's: each icon's centre, in
  points from the top-left of the content area. `Armadale.app` is at
  (150, 200) and the `Applications` symlink at (450, 200); the hidden
  `.background.tiff`, `.VolumeIcon.icns` and `.DS_Store` are placed at
  (900, 900), outside the window, so Finder's "show all files" does not
  put them over the design (dmgbuild writes an `Iloc` for every name in
  `icon_locations`, whether or not it added the file). The
  background is the website's light ground `#F5F5F7`; a 3 pt arrow in
  the website's muted `#6E6E73`, with round caps and an open head, runs
  from x 230 to 370 at y 200, between the two icons (the app icon's right
  edge is at 214, the folder's left edge at 386); the caption "Drag
  Armadale to Applications", system font 13 pt in `#6E6E73`, is centred
  at (300, 320): the icons' labels occupy about 268–286, so 320 keeps a
  clear gap under them. Nothing else: no logo (the app icon itself is the
  first item), no other text.
- *Background.* `scripts/render-dmg-background.swift` draws it with
  CoreGraphics and Core Text (offscreen, no UI) in the same top-left
  coordinates and writes `scripts/dmg/background.png` (600 × 400 px,
  72 dpi), `background@2x.png` (1200 × 800 px, 144 dpi) and
  `background.tiff`, both combined with `tiffutil -cathidpicheck`. The
  three are committed, so a release renders nothing; rerun the script
  after changing it (`swift scripts/render-dmg-background.swift`), never
  edit the images. The settings point dmgbuild at the TIFF; dmgbuild
  copies it into the volume as `.background.tiff` (at the root, not in a
  `.background/` folder) and records it in `.DS_Store` as an alias and a
  bookmark. (dmgbuild can also take a PNG and combine an `@2x` file next
  to it with `tiffutil` itself; the committed TIFF makes that step
  unnecessary, and the TIFF's name has no `@2x` sibling, so dmgbuild uses
  it as it is.)
- *Volume icon.* The plain app icon. `release.sh` builds
  `build/release/dmg/Armadale.icns` with `iconutil` from the 16–1024 px
  rasters of `Assets.xcassets/AppIcon.appiconset`, rather than reusing
  the app's own `Contents/Resources/AppIcon.icns` (compiled by actool
  from the Icon Composer document), which holds only the 16 and 128 pt
  sizes. dmgbuild copies it to `.VolumeIcon.icns` and sets the volume's
  custom-icon flag with `SetFile -a C`.
- *Image.* `scripts/dmg/settings.py` is the dmgbuild settings file (it is
  Python): volume "Armadale", UDZO, HFS+, the app (passed as
  `-D app=…`, copied with `ditto`, so its signature and stapled ticket
  are kept), the `Applications` → `/Applications` symlink, the volume
  icon (`-D icon=…`) and the window above. dmgbuild creates a read-write
  image, attaches it with `-nobrowse` (Finder shows nothing), fills it,
  shrinks it and converts it to UDZO. dmgbuild attaches the scratch image
  at `/Volumes/Armadale` and the background bookmark records that path,
  so the preflight fails with "a volume named Armadale is mounted; eject
  it first" if one is.
- *Checks inside the image.* dmgbuild ignores the exit status of the
  `ditto` that copies the app and of `SetFile`, so before signing the
  DMG `release.sh` mounts it read-only (`hdiutil attach -nobrowse
  -noautoopen -readonly` at `build/release/dmg/mount`) and requires:
  `diff -r` of the archived app and the copy finds nothing; `codesign
  --verify --deep --strict` passes on the copy; on the notarized path
  (the DMG is built from the app stapled in step 3) `xcrun stapler
  validate` passes on the copy; `Applications` is a symlink to
  `/Applications`; `.background.tiff`, `.VolumeIcon.icns` and `.DS_Store`
  exist; `GetFileInfo -aC` on the volume prints 1. It detaches the image
  afterwards, and an `EXIT` trap detaches it when a check fails.
  Then come `codesign` of the DMG, `codesign --verify --strict`, `hdiutil
  verify`, notarization, stapling and the Gatekeeper checks.
- *Pinned environment.* `scripts/fetch-dmgbuild.sh` mirrors
  `fetch-zmx.sh`: it makes `Vendor/dmgbuild/` (git-ignored) a virtual
  environment of `/usr/bin/python3` (Python 3.9.6 on this Mac, from
  Xcode) with `python3 -m venv` (its pip comes from Python's bundled
  ensurepip, so only the packages are downloaded) and installs
  `scripts/dmgbuild-requirements.txt` with `pip install --isolated
  --require-hashes --only-binary :all:` and `PIP_CONFIG_FILE=/dev/null`
  (`--isolated` alone still reads the global and site `pip.conf` and a
  `PIP_CONFIG_FILE`; `/dev/null` makes pip skip every configuration
  file): dmgbuild 1.6.5, ds_store 1.3.1
  and mac_alias 2.2.2, each pinned to the SHA-256 of its PyPI wheel. These
  are the newest releases that support Python 3.9 (dmgbuild 1.6.6,
  ds_store 1.3.2 and mac_alias 2.2.3 and later need 3.10; a newer
  `/usr/bin/python3` works with the same pins, and the script does not
  check the version). The install stores the SHA-256 of the requirements
  file in `Vendor/dmgbuild/requirements.sha256`; a run does nothing when
  that matches the current file, the installed versions are the pinned
  ones and dmgbuild imports, and otherwise (a changed pin or hash, a
  broken environment) rebuilds it from an empty directory. A failed
  install leaves no environment behind. `--check` only verifies, the same
  way. pip checks the wheel hashes at install time; later runs do not
  re-hash the installed files. `release.sh` runs `fetch-dmgbuild.sh --check`
  in its preflight, before the archive, and stops with "run
  scripts/fetch-dmgbuild.sh" if it fails; it runs dmgbuild as
  `Vendor/dmgbuild/bin/python3 -I -m dmgbuild` (isolated mode: no
  `PYTHON*` variables or user site-packages, and no dependence on the
  `bin/dmgbuild` launcher's absolute interpreter path). Nothing from
  dmgbuild ships in the DMG.
- *Not checked without a Finder window.* The `.DS_Store` contents
  (window bounds, view options, icon positions, background reference) can
  be checked by parsing the file with the environment's `ds_store`
  module; how Finder actually draws the window has to be looked at by
  opening the DMG. Whether Finder treats `WindowBounds` as the content
  size or the whole window including its title bar is not documented; if
  the latter, the bottom ~28 points of the background are hidden, which
  is plain ground colour.

---

## 12. Build order

The steps, in the order they were built:

1. **Skeleton**: XcodeGen project, packages, the `ArmadaleCore` model,
   `PaneLayout` operations, `StateStore` with migrations.
2. **One pane**: `PTYProcess` with the `ctty-exec` helper,
   `EphemeralBackend`, `SwiftTermSurface`, one window with one shell pane.
3. **Persistence**: zmx bundling, `LocalZmxBackend`, restore on relaunch,
   Session Ended, Respawn.
4. **Hierarchy**: sidebar, tab groups, tab bar, splits, shortcut table,
   drag and drop, multiple windows.
5. **Settings**: window, appearance, profiles, themes, renderer switch.
6. **Remote**: `SSHTransport`, host deployment, `RemoteZmxBackend`,
   reconnect, Hosts settings.
7. **Agents**: Claude / Codex profiles, attention, notifications.
8. **Menu bar mode**: the quit question and accessory mode (section 8,
   "Quitting with running sessions").
9. **Ship**: Developer ID signing and `scripts/release.sh` (section 11,
   "Release pipeline").
10. **New Session**: empty panes, the chooser, the New Session dialog and
    favorites (section 8, "New sessions").

All ten steps are complete. `docs/HISTORY.md` and `HANDOFF.md` hold their
record: the plan's detail, how each step was built and reviewed, and its
commits. Later work is not numbered here: `HANDOFF.md` says what is next,
and each piece goes through the loop in `AGENTS.md` as a step did.

---

## 13. Risks and open points

- **Recording a pane** (sections 5, 7 and 8). What the first frame
  (`screenSnapshot()`) does not capture: the scrollback (a recording
  starts with what is on screen); the primary screen while the alternate
  one is active (a program that leaves the alternate screen during the
  recording leaves the player on a blank primary screen, where the pane
  shows what was there before; the same limit as a reattach's replay,
  section 4); hyperlinks (OSC 8) and images; the soft-wrap marks of
  wrapped lines (a later resize may reflow them differently in a player);
  the active character set and the shift state (SwiftTerm keeps `charset`
  private: a program that switched to line drawing with `ESC ( 0` before
  the start draws letters in a player until it switches again); what
  DECSC saved besides the position and the pen (its origin mode,
  wraparound and character set are internal: the snapshot saves the
  cursor with origin mode off and wraparound as it is now); tab stops,
  insert mode, left and right margins, colours the program changed (OSC
  4, 10, 11), the title, the cursor's style, and the modes that only
  change input (keypad, cursor keys, mouse, bracketed paste);
  `defaultInvertedColor` in a cell is written as the default colour.
  Taking it scrolls a pane that was scrolled back to its live bottom.
  A recording asked for while the program's output has stopped inside a
  sequence or a character does not start until the output reaches the
  end of it (section 7): measured on a pty with reads of at most 1024
  bytes, 28 % to 57 % of the batch boundaries of colourful output fall
  inside one, so about every second Record on a streaming agent waits,
  usually for the next batch. Output that never comes back between
  sequences (a program that stops halfway through, an endless DCS or
  image) leaves the recording pending, shown as recording, with nothing
  in the file but, when it ends, the header. The tracker copies SwiftTerm
  1.99.0's framing; a SwiftTerm upgrade must re-check it (the type's
  comment lists what was copied, `docs/HISTORY.md` the lines), and it
  does not copy SwiftTerm's limits on OSC strings over 1 MB and APC
  strings over 65 MB, nor one SwiftTerm quirk: after a RIS inside one
  parse call SwiftTerm does not save its parser state at the end of that
  call (`EscapeSequenceParser.swift`, `reset` about lines 824–830 and the
  early return about lines 1434–1439), so a sequence left open at the end
  of the same batch is dropped (`"ok\ec\e"` then `"[31mC"` prints
  `[31mC`). With a recording pending across a RIS split over two reads,
  the cut feeds the RIS on its own, the following sequence survives, and
  the pane differs from what it would show without a recording, in the
  right direction. `RecordingDifferentialTests` names the case and
  expects it. Feeds the app makes to the surface itself (hiding
  the cursor under a placeholder) are whole sequences made at a point
  between sequences, never while a recording can start.
  A reattach's replay (automatic, after a flood, a reconnect, a Retry)
  lands in the recording, scrollback and all, as the pane shows it. A
  recording has no size limit: it grows with the output for as long as it
  runs; what bounds it is the writer's backlog (32 MB not yet written ends
  it as a failure) and the disk (a full disk ends it, with whole lines
  only). A quit waits at most one second for recordings' files; a disk
  or volume that stalls longer keeps what was written. Players differ
  from SwiftTerm in details (width tables, reflow), so a player may lay
  out a wide or ambiguous character or a resize slightly differently from
  the pane; the tests play back on SwiftTerm.
- **Pane headers preference.** Pane cards (section 8) always show their
  header row; a "Show pane headers" preference that keeps the cards and
  gutters but drops the row is deferred. When it comes, the pane context
  menu needs another entry point while headers are hidden.
- **New Session.** 0.1.0 and 0.1.1 refuse every schema-2 file by version
  (section 3), so a file holding an empty pane never reaches them as
  damaged. The Codex and Claude flag names are
  version facts and will rot; the chooser adds one more "pane without a
  terminal" state whose focus and first-responder behaviour must match
  the placeholder's. The empty pane is made first responder on every
  focusing path, which `NewSessionChooserTests` tests.
- **zmx maturity.** It is pre‑1.0 (0.8.x) and built with a pre‑release Zig.
  Pinning a release and running a private copy limits exposure. There is
  **no version handshake** between client and daemon: the wire format is
  frozen by tests (8‑byte header, 552‑byte info struct, non‑exhaustive tag
  enum), and upstream's README states that an IPC change "will kill all
  your sessions". Armadale therefore keeps the previous `zmx-<ver>` copy in
  its bin directory across an update, attaches daemons with the version that
  created them (recorded on the `Session`), and only retires an old copy
  when no session references it. Newer‑client‑against‑older‑daemon calls
  time out rather than fail fast, so control commands carry a timeout.
  Spared sessions (section 4, "Housekeeping") have no recorded version, so
  an update that changes the helper version removes the copy that created
  them; they keep running, but listing and ending them with the newer
  copy is unverified and may time out.
- **Old builds and a future helper version** (not solved). 0.1.0 and
  0.1.1, opened on a state directory a newer build uses, refuse the newer
  file but first run their helper installer with no recorded versions
  (section 3, "What a refusing build does"): it removes every
  `zmx-<version>` copy in `bin/` other than their own `zmx-0.8.1`. While
  the bundled helper stays 0.8.1 the newer build puts its copies back at
  its next launch and nothing is lost. Once a newer build ships another
  helper version, a 0.1.x launch would remove the copies that live
  sessions of that version were started from: the daemons keep running,
  but the newer build would have to restore its own version's copy, and
  any older version's copy still referenced by a session would be gone. A
  future helper bump has to account for this. The same installer also
  removes every `ctty-exec-*` copy but its own, so a newer build's
  `ctty-exec-<its version>` goes too (once the app version differs from
  0.1.x's). That matters when both run at once, which nothing prevents
  because 0.1.x takes no lock: the newer build's running exit recorders
  keep their open copy, but a session it starts after that cannot run the
  missing copy until its next launch reinstalls it (inferred from the
  installer and launch code, not seen). The updater does not make this
  worse: Sparkle refuses to go down a version, and an update replaces
  only the bundle, never `bin/`. It does make a helper bump reach every
  install within a day, so the bump must keep the previous `zmx-<ver>`
  copy for sessions started by it (section 4, "Bundling").
- **The updater and Background App Activity** (seen once, in the live
  test of November 16, 2026). Sparkle's installer runs as two launchd
  jobs the app submits with `SMJobSubmit`
  (`<bundle id>-sparkle-updater` and `-sparkle-progress`;
  `InstallerLauncher/SUInstallerLauncher.m`), which must outlive the
  app's quit to replace the bundle and relaunch it. With Armadale
  switched off under Background App Activity, macOS ends what the app
  leaves behind about one second after a regular quit. An update
  installs all the same: in the one run in that state the bundle was
  replaced and the new build was up within a second of the quit, and
  the sessions the quit left behind stayed alive (a plain quit in the
  same state ended a session within two seconds). That a relaunch is
  always that quick is not established (a larger bundle, a slower disk;
  the test builds were ad hoc signed), so the warning before such an
  update stays; and an installer left waiting after Cancel was not
  tried in that state. Sparkle's issue tracker has nothing on it.
- **The update's quit, two limits** (section 8, "Updates"): End
  Sessions and Quit chosen between Armadale's yes and Sparkle's quit
  ends the sessions and the installer still relaunches Armadale; and a
  retry of Install and Relaunch after a quit that did not happen gets
  the ordinary quit question, because Sparkle tells the delegate only
  once (`SPUInstallerDriver.m` 551–554).
- **After Cancel** the install at the next quit is not guaranteed: the
  installer's jobs end with a logout or restart, and Skip This Version
  cancels them.
- **The feed URL is compiled into every build** that ships
  (`SUFeedURL`, `https://armadale.dev/appcast.xml`): the domain and the
  file must stay served for as long as any install exists, and a push of
  `docs/appcast.xml` to `main` publishes an update to all of them at
  once, so an item goes in only after its GitHub Release exists
  (`scripts/appcast.sh` checks the asset).
- **The update key.** Losing the private key (keychain account
  `armadale`) means no update can carry a signature that installed
  copies accept. Sparkle's key rotation still lets one update change
  the EdDSA key, but not the Developer ID certificate at the same time;
  with `SUVerifyUpdateBeforeExtraction` only when the archive is a
  Developer ID signed disk image, which Armadale's is (Sparkle's
  documentation, "Rotating signing keys"). A renewed certificate of
  the same team still satisfies Armadale's designated requirement
  (bundle identifier and team), so it is not such a change; to be safe,
  a release that replaces a lost key keeps the certificate of the
  release before it (the current one expires on February 1, 2027). A leaked key alone does not let anyone install code:
  the update must also pass the code-signing check against Armadale's
  designated requirement (team `YJ8LXVCB3T`). The owner keeps the key
  backed up (README, "Releasing"); nothing in the repository holds it.
- **Replay fidelity.** Reattach replays a libghostty‑vt snapshot (verified
  for scrollback, colours and the alternate screen). SwiftTerm renders it as
  ordinary VT output. Anything odd in it is the earliest signal that a
  different renderer is worth building. The first attach to a fresh
  session gets no replay, which is why creation attaches twice.
- **Lost exit codes.** zmx discards the program's exit status; a recorder
  around the program writes it next to the session (section 4, Ended), a
  clean exit closes its pane, and the placeholder shows the status
  otherwise. Still unknown: sessions that have no recorder (created by an
  older build), a session ended from outside (zmx kill, the daemon
  killed, a hangup, a reboot, a SIGKILL of the recorder) and the
  plain-ssh fallback when ssh itself fails; the placeholder then says only
  that the session is no longer running. On hosts a normal exit with
  status 128 or more cannot be told from a death by signal and is read as
  one.
- **Unbounded client buffering** in zmx 0.8.1 (see section 7, "zmx
  floods"): backpressure cannot reach a program inside a persistent
  session. When the session client's buffered backlog grows past ~16 MB,
  Armadale drops that client and reattaches to a bounded snapshot, so
  output produced in that window is skipped; this only happens when the
  renderer is genuinely far behind, not on fast output that is being
  rendered. A zmx release with a bounded client buffer, or one that stops
  reading the daemon while stdout is blocked, would make this unnecessary.
- **Alternate-screen replay** drops the primary screen and scrollback from
  the pane (section 4).
- **Every restored session attached at launch** (section 4, "Restore at
  launch"). Each live restored session with a saved size has a client, a
  surface and its output parsed on the main actor whether or not anyone
  looks at it. Measured in a test harness (not yet in the app), 20
  sessions attached with 5,000 lines of output each: about 1.3 MB per
  session in the app (controller and SwiftTerm surface, whose own
  scrollback is SwiftTerm's default of 500 lines) and 2.4 MB per client
  process; the daemons (about 8.7 MB each) existed before. Busy agents in
  tabs nobody looks at cost the main actor their output, as any attached
  session not on screen always did (a tab visited once and left costs the
  same; measured November 14, 2026, `docs/HISTORY.md` section 8). With five
  hidden sessions each printing 50 MB, an optimized build stays at about
  90 % CPU while the output lasts and is idle 2 s after it ends, with
  accessibility round trips of about 0.2 s; a Debug build cannot keep up,
  its clients grow to the flood limit and are reattached again and again,
  round trips take about 9 s, and after the output ends it still parses
  what the clients hold (up to 16 MB each) for 2 to 4 minutes. Quitting
  under that load took 0.05 to 0.65 s in these runs. On a host, every
  attached session is one more ssh session over the shared connection,
  and sshd allows 10 per connection by default (`MaxSessions`). The
  launch keeps at most 6 of a host's sessions attached (section 4), so
  only panes the user shows can pass ten; past it ssh opens a separate
  connection for each further client or command. Both hold with key
  authentication. On a host that asks for a password each separate
  connection needs its own sign-in, and a close's kill sent without
  one is lost; not verified. A local session whose daemon is stopped is attached to a
  client that shows nothing until it runs again, and is never taken for
  ended while its socket exists (section 4); a host has no such fallback.
- **SwiftTerm under Swift 6.** It is not annotated for strict concurrency.
  The adapter confines it to the main actor with `@preconcurrency import`,
  and the swappable surface means a cleaner renderer can replace it later.
  SwiftTerm 1.99.0 is a preview of 2.0 with an API break; a Ghostty-based
  second renderer over `Lakr233/libghostty-spm` (the one wrapper with
  host-fed I/O) is a pending decision recorded in `HANDOFF.md`.
- **macOS 27 background attribution.** Every session process originates
  from Armadale, so after quitting with live sessions the Dock shows
  Armadale as "Running in Background", the first such quit prompts the
  user to allow or disallow it, and the Dock's "Stop Running in
  Background" item sends SIGTERM to every session process at once (one
  click ends every session). Disclaiming responsibility at spawn
  (`responsibility_spawnattrs_setdisclaim` in `spawnOnPTY`) and starting
  the work through `launchctl submit` change nothing: launchd keeps the
  attribution across fork, exec, disclaim and job submission. Armadale
  asks before quitting with running sessions and otherwise stays in the
  menu bar (section 8). The findings are in `docs/HISTORY.md` (Part 1,
  October 19, 2026). Menu bar mode
  avoids the Dock indicator and its stop item, and no prompt appears for
  a quit from it (with a decision stored), but the stored allow decision
  governs the sessions all the same. With Armadale switched off under
  Background App Activity (what Don't Allow on the first-quit prompt
  records), `loginwindow` force-quits the app's whole coalition 5 s after
  a menu bar mode quit and 1 s after a regular quit ("BTM said this
  application is not allowed to run background processes"), so every
  local session dies; switched on, nothing is touched. No API reports the
  decision. Armadale detects the loss at the next launch from a record
  written at quit and the helper's log, tells the user, and asks before
  the next quit from menu bar mode that would leave local sessions to the
  system (section 8, "Background App Activity"). It cannot prevent the
  loss, and it misses one after a crash or force quit of Armadale, or
  with a restart or logout before the next launch. The check depends on
  the helper's wording of its SIGTERM log line, pinned by a test against
  the bundled helper; a helper update that changes it silently turns
  every verdict into *undetermined* or *survived*.
- **Socket path length** on macOS (104 bytes) constrains where the runtime
  directory lives; handled with the fallback in section 4, "Isolation".
  zmx does not resolve symlinks, so a symlinked short directory is an
  alternative if ever needed.
- **Remote deployment trust.** Armadale writes a binary into the user's home
  on remote hosts. This is explicit in the Hosts UI, versioned, verified by
  SHA-256 where the host can, and confined to `~/.armadale` (0700).
- **Host keys and prompts.** Control commands never prompt (BatchMode). An
  unknown host key, a passphrase or a password is answered in the pane by an
  interactive sign-in that leaves the shared connection up (section 6); a
  *changed* host key makes ssh refuse, and its warning is what the pane
  shows. A master that dies (network change, sleep) takes every pane on
  that host with it; they reconnect on the schedule.
- **Agent forwarding** is not supported in v1 (no `-A`); a user's own
  `ForwardAgent` in `ssh_config` applies to the connection that becomes the
  master, which is usually a control command.
- **Login shells**: remote command lines are single-line POSIX `sh`
  scripts and are verified to parse under tcsh, sh and zsh; fish is not
  tested. Inside a session, csh and tcsh as the user's `$SHELL` get
  `$SHELL -c '<program>'` instead of `-l -c` (they refuse `-l` with other
  flags); a loopback test starts a program that way.
- **Windows hosts are unsupported**, as are other systems and
  architectures than Linux and macOS on ARM64 and x86-64: sessions there
  are plain ssh shells that end when Armadale quits. A host whose shell
  start-up files print text when run non-interactively still works (the
  classification skips it), but a remote `.bashrc` that asks for input
  would hang the attach until its timeout.
- **Remote floods**: the zmx client's unbounded buffer (section 7) is on
  the host; Armadale cannot see or bound it.
- **Agent integrations drift.** What section 10 relies on was read from
  Claude Code 2.1.292 (the `--settings` argument and its
  `preferredNotifChannel` values) and Codex 0.163.0 (its defaults: BEL in an
  unknown terminal, only while unfocused). A later version may rename
  channel values, change the defaults, or start hooks differently; section
  10 records the sources and lines to check again. The notify helper only
  relies on a terminal device somewhere up the process tree.
- **Environment scrubbing** (section 4) removes an exact list of
  variables that identify the session Armadale was started from (other
  terminals, Claude Code 2.1.292's own child markers). It never removes
  configuration a user may rely on (API keys, config directories, provider
  switches); a new agent version adding markers would need adding to the
  list.
