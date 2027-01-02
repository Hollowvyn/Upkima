<h1 align="center">
  <img src="docs/images/upkima.png" width="88" alt=""><br>
  Upkima
</h1>

<p align="center">
  Organize files, review app updates, and safely remove applications from the macOS menu bar.<br>
  <sub>Swift 6 &nbsp;·&nbsp; SwiftUI &nbsp;·&nbsp; AppKit &nbsp;·&nbsp; SwiftData</sub>
</p>

<p align="center">
  <a href="https://hollowvyn.github.io/Upkima/">Download</a> &nbsp;·&nbsp;
  <a href="GUIDE.md">Guide</a> &nbsp;·&nbsp;
  <a href="#architecture">Architecture</a> &nbsp;·&nbsp;
  <a href="#build-and-test">Build</a>
</p>

## Installation

Install with [Homebrew](https://brew.sh/) on **Apple silicon** running **macOS 14 or later**.

Already using version 2.1.1 or earlier? [Upgrade your existing installation](DISTRIBUTION.md#upgrade-from-211-or-earlier).

```sh
brew tap hollowvyn/upkima https://github.com/Hollowvyn/Upkima.git
brew trust --tap hollowvyn/upkima
brew install --cask upkima
open "/Applications/Upkima.app"
```

For Homebrew updates, open **Settings → Check Now**. When a new version is available, click **Update & Restart**. Upkima reopens after the upgrade.

Open **App Updates** in the sidebar to review the other apps on your Mac. It checks daily for verified Homebrew updates and installs the apps you approve. [Using App Updates](GUIDE.md#app-updates)

Open **App Cleaner** to review exact installed copies and their associated files before removal. Shared, active and personally protected data stays protected. Optional SmartDelete offers reviewed leftover cleanup after an exact unmanaged removal. Review widgets and plug-ins separately, with embedded and uncertain components protected. Compare duplicate copies and explicitly choose the installed copy to retain. Use App Health to inspect active application data in Trash and review eligible recovery. [Using App Cleaner](GUIDE.md#app-cleaner)

> Apple hasn’t notarized this release. [If macOS blocks the first launch](GUIDE.md#if-your-mac-blocks-upkima)

[Download the 2.9.0 DMG](https://github.com/Hollowvyn/Upkima/releases/download/v2.9.0/Upkima-2.9.0-arm64.dmg) · [Switch to Homebrew](DISTRIBUTION.md#switch-to-homebrew)

## Architecture

The [Swift package](Package.swift) has **Folders**, **App Updates**, and **App Cleaner**, plus a separate updater for Upkima itself. A SwiftUI view sends an action to an observable screen model. A service checks the request against the latest state, runs the work and publishes the result. The [architecture guide](docs/architecture.md) maps the targets and traces Save, Move and Update through them.

The [app session](Sources/Upkima/AppSession.swift) owns the folder and application services. Closing the [window](Sources/Upkima/Application.swift) releases SwiftUI and leaves the runtimes running. Quit stops them. Editing one folder holds its moves while other folders and app checks continue.

<p align="center">
  <picture>
    <source media="(max-width: 940px) and (prefers-color-scheme: dark)" srcset="docs/images/planner-compact.svg#dark">
    <source media="(max-width: 940px)" srcset="docs/images/planner-compact.svg">
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/planner.svg#dark">
    <img src="docs/images/planner.svg" alt="Preview and Auto-Move share Engine.scan. You confirm selected rows in Preview. Auto-Move rechecks file snapshots. Both paths call FileCoordinator.move for each file.">
  </picture>
</p>

The [editor’s live sample](Sources/RuleCore/RuleSample.swift), Preview, and Auto-Move share one read-only planner. [`Engine.scan`](Sources/MacFileSystem/Engine.swift) returns a `Plan` for each proposed move, with a snapshot of the source, the destination, and any conflict.

- **Preview** explains skipped files and submits only [checked, unblocked rows](Sources/FolderFeatures/Folder/PreviewSelection.swift).
- **Auto-Move** waits for 5–30 seconds of stable metadata depending on recent writes, then [rechecks each file](Sources/MacFileSystem/Watcher.swift) before moving it.

The [automation runtime](Sources/RuleApplication/AutomationRuntime.swift) admits one file change at a time. Scans and renames run off the UI thread. Preview and automatic work share the same matching rules.

### When does one new file require a full scan?

The [FSEvents watcher](Sources/MacFileSystem/FileWatcher.swift) normally checks only changed names. It combines up to 1,024 distinct names per pending request. Overflow, dropped events, renames, hard links, and transfer markers [trigger a full scan](Tests/MacFileSystemTests/ScanRequestTests.swift).

Rules based on age or rank also need a full inventory. Suppose a rule keeps the 20 newest screenshots. When you take a 21st, **the oldest of the original 20** becomes eligible for archiving. The planner [ranks eligible files](Tests/MacFileSystemTests/RetentionTests.swift) by modification time, excluding files claimed by earlier rules.

One shared timer handles the settling period and checks every minute for missed events and files that [qualify as they age](Sources/RuleCore/TimeEvaluation.swift).

### What if the app quits mid-move?

A filesystem rename and a SwiftData save can’t share a transaction. Upkima journals each move separately.

1. [`FileCoordinator.move`](Sources/RuleApplication/FileCoordinator.swift) saves intent before creating a directory and the prepared receipt before rename.
2. [`Engine.perform`](Sources/MacFileSystem/UndoSafety.swift) rechecks file and directory identities, then uses `renameatx_np` for an exclusive, same-volume move. It rejects symlinks and never overwrites files.
3. The store saves the result to Activity and clears the pending move in one transaction.

On relaunch, [recovery](Tests/RuleApplicationTests/JournalTests.swift) checks both locations without repeating the move. If the result is ambiguous, Upkima pauses automation for that folder. Automatic work resumes only after identity checks. Unfinished manual batches need a new command.

### Local storage and updates

Rules run offline and inspect direct files in selected folders, plus verified tracked files in dated archive batches. By default, rules only inspect metadata. An approved text rule can also read small local UTF-8 files while its folder is watching. There’s no account or telemetry.

[Local SwiftData records](GUIDE.md#permissions-and-local-storage) use AES-GCM with a key in the login Keychain. [Configuration exports](GUIDE.md#backup-and-restore) are plain JSON.

Optional [release checks](GUIDE.md#update-checks) contact GitHub. [HomebrewUpdate](Sources/HomebrewUpdate) checks that Homebrew manages this copy and that the [cask](Casks/upkima.rb) offers the requested version. [UpkimaUpdater](Sources/UpkimaUpdater) waits for the app to quit, upgrades the cask, verifies the installed version, and reopens the app.

<details>
<summary>Where to start in the source</summary>

The [module graph](docs/architecture.md) describes the current checkout. [Browse release source](https://github.com/Hollowvyn/Upkima/tags).

- **Editing** · [Rule templates](Sources/RuleCore/RuleCatalog.swift), [editor](Sources/FolderFeatures/Editor), [rule changes and imports](Sources/Upkima/RuleCommands.swift), [conditions](Sources/RuleCore/Conditions.swift), and [rename templates](Sources/RuleCore/RenameTemplate.swift).
- **Watching** · [File identity](Sources/MacFileSystem/FileFingerprint.swift), [snapshots](Sources/RuleCore/Snapshot.swift), and [restart checkpoints](Sources/RuleCore/WatchBaseline.swift).
- **Persistence** · [SwiftData](Sources/LocalStore/SwiftDataStore.swift), [legacy migration](Sources/LocalStore/Store.swift), [Keychain access](Sources/LocalStore/StoreKey.swift), and [portable backups](Sources/RuleCore/Backup.swift).
- **Interface** · [Folder views](Sources/FolderFeatures/Folder), [keyboard shortcuts](Sources/Upkima/Commands.swift), and [command search](Sources/Upkima/Palette.swift).
- **App Updates** · [Scheduling and update execution](Sources/AppUpdates), [discovery](Sources/MacAppUpdates), [review screen](Sources/AppUpdatesFeature) and [Homebrew integration](Sources/HomebrewUpdate).

</details>

## What moves and why

Rules match files by name, extension, kind, size, and modification date. **The first enabled match wins**, even if its destination is blocked. A rule can move a file, rename it during the move, send it to Trash, or protect it from later rules.

Add **Downloads**, save **File invoices**, then click **Preview Matches**. The rule matches both PDFs below because their names contain “invoice”.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/preview-dark.png">
    <img src="docs/images/preview.png" alt="Downloads preview showing the destinations for an installer, a PDF, and a screenshot. Studio Invoice.pdf is unchecked. Two files are unmatched.">
  </picture>
</p>

- **For one run**, uncheck `Studio Invoice.pdf`. Clicking **Move 3 Selected** sends `Invoice.pdf` to `Invoices/` and leaves the unchecked PDF in Downloads.
- **For every run**, put **Protect marked files** above **File invoices**. Now `Keep-Invoice.pdf` stays in Downloads. Reverse the order and it moves to `Invoices/`.

Choose **Auto-Move New Files Only** to leave existing files alone, or **Auto-Move Existing & New Files** to include them.

**Activity** keeps the last 500 attempts across all folders. You can [undo a move or batch](GUIDE.md#undo-a-move) while the files are unchanged and their original names are available.

[Try one PDF](GUIDE.md#try-it-with-one-pdf) · [Six starter rules](GUIDE.md#make-one-folder-self-cleaning) · [Compare with Hazel 6](HAZEL-6.md)

## Build and test

Use Xcode 16 or later. Open `Upkima.xcodeproj`, select **UpkimaDebug → My Mac**, and press **Run** (⌘R). The [Swift package](Package.swift) has no third-party dependencies.

You can also build and run Debug from Terminal.

```sh
git clone https://github.com/Hollowvyn/Upkima.git
cd Upkima
./run.sh
```

[`run.sh`](run.sh) builds and opens the purple **UpkimaDebug** app in `.build/`. Use `./run.sh --build` to assemble it without opening. Debug has its own local data and simulates Homebrew upgrades. [Build and distribution details](DISTRIBUTION.md#build-from-source)

### Background checks

Run these commands from the repository root.

```sh
python3 Scripts/check-architecture.py
swift test
Scripts/test-restart.sh
```

On pull requests and pushes to `main`, GitHub Actions runs the architecture check, Swift tests, restart probe, and debug and release builds. The workflow is also available on demand. [Validate macOS](https://github.com/Hollowvyn/Upkima/actions/workflows/validate.yml)

### Keyboard UI tests

`./test-ui.sh` builds your current checkout, including uncommitted edits. It boots the local macOS guest without a window, runs the keyboard suite on the guest's desktop and shuts it down afterward.

On an Apple silicon Mac running macOS 26 or later, install Tart and create the guest once. [Tart setup](https://tart.run/quick-start/)

```sh
tart clone ghcr.io/cirruslabs/macos-tahoe-base:latest upkima-ui
tart set upkima-ui --cpu 2 --memory 6144
```

Run `./test-ui.sh` from the checkout. Use `./test-ui.sh --desktop` when you intend to give the test your desktop's keyboard focus.

<details>
<summary>10,000-file benchmarks and optional filesystem checks</summary>

The default suite exercises real filesystem events, moves, and encrypted SwiftData migration. The opt-in journaled burst measures timing and peak memory with 10,000 files. It verifies 512 moves and 12 blocked conflicts through the real automation runtime and store.

```sh
TEST_JOURNALED_BURST=1 swift test -c release --filter AutomationIntegrationTests.journaledBurst
```

The [folder policy and CLI guide](docs/folder-policy.md) documents portable YAML, validation, dry runs, idempotent configuration updates, and rollback with a disposable example.

The [isolated CPU benchmark](.agents/skills/folder-rules-performance/SKILL.md) builds optimized copies of RuleCore, RuleApplication and MacFileSystem and uses disposable files. It measures three individual arrivals or 130 seconds of idle watching without launching the installed app.

```sh
.agents/skills/folder-rules-performance/scripts/measure.sh --arrival
.agents/skills/folder-rules-performance/scripts/measure.sh --idle
```

- `TEST_LARGE_FOLDER=1 ./test-ui.sh` exercises the UI while watching 10,000 entries. Use `TEST_CLEANUP_ONLY=1 ./test-ui.sh` to isolate the template, cleanup, Undo and Trash denial workflow. `TEST_LIFECYCLE_ONLY=1 ./test-ui.sh` exercises capture rename and dated archive preview, apply and Undo.
- Trash tests use a temporary stand-in by default. `TEST_SYSTEM_TRASH=1 swift test --filter CleanupSafetyTests.macOSTrashRoundTrip` moves one disposable file to the real macOS Trash and restores it through Undo.

</details>

[Releases](https://github.com/Hollowvyn/Upkima/releases) · [Packaging and distribution](DISTRIBUTION.md#build-and-publish) · [Report an issue](https://github.com/Hollowvyn/Upkima/issues)

## License

[GPL-3.0-or-later](LICENSE). Earlier releases retain their own source and attribution notices in the [tagged versions](https://github.com/Hollowvyn/Upkima/tags).
