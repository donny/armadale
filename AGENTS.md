# AGENTS.md — how to work in this repository

Durable rules for any agent (or person) working on Armadale. Where
development currently stands, what is next and the open items are in
`HANDOFF.md`, which is updated whenever work pauses. The design contract,
what is true now, is `docs/DESIGN.md`; why and when (the change log, and
the history of each design section under the same section numbers) is
`docs/HISTORY.md`; build and run instructions are in `README.md`. Read
`HANDOFF.md` and `docs/DESIGN.md` before changing code, and the part of
`docs/HISTORY.md` on the sections you are about to change. What is
installed and granted on the Mac at hand is in `HANDOFF.local.md`,
which is git-ignored ("Test hosts and tools" below); read it before
anything that depends on the Mac: a live test, the SSH tests, a
release.

## Build and test

```sh
scripts/fetch-zmx.sh     # once; pinned zmx into Vendor/zmx (git-ignored)
xcodegen generate && xcodebuild -project Armadale.xcodeproj -scheme Armadale \
  -destination 'platform=macOS' -skipPackagePluginValidation \
  -onlyUsePackageVersionsFromResolvedFile build test
```

That command must pass with **zero warnings** (Swift 6 strict concurrency,
warnings as errors on our targets) before anything is committed. There is
no CI; GitHub Actions is disabled for this repository, so the local run is
the gate. The built app is under
`~/Library/Developer/Xcode/DerivedData/Armadale-*/Build/Products/Debug/Armadale.app`.
Per-package: `cd Packages/<name> && swift test`. The SSH integration tests
need a host; see "Test hosts" below.

The editor's SourceKit index often reports "No such module 'ArmadaleCore'"
or similar in the app target. That is the indexer, not the build; trust
`xcodebuild`.

## The process

Each step of the build order (`docs/DESIGN.md` §12) goes through the same
loop, and it has worked well:

1. An **implementer** agent (the latest Opus: Opus 5.5 as of November
   2026) builds the step from `docs/DESIGN.md`, writes tests, updates
   DESIGN.md where it deviates, does a first live check, and reports. It
   never commits.
2. A separate **reviewer** agent (the same model) reads the diff, is told
   to be adversarial, verifies the implementer's claims with evidence, and
   does its own live keystroke checks. It reads the comments in the
   diff as well as the code: a comment the change made untrue is a
   finding. It never commits or fixes.
3. Findings go back to the implementer as a numbered fix list with
   decisions already made (blocker / medium / low); it fixes and re-verifies.
4. The coordinating session runs the full build and test command itself,
   checks for stray processes, checks that a change a user would notice
   is on the changelog page ("The changelog page" below), commits
   `Step N: …` on `main` with no Claude attribution (no `Co-Authored-By`
   trailer, no "Generated with" line), pushes, and notifies the owner.

A change of a few lines (a fix a live check turned up, a flag on a
script, an accessibility action) has been made by the coordinating
session itself, on the owner's go-ahead for it: the gate, the documents
and, where it shows on screen, a live check apply all the same, and its
Part 1 entry in `docs/HISTORY.md` says who made it and that no separate
reviewer read it.

The owner wants to give the go-ahead before each step starts, and
sometimes runs other UI-driving agents on this Mac. Ask before starting a
step; pause immediately if asked. When work pauses, update `HANDOFF.md`:
it holds where things stand and the open items. The account of a
finished change (what was built, how it was checked, what was found on
the way) goes to the end of Part 1 of `docs/HISTORY.md`, with one line in
HANDOFF's status list. That list holds the changes since the last
release; the older ones are the headings of Part 1. Open items,
not-checked-live lists and pending decisions stay in HANDOFF until they
are resolved; then remove them there and say so in the Part 1 entry of
the change that resolved them. HANDOFF says what is open and points to
the account; the account itself (an investigation, a comparison, what
was measured) belongs in HISTORY. Nothing about a particular Mac goes
into HANDOFF: it goes into `HANDOFF.local.md`.

## The changelog page

