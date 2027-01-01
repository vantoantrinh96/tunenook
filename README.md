<p align="center">
  <img src="design/app-icon.svg" alt="TuneNook icon: a flame with a music note cut out" width="128" height="128">
</p>

<h1 align="center">TuneNook</h1>

<p align="center">A cozy focus nook in your macOS menu bar: a task-driven focus timer with built-in radio.</p>

<p align="center"><em>Tune in. Get it done.</em></p>

## Features

- **Menu bar timer**: time left shows in the menu bar. Its menu opens the TuneNook window, Settings or an update check.
- **Focus screen**: a ring that empties as the session runs, your current task, today's goal and your music in one window. Press Space to start or pause.
- **Topics & tasks**: group to-dos by topic, estimate focus sessions per task and track actual against estimate.
- **Focus cycle**: focus, short break and a long break every N sessions (Pomodoro-style by default), all configurable. Breaks can start automatically.
- **Focus Radio**: one-click internet radio from [SomaFM](https://somafm.com).
- **YouTube Music**: sign in under Settings → Music, then on the Focus screen pick from 5 lofi suggestions, search songs and playlists, or paste a YouTube or YouTube Music link to a video or playlist. At breaks it follows the break music setting, but pauses instead of switching station. YouTube Music Premium is needed for no ads. It is unofficial and may break when YouTube changes. The player approach is adapted from [Kaset](https://github.com/sozercan/kaset) (MIT).
- **Notifications** when a phase ends. They are scheduled ahead of time, so they fire even when the app is idle.
- **Daily goal & streaks** (v0.2): set a daily target in focus minutes or sessions. Meeting it grows your streak, and every 7-day streak earns a freeze (max 2) that covers a missed day. You can set when a new day starts, for night owls.
- **Progress** (v0.2), a section you unfold on the Tasks screen: today's ring, current and best streak, freezes, last 7 days, a GitHub-style heatmap of focus history and deadline pacing per task (sessions per day needed).
- **Celebrations** (v0.3): confetti when you reach your daily goal, hit a streak milestone (3, 7, 14, 30… days) or unlock an icon. Set it to off, milestones only or every session. It respects Reduce Motion.
- **Unlockable menu bar icons** (v0.3): 10 icons earned by sessions finished, best streak and goal days. Pick one in Settings → Rewards.
- **Smart music rules** (v0.3): on a break, keep playing, lower the volume, stop or switch to a break station. Pausing the timer pauses the music and resuming continues it; stopping the timer stops it. YouTube Music follows the same setting, but pauses instead of switching station. Music never starts by itself; you press play.
- **Open at login**: one switch in Settings → General, using the system login items.
- **Global shortcut**: start or pause from any app, ⌃⌥P by default. You can record another shortcut in Settings or turn it off. It needs no Accessibility permission.
- **Auto-pause when away**: focus pauses when the Mac locks or sleeps, and optionally after 2–15 idle minutes. Idle time isn't counted, and a notification with **Resume Focus** greets you when you're back.
- **Media keys & Now Playing**: ⏯ on the keyboard or AirPods plays and pauses whatever is playing, the radio or YouTube Music. ⏭/⏮ change station or song, and Control Center shows what is playing, with artwork and a scrubber for songs. **Stop** in the player bar turns the music off and takes TuneNook out of Control Center.
- **Sleep-proof**: remaining time comes from an end date, so the timer catches up correctly after sleep.
- **Weekly focus & estimate accuracy** (v0.6): under Progress, a bar chart of focus hours for the last 12 weeks (hover a bar for that week) and how your estimates hold up: actual sessions per estimated session, how many tasks finished under, on or over estimate, a breakdown per topic and the biggest misses. Choose the last 30 days, 90 days or all time. Only finished tasks with at least one focus session count.
- **In-app updates** (v0.7): TuneNook checks GitHub for a new version once a day and installs it in one click. Updates are signed and verified, never interrupt a focus session, and wait until you quit if a timer is running. Check by hand from the menu bar icon's menu or Settings → General.
- **Agents (MCP)** (v0.8): let Claude Code and other MCP clients manage your topics, tasks and settings and read your focus history. Off by default; turn it on in Settings → Agents. It listens on this Mac only and needs a token.
- **Sync between Macs** (v0.9): keep topics, tasks, sessions and your settings the same on every Mac through a folder in iCloud Drive. Off by default; turn it on in Settings → Sync. No account or server of ours is involved.

## Set up sync

1. On the first Mac, open Settings → Sync, turn on **Sync between Macs** and pick a folder in iCloud Drive, for example a new folder named `TuneNook`.
2. On the second Mac, turn it on and pick the same folder. If the settings differ, TuneNook asks whose to keep. Topics, tasks and sessions always combine.
3. In Finder, right-click the folder and choose **Keep Downloaded** (on macOS 14, turn off Optimize Mac Storage) so iCloud doesn't evict the files.

Each Mac writes its own file in the folder, so Macs never overwrite each other. What syncs: topics, tasks, focus sessions, the daily goal and settings for the timer, away rules, music, celebrations and menu bar icon. What doesn't: the running timer, your YouTube Music sign-in and what's playing, whether the radio is playing, the MCP token and port, the global shortcut, launch at login and update preferences. Don't also sync the same folder with Dropbox or OneDrive. A Mac that hasn't synced for a while shows as inactive; remove it from the tab to delete its file.

## Connect an agent

1. Open Settings → Agents and turn on the MCP server. It is off by default and uses port 47821 unless you change it.
2. Click **Copy Command** and run it in a terminal:

```sh
claude mcp add --transport http tunenook http://127.0.0.1:47821/mcp --header "Authorization: Bearer <token>"
```

For other clients, **Copy Config** gives a JSON entry with the same URL and an `Authorization: Bearer <token>` header. The token is in the same tab. **Regenerate** makes a new one and cuts off connected agents.

Agents can create, change and delete topics and tasks, change settings and read your sessions and progress. They can't control the timer or the radio.

TuneNook must be running. The server listens on 127.0.0.1 only, so nothing off this Mac can reach it, and every request needs the token. Claude Desktop only speaks stdio, so it needs an HTTP bridge such as `mcp-remote`.

## Roadmap

| Phase | Scope |
|---|---|
| **MVP** ✅ | Menu bar timer, topic/task CRUD, estimate vs actual, notifications, radio |
| **v0.2** ✅ | Daily targets, streaks with freezes, GitHub-style heatmap, deadline pacing |
| **v0.3** ✅ | Celebration animations, unlockable menu bar icons, smart music rules (pause or switch on breaks) |
| **v0.6** ✅ | Weekly focus chart, estimate accuracy, `.dmg` downloads |
| **v0.7** ✅ | In-app updates (Sparkle) |
| **v0.8** ✅ | MCP server for agents |
| **v0.9** | Sync between Macs via iCloud Drive |
| Later | macOS Focus Filters, MCP client (pull tasks from other tools) |

## Development

Requirements: a Mac with Apple silicon (Intel is not supported), macOS 14+, Xcode 16.3+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) and Rust through [rustup](https://rustup.rs), which installs the toolchain pinned in `core/rust-toolchain.toml` by itself.

```sh
scripts/build-core.sh       # builds the Rust core and its Swift bindings into core/generated
xcodegen generate           # creates TuneNook.xcodeproj from project.yml
open TuneNook.xcodeproj
```

From the command line:

```sh
xcodebuild -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build build
xcodebuild -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build test
open build/Build/Products/Debug/TuneNook.app
```

Keep that order on a clean checkout: XcodeGen needs the files in `core/generated`. After that, every Xcode build runs `scripts/build-core.sh` itself, so editing Rust and pressing Build is enough. Run `xcodegen generate` again only after changing `project.yml` or adding files. Debug and Release builds share `core/generated`, so switching configuration rebuilds the bindings and two configurations should not be built at the same time in one checkout.

Check the Rust core with the same format, lint and test steps as CI:

```sh
cd core && cargo fmt --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test
```

The Xcode project, `Info.plist`, entitlements and everything in `core/generated` are generated and not committed, so edit `project.yml` or the Rust code instead.

The app icon comes from `design/app-icon.svg`. After editing it, run `swift scripts/render-app-icon.swift` to regenerate the PNGs in `AppIcon.appiconset`.

## Workflow & CI

`main` only changes through pull requests. After cloning, turn on the repo's git hooks once:

```sh
git config core.hooksPath .githooks   # pre-push hook blocks direct pushes to main
```

Work on a branch, push it and open a pull request into `main`. A ruleset enforces this on GitHub too: no direct or force pushes to `main`, even for admins, and a PR merges only when Security scan, Test and Conventional title pass. PRs merge with a merge commit (squash and rebase merges are off).

[CI](.github/workflows/ci.yml) runs on every pull request into `main` and again after the merge:

1. **Security scan** (Linux):
   - [Gitleaks](https://github.com/gitleaks/gitleaks) checks the whole git history for secrets.
   - [Semgrep](https://semgrep.dev) checks the code with the Swift, Rust, secrets and GitHub Actions rule packs.
   - [cargo-audit](https://github.com/rustsec/rustsec) checks `core/Cargo.lock` for known vulnerabilities.
2. **Core** (Linux, runs only if the scan passes): checks the Rust core's formatting, lints it with Clippy, runs its tests and reports benchmark timings for information.
3. **Test** (macOS): fails when Security scan or Core fails. Otherwise it builds the core, generates the project with XcodeGen and runs the test suite.

### Versioning

PR titles follow [Conventional Commits](https://www.conventionalcommits.org), and a check fails the PR if the title doesn't match. When a PR is merged into `main` and CI passes, the [Release workflow](.github/workflows/release.yml) bumps the version in `project.yml` and tags the commit. `main` is protected, so it pushes that commit with a deploy key (secret `RELEASE_DEPLOY_KEY`), the only actor allowed to bypass the rules. It looks at every PR merged since the last release, including all PRs of a merged stack, and applies the biggest bump among their titles. For example, a stack with a `fix:` and a `feat:` gets a minor bump. Only a version bump builds the app. The Release build is published as a GitHub Release in two forms: a `.dmg` (open it and drag TuneNook to Applications) and a `.zip`. The release also has a `.sha256` file with checksums for both, and notes generated from the merged PRs. Try the disk image locally with `scripts/make-dmg.sh build/Build/Products/Debug/TuneNook.app TuneNook.dmg`.

Each release also gets a signed `appcast.xml`, made by [`scripts/make-appcast.sh`](scripts/make-appcast.sh). The app reads it from `releases/latest/download/appcast.xml`. The `.zip` is signed with the EdDSA key in the repo secret `SPARKLE_ED_PRIVATE_KEY`. A backup of that key is in the owner's login keychain under the account `tunenook`. Losing the key means users have to reinstall by hand. Versions before 0.7 have no updater, so install the first release with updates by hand.

The app is ad-hoc signed and not notarized. The first time you open a downloaded build, right-click the app and choose **Open**, or run `xattr -dr com.apple.quarantine TuneNook.app`. This applies to the `.dmg` as well.

| PR title | Bump | Example |
|---|---|---|
| `feat: …` | minor | 0.3.0 → 0.4.0 |
| `fix: …`, `perf: …`, `chore: …` | patch | 0.3.0 → 0.3.1 |
| `feat!: …`, `fix!: …` (any type with `!`) | major | 0.3.0 → 1.0.0 |
| `docs`, `ci`, `test`, `refactor`, `build`, `style`, `revert` | none | |

A scope is optional: `fix(radio): reconnect after sleep`. The build number (`CURRENT_PROJECT_VERSION`) goes up by one with every release. Try a title locally with `scripts/release.sh level "feat: weekly stats"`.

Changes that only touch Markdown skip CI. `main` is protected by a GitHub ruleset that requires pull requests, and the owner merges them. The local hook is only an early warning, and `git push --no-verify` skips it.

## Structure

```
TuneNook/
  App/            App entry, scenes, SessionCoordinator (timer events → data, rewards, music)
  Core/           Swift side of the Rust core
  Models/         SwiftData models: Topic, TodoTask, FocusSession
  Timer/          TimerEngine (the app's view of the core's timer state machine) and TimerSettings
  Progress/       Daily goals, focus-day calendar, streak & heatmap stats, weekly totals & estimate accuracy
  Rewards/        Menu bar icons, celebrations and the overlay (the rules are in the core)
  Audio/          RadioPlayer (AVPlayer), stations and carrying out the core's music rules
  System/         Launch at login, global shortcut, away detection
  Notifications/  Phase-end, goal and away notifications
  Views/          Menu bar menu, main window (Focus, Tasks and Progress), settings
  Resources/      stations.json, Assets.xcassets (app icon)
core/             Shared Rust core: tunenook-core (timer, music and reward rules) and tunenook-ffi (UniFFI bridge to Swift)
TuneNookTests/    Timer, streak, estimate, reward and music rule tests (Swift Testing)
design/           App icon source (SVG)
scripts/          Rust core build, release versioning, disk image packaging, app icon rendering
```

Streaks and the heatmap are derived from `FocusSession` rows, so there is a single source of truth. Goal changes are stored as a history, so raising the goal today never rewrites past days.
