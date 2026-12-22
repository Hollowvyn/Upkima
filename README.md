<img src="docs/images/folder-rules.png" align="right" width="92" alt="">

# Folder Rules

Folder Rules is a macOS menu bar app for organizing files automatically. It can file invoices as they arrive in Downloads, archive screenshots after a week or keep the newest 20 files in a folder. You can preview every move before turning on automation.

[Download page](https://tobiolutimehin.github.io/FolderRules/) · [User guide](GUIDE.md) · [Compare with Hazel 6](HAZEL-6.md) · [Build and test](#build-and-test) · [Releases](https://github.com/tobiolutimehin/FolderRules/releases) · [Issues](https://github.com/tobiolutimehin/FolderRules/issues)

## Installation

**Apple silicon · macOS 14 or later** · [Install without Homebrew](#without-homebrew)

### Homebrew (recommended)

With [Homebrew](https://brew.sh/) installed, run these commands in Terminal once. If you already installed from a disk image, [switch to Homebrew](DISTRIBUTION.md#switch-to-homebrew) first.

```sh
brew tap tobiolutimehin/folderrules https://github.com/tobiolutimehin/FolderRules.git
brew install --cask tobiolutimehin/folderrules/folder-rules
```

Open **Folder Rules** from **Applications**. [Try your first rule with one PDF](GUIDE.md#try-it-with-one-pdf).

> Apple hasn’t notarized this build. macOS may block the first launch with either installation method. [What to do if you see a warning](GUIDE.md#if-your-mac-blocks-folder-rules)

**Next time there’s an update**, open **Settings → Check Now** and click **Update & Restart**. Homebrew installs the new version and Folder Rules reopens. You can also [check at launch](GUIDE.md#update-checks).

Already on 1.2.1 or earlier? [Upgrade once to get the button](DISTRIBUTION.md#upgrading-from-121-or-earlier).

### Without Homebrew

[Download Folder Rules 1.3.0 for Mac](https://github.com/tobiolutimehin/FolderRules/releases/download/v1.3.0/FolderRules-1.3.0-arm64.dmg) (2.1 MB). Open the `.dmg`, drag **Folder Rules** into **Applications**, then open it from there. [Step-by-step setup](GUIDE.md#install-without-homebrew)

## What moves and why

In this Downloads folder, four of six files match a rule. Only three will move.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/preview-dark.png">
  <img src="docs/images/preview.png" alt="Preview of Downloads with three moves selected. Studio Invoice.pdf is unchecked and will stay in Downloads.">
</picture>

The **File invoices** rule matches both PDFs shown because their names contain “invoice”. Clicking **Move 3 Selected** sends `Invoice.pdf` to `Invoices/` and leaves the unchecked `Studio Invoice.pdf` in Downloads. Open **Unmatched** to see why the other two files were skipped.

[Try it with one PDF](GUIDE.md#try-it-with-one-pdf) or [explore all six templates](GUIDE.md#make-one-folder-self-cleaning).

## How rules run

Each folder starts paused. A rule can match files by name, extension, kind, size or time since the last edit. It can move a file, rename it during the move, send it to Trash or protect it from later rules.

**The first enabled match wins.** Put **Protect marked files** above **File invoices** and `Keep-Invoice.pdf` stays in place. Reverse the order and it goes into `Invoices/`.

| Action | What happens |
| --- | --- |
| Preview Matches | Review destinations and conflicts without changing files. Click Move to apply the selection. |
| Auto-Move New Files Only | Process new arrivals. Files already in the folder stay put. |
| Auto-Move Existing & New Files | Check existing files and new arrivals. Files can qualify later as they age. |

Closing the window keeps automatic moves running. Use **Pause Automatic Moves** for one folder. Click the folder icon in the menu bar to reopen the window or quit the app.

## File safety and privacy

- **Rules only check files directly inside folders you add.** They skip subfolders and symbolic links. Moves stay on the same volume and never overwrite existing files.
- **Activity keeps the last 500 attempts across all folders.** You can [undo a move or batch](GUIDE.md#undo-a-move) while the files are unchanged and their original names are available.
- **Automatic moves to Trash require approval** when you turn them on. Folder Rules never empties the Trash. Once it’s emptied, the app can’t restore those files.
- **Rules work offline.** They use filenames and metadata without reading file contents. There’s no account or telemetry. [Optional update checks](GUIDE.md#update-checks) contact GitHub without sending folder data.

## Build and test

Use Xcode 16 or later with Swift 6 and the macOS SDK. The project has no external package dependencies. Run this from the repository root to build, sign locally and open **Folder Rules.app**.

```sh
./run.sh
```

Run the tests on an unlocked Mac. The UI suite briefly takes focus.

```sh
swift test
./test-ui.sh
```

The app uses SwiftUI and AppKit. [RuleCore](Sources/RuleCore) handles matching, file operations and undo. [RuleStorage](Sources/RuleStorage) owns persistence. [FolderRules](Sources/FolderRules) connects those operations to the menu bar, editor and preview.

<details>
<summary>Source layout</summary>

Folder Rules uses MVVM across its app, rules and storage targets. `FolderRules` depends on `RuleCore` and `RuleStorage`. `RuleStorage` depends on `RuleCore`. Neither library imports SwiftUI or AppKit.

| Layer | Owner | Example |
| --- | --- | --- |
| Presentation | `FolderRules` | A SwiftUI view sends a command to the observable `Workspace` view model. AppKit owns the menu bar and recreates the hosted window on demand. |
| Rules and file operations | `RuleCore` | The same planner decides which rule wins in editor samples, manual previews and automatic filing. macOS adapters monitor directories and verify file identities. |
| Persistence | `RuleStorage` | The store records a durable intent before a move, then commits the result and clears the journal. It owns the database connection, record encryption and key access. |

The workspace lives for the app session. Closing its window frees the hosted UI while watches, outstanding work and preview choices survive. One shared alarm handles settling deadlines and one-minute recovery checks. The watcher merges pending file names up to 1,024 distinct entries. Ordinary events check changed names directly. Overflow, dropped events, renames, hard links and transfer markers trigger a full check. Time-based and keep-newest rules can also require a full check. Each watch validates its root and each move checks live metadata before it runs.

| Component | Responsibility |
| --- | --- |
| Sources/RuleCore/Engine.swift | Shared first-match planner, immutable previews and metadata checks |
| Conditions.swift, RenameTemplate.swift, RuleSample.swift | Filename and metadata matching, safe substitutions and cancellable editor samples |
| UndoSafety.swift | Verified move receipts, exclusive moves, reversal and interruption recovery |
| FileWatcher.swift, Watcher.swift, FileFingerprint.swift, WatchBaseline.swift, TimeEvaluation.swift | Native FSEvents, settling, time-based reevaluation, ranking and catch-up |
| Sources/RuleStorage | Checked system SQLite calls, transactional journal and history, CryptoKit record encryption and Security framework Keychain access |
| Backup.swift, Models.swift, RuleCatalog.swift, TrashLocation.swift | Portable JSON, rule definitions, editable starters and macOS Trash resolution |
| Sources/FolderRules | SwiftUI workspace and single settings screen, AppKit menu bar, command window and file panels, ServiceManagement login control and optional release check |
| Sources/HomebrewUpdate, Sources/FolderRulesUpdater | Verify the Homebrew installation, run the requested upgrade after quit and reopen the app |
| Workspace.swift, Workspace+Rules.swift, Workspace+Moves.swift | Main-actor ownership of the store and watchers, rule editing and imports, serialized preview, move and undo workflows, off-main planning |
| Folder/ | Rules, imports, activity and file previews. Each preview owns its selection and updates counts as files are checked or moved. |
| Editor/ | Rule fields, filename templates and live samples. The sample and Save action use the same draft conversion. |
| Commands.swift, Palette.swift | Keyboard handling and searchable commands. The palette tracks the highlighted action by ID through live updates. |
| Packaging | App metadata, original icon and its SwiftUI source |

</details>

<details>
<summary>Test coverage and optional filesystem checks</summary>

`swift test` runs Swift Testing and XCTest against real FSEvents, filesystem moves and SQLite reopen checks. The benchmark creates 10,000 temporary entries, measures timing and peak process memory, checks 512 moves and 12 blocked conflicts, then cleans up.

`./test-ui.sh` sends AppKit events to its own debug window. Keep that window focused. It covers command search, editing, preview, selected moves, renaming, persisted activity, settings, undo, both automatic modes and pause. It uses temporary folders, a separate database and a process-local key. It skips global shortcut registration, login registration and the network.

- To exercise the UI while watching 10,000 entries, run `TEST_LARGE_FOLDER=1 ./test-ui.sh`.
- Trash tests use a temporary stand-in by default. To move one disposable file to the real macOS Trash and restore it through Undo, run `TEST_SYSTEM_TRASH=1 swift test --filter CleanupSafetyTests.macOSTrashRoundTrip`. The test never lists or clears Trash.

To measure CPU locally, run [the isolated benchmark](.agents/skills/folder-rules-performance/SKILL.md) from the repository root. Each run builds optimized RuleCore and uses disposable files. It never launches the installed app.

```sh
.agents/skills/folder-rules-performance/scripts/measure.sh --arrival
.agents/skills/folder-rules-performance/scripts/measure.sh --idle
```

</details>

[Build options](DISTRIBUTION.md#build-from-source) · [Package a release](DISTRIBUTION.md#build-and-publish)

## License

Folder Rules is distributed under [GPL-3.0-or-later](LICENSE). Earlier releases retain their own source and attribution notices in the [tagged versions](https://github.com/tobiolutimehin/FolderRules/tags).