`docs/changelog.html` (https://armadale.dev/changelog.html) tells the
people who use Armadale what changed, newest first. It is a static
page kept by hand, and it is the third account of a change, the short
one: `git log` has every commit, `docs/HISTORY.md` has how and why,
and the page has what a user would notice. **A change a user of the
app would notice gets its item on the page in the commit that makes
the change**; with the process above, the implementer writes it and
the coordinating session checks it before committing. A change nobody
using the app can see leaves the page alone.

- **What goes in:** a new feature; a change in how something behaves
  or looks; a fix for something a user could have met in a released
  build; anything a user has to know before updating (a saved layout
  that older versions refuse). **What stays out:** refactors, tests,
  scripts, the release pipeline, documents, rules for agents, live
  checks, build number bumps, and a fix to something that has not been
  released yet (that belongs in the item of the thing it fixes).
- **How much.** The owner wants the page short. One item per change
  as a user would name it, never one per commit: a title of a few
  words (`<h3>`) and at most one short paragraph of one or two plain
  sentences (`<p>`; a small change has the title alone). No type
  names, file names, commit hashes or names of internals, and nothing
  about how it was built or checked. A day of work is one to three
  items; when a day has more, they are too small, so merge them or
  leave the smallest out. When later work changes something that is
  still under "Next release", rewrite its item to say how it ended up
  and move it to the day that work was finished, rather than add a
  second item.
- **Where.** New work goes into the first section, "Next release", in
  the `<li>` of the day it was committed: one `<li>` per day in a
  section, newest day first, with the date written out ("November 16,
  2026") and the ISO date in `datetime`. When a release has used that
  section up, start it again; the comment at the top of the page's
  `<main>` has the markup for a day and for the section.
- **At a release** (README, "Releasing", step 4), once the GitHub
  Release exists: "Next release" becomes the version's section, with
  the version as its heading, `v<version>` as its id, the release date
  beside the heading, and the "Latest release" pill, which the release
  before gives up. The GitHub Release's notes are written from that
  section.
- The page is user-visible text, so the product rules hold: "the
  persistence helper", never the runtime's name.

`ChangelogPageTests` (in `ArmadaleAppTests`, so in the gate) holds the
page's form: sections and days newest first, dates that are real and
written out, one section marked as the latest release, and the
runtime's name nowhere on the site. No test can tell that an item is
missing or too long; that is on whoever commits.

## Rules learned the hard way

**Live UI testing (keystrokes, clicks, screenshots).** Other agents and the
owner share this Mac's screen. Before *every* synthetic keystroke or mouse
event run both checks and proceed only if the screen is unlocked and the
expected app is frontmost:

```sh
/usr/bin/swift -e 'import Quartz; if let d = CGSessionCopyCurrentDictionary() as? [String: Any] { print("locked:", d["CGSSessionScreenIsLocked"] ?? 0) }'
osascript -e 'tell application "System Events" to get name of first process whose frontmost is true'
```

If either fails, stop all live testing, quit the app, clean up, and report
how far you got. Never activate the app in a loop. Do not launch the app
at all unless the owner has said the Mac is free (an idle-time gate of
three minutes via `ioreg -c IOHIDSystem` HIDIdleTime was used as a backup).
Screenshot only the app's window, never the full screen, and delete
screenshots afterwards. In an earlier round an agent typed into the lock
screen; these rules exist because of that.

Before a click, check what is under the point with the on-screen window
list (`CGWindowListCopyWindowInfo(.optionOnScreenOnly)`), including
windows above the normal layer: a notification banner at the top right
belongs to another process, and a click meant for a title bar once
landed on a Calendar banner and opened Calendar in front of the test
build. Keep clicks out of the top-right 500 × 200 pt region. Modifier
keys go through a keystroke helper as press and release events, never as
event flags alone: one helper left ⌘ and ⇧ held system-wide for minutes.
Afterwards `CGEventSource.flagsState(.combinedSessionState)` must print
0 or 0x20000000. Do not clear the owner's clipboard in a copy test.
The Dock owns a click-through window over the whole display at layer
20 (macOS 27.2), so the frontmost window under any point is the Dock's:
skip that one window (owner Dock, bounds equal to the display's) and
judge by the next. A SwiftUI context menu opens with the row's
`AXShowMenu` and its items answer `AXPress`, but `AXCancel` on it
reports success and leaves it open; close it with Escape, after the
window list shows a window of the app above layer 0. Escape typed with
no menu up reaches the pane, and in an empty pane it closes the pane.
To give a test build a home folder of its own (for what it reads
under `~`, such as `~/.ssh/config`), add `CFFIXED_USER_HOME` to the
copy's `LSEnvironment`: `NSHomeDirectory()` follows it.

Probes that need no input and are safe at any time: the Dock's items
through System Events (`tell process "Dock" to return name of every UI
element of list 1`; an item left after the app exited whose
`AXIsApplicationRunning` is true is macOS 27's "Running in Background"),
a status item (`tell process "Armadale" to menu bar 2`), an alert's text
(`value of every static text of window 1`). System Events reports
`frontmost` as false for an accessory (menu bar only) app even when it
is active, so for clicks on Armadale's own status menu in that state the
check is: screen unlocked and at least 20 s of HID idle time (`ioreg -c
IOHIDSystem`, `HIDIdleTime`). `osascript -e 'quit app "Armadale"'`
behaves like ⌘Q and returns "User canceled" when the quit alert's answer
cancels the quit; that is expected. Much can be driven by pid with no
synthetic event at all: an alert's buttons and the status menu's items
answer an accessibility press (`AXPress`; the status menu's items are
under the app's `AXExtrasMenuBar` without the menu being open), and
`NSRunningApplication(processIdentifier:)?.terminate()` sends one
process the quit event that ⌘Q's question answers. The main menu's
items answer a press too, also in menu bar mode and while an alert is
up, but not while the app is in the background with no key window
(opened with `open -g`): the press reports success and nothing happens,
because the item's action goes up a responder chain that starts
nowhere; buttons inside the window do work there (November 24, 2026).
Find a menu item by its exact title, never by a part of it:
the Apple menu is in every app's menu bar, and a press meant for
Armadale's Settings… landed on System Settings… and opened System
Settings (November 16, 2026). Never type into an open or save panel: a
"/" posted to a test build with its save sheet up ended the panel as
confirmed, and the file was written in the owner's home folder, where
the panel had opened (November 24, 2026). Drive a panel by
accessibility only (the name field's value, the buttons' presses), and
before pressing its default button read through accessibility which
folder it shows: if that is not the test's scratch folder, cancel. A
test build with a bundle identifier of its own keeps the panel's last
folder in its own defaults, where a test can set it beforehand.

Which process macOS holds responsible decides what an agent may do. A
session run from the Claude desktop app runs its commands under the
bundle "Claude Code" (`com.anthropic.claude-code`), not under the
Claude app. That bundle needs Automation for System Events: the first
frontmost check raises the dialog and blocks until it is answered. It
also needs Accessibility, without which the System Events window
probes and synthetic keystrokes fail with -1719 or -1728 and no dialog
appears; `AXIsProcessTrusted()` says whether it is on. Only the owner
answers such dialogs or changes such settings. `lsappinfo info -only
name -only pid "$(lsappinfo front)"` gives the frontmost app and its
pid with no permission at all; with several test builds running the
name is not enough (all are "Armadale"), so compare the pid too.
Synthetic keystrokes reset `HIDIdleTime`, so the idle gate only means
something before the first one. Check the grants before briefing an
agent for live work (`AXIsProcessTrusted()`,
`CGPreflightPostEventAccess()` and `CGPreflightScreenCaptureAccess()`
prompt for nothing): on a Mac without them two rounds of agents went by
with no live check (November 24, 2026). The first window screenshot can
raise one more system alert, for the Claude app ("requesting to bypass
the system private window picker"), which comes to the front and which
only the owner answers: take one probe screenshot before the first
input, and stop if any window owned by UserNotificationCenter is on
screen. And "the Mac is free" has to include the Claude desktop app:
the owner reading or typing in the session brings Claude to the front,
and the frontmost check then ends the pass, so ask for a window in which
that app is left alone too, and say that the pass starts after three
idle minutes.

**Isolation for test runs.** Launch with `ARMADALE_STATE_DIR=/tmp/armadale-<name>`
(a short path: Unix socket paths are limited to 104 bytes) and
`ARMADALE_DEFAULTS_SUITE=armadale-<name>` so the owner's real state and
settings are untouched; afterwards remove the directory, `defaults delete`
the suite and delete `~/Library/Preferences/armadale-<name>.plist`. AppKit
panels still write a few keys to the real `com.tinylittleapps.armadale`
domain; that is accepted.

**A test build must keep its environment.** `open -n --env …` gives the
environment to that one launch only. After a quit from the regular
policy that leaves a session running, the Dock keeps the app's tile
("Running in Background"), and a click on it starts the build again
through Launch Services *without* that environment: on the owner's real
state directory and settings. That happened twice within five minutes
on November 14, 2026. For a live test that quits a build while sessions
run, use a copy that carries the environment itself: copy the Debug app
to a short path under `/tmp`, add `LSEnvironment` with
`ARMADALE_STATE_DIR` and `ARMADALE_DEFAULTS_SUITE` to its `Info.plist`,
sign it ad hoc again with the build's entitlements (`codesign --force
--sign - --entitlements …`). Before every launch of the copy, also after
replacing its build, read both values back from its `Info.plist` and do
not open it unless they are the test's: a `cp` aliased to `cp -i` once left
the build's own file there, and the copy started on the owner's state
(December 26, 2026). After the first launch check that the
process holds the lock in the test directory (`lsof -p <pid> | grep
armadale.lock`). Remove the copy afterwards. A build started by its
binary path from an agent's shell belongs to the agent's app, so
macOS's background rules judge that app, not Armadale: a test of those
rules needs a Launch Services launch.

**Two apps with one name.** The owner's installed
`~/Applications/Armadale.app` may be running while a test build runs,
and both processes are named Armadale. Never end a test build by name
(`pkill -x Armadale`, `osascript -e 'quit app "Armadale"'`,
`pkill -x zmx-0.8.1`) when that is possible: find the test build's pid
with `ps -o pid,command -p "$(pgrep -x Armadale | tr '\n' ',')"` (its
path is under DerivedData) and signal that pid; end only its sessions
with the helper copy in the test state directory
(`ZMX_DIR=/tmp/armadale-<name>/run /tmp/armadale-<name>/bin/zmx-0.8.1
kill <session>`); and probe its windows by pid (System Events'
`process "Armadale"` picks one of the two at random; CoreGraphics'
window list filtered by owner pid is reliable, and `screencapture -x -l
<window number>` captures that window alone). `scripts/check-quit.sh`
refuses to run while any Armadale is running, which is right.

**Cleanup.** Quit the test build (⌘Q in its window, or SIGTERM to its
pid), then end its session daemons as above, or with `pkill -x
zmx-0.8.1` only when the installed app is not running. Never `pkill -f`
with the helper's name: it matches the shell running the command,
including a remote one (this killed an agent's own cleanup once).
Confirm with `pgrep -lx Armadale; pgrep -lx zmx-0.8.1; pgrep -fl 'ssh
-tt'` (`pgrep -fl 'zmx|Armadale'` matches the agent's own shell). Never
put a shell variable inside an `rm` path (`rm -rf $DIR/*` was denied
once and is banned); literal paths only, including `$TMPDIR`. A test
build with a bundle identifier of its own leaves folders under
`~/Library`: look at the known paths (`Caches`, `HTTPStorages`,
`WebKit`, `Saved Application State` and `Preferences`, each under the
bundle identifier), never with `find` over `~/Library`, which hung for
two minutes and had to be stopped (November 16, 2026).

**Other people's processes.** The owner runs Claude Code in other sessions
on this Mac. Never kill a `claude` or `codex` process you did not start.
Never log in, accept a trust prompt, or type prompts into an agent on the
owner's behalf; confirm it launched and quit it.

**Hosts.** Never use hosts from `~/.ssh/config` (they are GitHub
entries). The test host is the owner's Lima VM (below).

**Product rules.** The persistence runtime is an implementation detail: the
string `zmx` must never appear in user-visible text (say "persistence
helper"). Profiles only add a program and arguments; never modify a user's
agent configuration files. Design deviations are written into
`docs/DESIGN.md` in the same change. DESIGN.md says what is true now, in
the present tense, under section numbers and names the code refers to, so
keep both; the date, the reason and the evidence (what was measured,
checked live or rejected) go into Part 2 of `docs/HISTORY.md`, under the
same section.

**Comments in code.** A comment says what the code cannot: why it is
so, the limit it works around (the persistence helper, SwiftTerm,
macOS), an invariant not visible at that spot, a measured number. It
does not restate what the code or a declaration's name already says.
It is written like DESIGN.md, in the present tense: no dates, no "used
to" or "no longer", no who decided it or when. Those go into
`docs/HISTORY.md`, and the comment may point to its DESIGN.md section
(`DESIGN §8`). Open work goes into HANDOFF, not into a TODO. A comment
is checked by nothing, so whoever changes the code it describes changes
the comment in the same change.

## Test hosts and tools

- **`HANDOFF.local.md`** at the repository root is git-ignored, one per
  Mac. It records the state of the Mac at hand: the installed app, the
  Lima VM, the versions of Claude Code and Codex, the build tools, the
  signing identities and the notary profile, the notification and
  background settings, and the privacy grants agents need. Re-check an
  entry before relying on it (each says how) and update the file when
  something on the Mac changes. On a Mac that has none, make one by
  checking each item of this section; never copy another Mac's. The
  repository is public, so nothing about a particular Mac is committed.
- **Lima VM `default`** (Linux aarch64, stopped when idle): `limactl start default`,
  then `ssh -F ~/.lima/default/ssh.config lima-default`. Run the SSH
  integration tests with `ARMADALE_TEST_SSH_HOST=lima-default
  ARMADALE_TEST_SSH_CONFIG=~/.lima/default/ssh.config` (README has the full
  command). Afterwards remove `~/.armadale` inside the VM (`pkill -x
  zmx-0.8.1; rm -rf ~/.armadale` over ssh), check home stays mode 750, close
  the shared connection (`ssh -O exit`), and `limactl stop default`.
  Those tests run only when `ARMADALE_TEST_SSH_HOST` is set, so the
  gate command above always skips them: say in the report whether
  they ran, and against what.
- **Claude Code** at `/opt/homebrew/bin/claude` and **Codex** at
  `/opt/homebrew/bin/codex`, where they are installed. `docs/DESIGN.md`
  §10 records exactly what each offers for completion signals and the
  source lines consulted; re-check them when either is upgraded.
- `scripts/check-quit.sh /path/to/Armadale.app` checks the SIGTERM quit
  path in three scenarios (New Session chooser up, normal, fallback alert
  up); run it when touching `AppDelegate` quit code, sheets or the chooser.
- `scripts/release.sh` (Developer ID signed, notarized, stapled DMG) and
  `scripts/install-release.sh` (the same, then installed to
  `~/Applications`) need the Developer ID certificate in the login
  keychain and the notary profile `armadale-notary`. Check for them:
  `security find-identity -v -p codesigning` must list `Developer ID
  Application: … (YJ8LXVCB3T)`, and `xcrun notarytool history
  --keychain-profile armadale-notary` must answer. They also need
  `scripts/fetch-dmgbuild.sh` run once: it installs
  dmgbuild, which lays out the DMG's Finder window, into `Vendor/dmgbuild`
  (git-ignored), pinned with hashes in `scripts/dmgbuild-requirements.txt`.
  A release also needs the update signing key in the login keychain
  (README, "Releasing"); on a Mac that does not hold it,
  `scripts/install-release.sh --skip-update-signature` installs a build
  that is signed and notarized but is no update anyone could be offered.
  Never store or print credentials; never create keychain profiles
  on the owner's behalf, and never run Sparkle's `generate_keys` on a Mac
  that lacks the update key: it would make a different one. A release
  run deletes `build/release/`, takes
  several minutes and submits to Apple, so do not run it casually; the
  Debug gate never touches the keychain. Running the Release app for a
  check (`check-quit.sh` against it) is live UI testing.
- Never run or replace the owner's installed `~/Applications/Armadale.app`
  during tests; test builds come from DerivedData with an isolated state
  directory.
