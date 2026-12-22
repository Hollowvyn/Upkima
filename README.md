<h1 align="center">
  <img src="docs/images/folder-rules.png" width="88" alt=""><br>
  Folder Rules
</h1>

<p align="center">
  Preview, automate, and undo file moves from the macOS menu bar.<br>
  <sub>Swift 6 &nbsp;·&nbsp; SwiftUI &nbsp;·&nbsp; AppKit &nbsp;·&nbsp; SQLite</sub>
</p>

<p align="center">
  <a href="https://tobiolutimehin.github.io/FolderRules/">Download</a> &nbsp;·&nbsp;
  <a href="GUIDE.md">Guide</a> &nbsp;·&nbsp;
  <a href="#architecture">Architecture</a> &nbsp;·&nbsp;
  <a href="#build-and-test">Build</a>
</p>

## Installation

Install with [Homebrew](https://brew.sh/) on **Apple silicon** running **macOS 14 or later**.

```sh
brew tap tobiolutimehin/folderrules https://github.com/tobiolutimehin/FolderRules.git
brew install --cask tobiolutimehin/folderrules/folder-rules
open "/Applications/Folder Rules.app"
```

For Homebrew updates, open **Settings → Check Now**. When a new version is available, click **Update & Restart**. Folder Rules reopens after the upgrade.

Open **App Updates** in the sidebar to review the other apps on your Mac. It checks daily for verified Homebrew updates and installs the apps you approve. [Using App Updates](GUIDE.md#app-updates)

> Apple hasn’t notarized this release. [If macOS blocks the first launch](GUIDE.md#if-your-mac-blocks-folder-rules)

[Download the 1.4.0 DMG](https://github.com/tobiolutimehin/FolderRules/releases/download/v1.4.0/FolderRules-1.4.0-arm64.dmg) · [Switch to Homebrew](DISTRIBUTION.md#switch-to-homebrew) · [Upgrade from 1.2.1 or earlier](DISTRIBUTION.md#upgrading-from-121-or-earlier)

## Architecture

The [current source](Package.swift) uses MVVM. SwiftUI views send actions to an observable [`Workspace`](Sources/FolderRules/Workspace.swift) view model. It coordinates [RuleCore](Sources/RuleCore) for matching and file operations, and [RuleStorage](Sources/RuleStorage) for persistence.

Closing the [AppKit window](Sources/FolderRules/Application.swift) releases its SwiftUI views. The workspace keeps watching folders, finishes pending work, and remembers preview selections.

<p align="center">
  <picture>
    <source media="(max-width: 940px) and (prefers-color-scheme: dark)" srcset="docs/images/planner-compact.svg#dark">
    <source media="(max-width: 940px)" srcset="docs/images/planner-compact.svg">
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/planner.svg#dark">
    <img src="docs/images/planner.svg" alt="Preview and Auto-Move share Engine.scan. You confirm selected rows in Preview. Auto-Move rechecks file snapshots. Both paths call Store.move for each file.">
  </picture>
</p>

The [editor’s live sample](Sources/RuleCore/RuleSample.swift), Preview, and Auto-Move share one read-only planner. [`Engine.scan`](Sources/RuleCore/Engine.swift) returns a `Plan` for each proposed move, with a snapshot of the source, the destination, and any conflict.

- **Preview** explains skipped files and submits only [checked, unblocked rows](Sources/FolderRules/Folder/PreviewSelection.swift).
- **Auto-Move** waits for at least 1.5 seconds of stable metadata, then [rechecks each file](Sources/RuleCore/Watcher.swift) before moving it.

The [workspace](Sources/FolderRules/Workspace+Moves.swift) serializes previews, moves, and undo on the main actor. Scans and renames run off the UI thread.

### When does one new file require a full scan?

The [FSEvents watcher](Sources/RuleCore/FileWatcher.swift) normally checks only changed names. It combines up to 1,024 distinct names per pending request. Overflow, dropped events, renames, hard links, and transfer markers [trigger a full scan](Tests/RuleCoreTests/ScanRequestTests.swift).

Rules based on age or rank also need a full inventory. Suppose a rule keeps the 20 newest screenshots. When you take a 21st, **the oldest of the original 20** becomes eligible for archiving. The planner [ranks eligible files](Tests/RuleCoreTests/RetentionTests.swift) by modification time, excluding files claimed by earlier rules.

One shared timer handles the settling period and checks every minute for missed events and files that [qualify as they age](Sources/RuleCore/TimeEvaluation.swift).

### What if the app quits mid-move?

A filesystem rename and a SQLite write can’t share a transaction. Folder Rules journals each move separately.

1. [`Store.move`](Sources/RuleStorage/Store.swift) writes the intended move to SQLite.
2. [`Engine.perform`](Sources/RuleCore/UndoSafety.swift) rechecks file and directory identities, then uses `renameatx_np` for an exclusive, same-volume move. It rejects symlinks and never overwrites files.
3. The store saves the result to Activity and clears the pending move in one transaction.

On relaunch, [recovery](Tests/RuleCoreTests/JournalTests.swift) checks both locations without repeating the move. If the result is ambiguous, Folder Rules pauses automation for that folder.

### Local storage and updates

Rules run offline and inspect only files directly inside selected folders. They never read file contents. There’s no account or telemetry.

[SQLite records](GUIDE.md#permissions-and-local-storage) use AES-GCM with a key in the login Keychain. [Configuration exports](GUIDE.md#backup-and-restore) are plain JSON.

Optional [release checks](GUIDE.md#update-checks) contact GitHub. [HomebrewUpdate](Sources/HomebrewUpdate) checks that Homebrew manages this copy and that the [cask](Casks/folder-rules.rb) offers the requested version. [FolderRulesUpdater](Sources/FolderRulesUpdater) waits for the app to quit, upgrades the cask, verifies the installed version, and reopens the app.

<details>
<summary>Where to start in the source</summary>

The [FolderRules app](Sources/FolderRules) depends on RuleCore, RuleStorage, HomebrewUpdate, and AppUpdates. RuleStorage uses RuleCore. Both run independently of SwiftUI and AppKit. [Browse the 1.4.0 release source](https://github.com/tobiolutimehin/FolderRules/tree/v1.4.0).

- **Editing** · [Rule templates](Sources/RuleCore/RuleCatalog.swift), [editor](Sources/FolderRules/Editor), [rule changes and imports](Sources/FolderRules/Workspace+Rules.swift), [conditions](Sources/RuleCore/Conditions.swift), and [rename templates](Sources/RuleCore/RenameTemplate.swift).
- **Watching** · [File identity](Sources/RuleCore/FileFingerprint.swift), [snapshots](Sources/RuleCore/Snapshot.swift), and [restart checkpoints](Sources/RuleCore/WatchBaseline.swift).
- **Persistence** · [SQLite access](Sources/RuleStorage/StoreSQLite.swift), [Keychain access](Sources/RuleStorage/StoreKey.swift), and [portable backups](Sources/RuleCore/Backup.swift).
- **Interface** · [Folder views](Sources/FolderRules/Folder), [keyboard shortcuts](Sources/FolderRules/Commands.swift), and [command search](Sources/FolderRules/Palette.swift).
- **App Updates** · [Discovery, scheduling and update execution](Sources/AppUpdates), [review screen](Sources/FolderRules/AppUpdates) and [Homebrew integration](Sources/HomebrewUpdate).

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

Use Xcode 16 or later. The [Swift package](Package.swift) has no third-party dependencies. Quit any running copy before launching a local build.

```sh
git clone https://github.com/tobiolutimehin/FolderRules.git
cd FolderRules
./run.sh
```

[`run.sh`](run.sh) builds, signs locally, and opens the app. Use `./run.sh --package` to create a ZIP without launching it.

Run the tests from the repository root. The [UI suite](test-ui.sh) briefly takes focus and needs an unlocked Mac.

```sh
swift test
./test-ui.sh
```

<details>
<summary>10,000-file benchmarks and optional filesystem checks</summary>

The default suite exercises real filesystem events, moves, and SQLite recovery. Run the [10,000-entry test](Tests/RuleCoreTests/LargeFolderTests.swift) on its own to measure timing and peak memory. It verifies 512 moves and 12 blocked conflicts, then removes its temporary files.

```sh
swift test --filter LargeFolderTests.tenThousandEntryBurst
```

The [isolated CPU benchmark](.agents/skills/folder-rules-performance/SKILL.md) builds an optimized copy of RuleCore and uses disposable files. It measures three individual arrivals or 130 seconds of idle watching without launching the installed app.

```sh
.agents/skills/folder-rules-performance/scripts/measure.sh --arrival
.agents/skills/folder-rules-performance/scripts/measure.sh --idle
```

- `TEST_LARGE_FOLDER=1 ./test-ui.sh` exercises the UI while watching 10,000 entries.
- Trash tests use a temporary stand-in by default. `TEST_SYSTEM_TRASH=1 swift test --filter CleanupSafetyTests.macOSTrashRoundTrip` moves one disposable file to the real macOS Trash and restores it through Undo.

</details>

[Releases](https://github.com/tobiolutimehin/FolderRules/releases) · [Packaging and distribution](DISTRIBUTION.md#build-and-publish) · [Report an issue](https://github.com/tobiolutimehin/FolderRules/issues)

## License

[GPL-3.0-or-later](LICENSE). Earlier releases retain their own source and attribution notices in the [tagged versions](https://github.com/tobiolutimehin/FolderRules/tags).
