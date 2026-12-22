# Folder Rules

Folder Rules organizes files from the macOS menu bar. Choose folders, preview rules, automatically organize new arrivals or clean up older files, and undo individual moves or a batch. File organization works offline. Closing the window leaves the watcher running. Quit from the folder icon in the menu bar.

[Installation](#installation) · [First run](#first-run) · [Comparison with Hazel 6](HAZEL-6.md) · [Milestones](https://github.com/tobiolutimehin/FolderRules/milestones) · [Issues](https://github.com/tobiolutimehin/FolderRules/issues)

## Installation

Folder Rules requires **macOS 14 or later**. The [Homebrew cask](#homebrew) and [DMG](#dmg) are for **Apple silicon**. Both use the same public release. Choose one method and run only one copy at a time.

> **Signing notice** — These builds are ad-hoc signed and lack Apple notarization. Gatekeeper rejected the downloaded Homebrew copy of 1.2.0 during testing. If macOS blocks the app, leave security protections enabled and [build from source](#build-from-source).

**Before upgrading or switching methods**, export your settings, quit Folder Rules from its menu bar icon and [back up your history](#backup-and-restore). Closing the window leaves the watcher running. Version 1.2 upgrades the local database on first launch. Use the new version with that database going forward.

### Homebrew

You can install from the public tap without a GitHub account. If you already have a manually installed `/Applications/Folder Rules.app`, move that app bundle aside first. Keep your Application Support folder and Keychain item.

```sh
brew tap tobiolutimehin/folderrules https://github.com/tobiolutimehin/FolderRules.git
brew install --cask tobiolutimehin/folderrules/folder-rules
```

Open **Folder Rules** from Applications. For future updates, quit the app, run the following commands and reopen it. Starting with 1.2.1, the optional in-app check tells you when a new Folder Rules release is available. Homebrew handles installation.

```sh
brew update
brew upgrade --cask tobiolutimehin/folderrules/folder-rules
```

### DMG

1. Download the `.dmg` and matching `.dmg.sha256` from the [latest release](https://github.com/tobiolutimehin/FolderRules/releases/latest).
2. Open Terminal in the folder containing both downloads. The example below uses 1.2.1. Substitute the exact checksum filename you downloaded.

   ```sh
   shasum -a 256 -c FolderRules-1.2.1-arm64.dmg.sha256
   ```

3. Proceed only if the result says **OK**. Open the DMG, drag **Folder Rules.app** onto **Applications**, eject the image and launch the app from Applications.
4. To update a manual installation, repeat these steps with the new release. If Homebrew installed your copy, use `brew upgrade` instead.

### Build from source

With Xcode 16 or later, Swift 6 and a selected macOS SDK, open Terminal in a trusted checkout of this repository and run one command.

```sh
./run.sh
```

The script creates **Folder Rules.app** in the repository, signs it locally, verifies it and opens it. Once you have the source and toolchain, the build needs no downloads, account, API key or environment file.

Double-click the app on subsequent launches. Keep it in a stable location when using launch at login. Quit before rebuilding a changed binary. A rebuild can cause macOS to ask again for Keychain or folder access. Use a local checkout outside a synced directory if you want to keep the source and builds off your file provider.

To update a source build, quit the app and run `./run.sh` in the updated checkout. To package without launching, use `./run.sh --dmg` or `./run.sh --package` for a ZIP. Both write to `.build/`. See the [distribution guide](DISTRIBUTION.md#build-and-publish) for publishing a new Homebrew version.

## First run

Open the folder icon in the menu bar and press **⌘O** to choose a folder. It starts paused. Pick an editable [rule template](#make-one-folder-self-cleaning), press **⌘N** to write your own, or choose **Import Rules** to load a [Folder Rules JSON backup](#backup-and-restore). Imported rules start disabled. Review their destinations, enable the rules you want, then press **⌘R** to preview the folder before starting automatic moves.

## Try it with a disposable folder

1. In a new disposable folder, add **Invoice-042.pdf**. Press **⌘O** to choose the folder. It starts paused.
2. Press **⌘N**. Enter **File invoices**, extension **pdf**, name contains **invoice**, subfolder **Invoices** and prefix **Filed-**. Check the read-only sample. The first new rule suggests automatic moves for new arrivals. For this exercise, choose **Keep auto-move off**, then **Save Rule**.
3. Press **⌘K**, type **prev** and press **Return**. Check the proposed move to **Invoices/Filed-Invoice-042.pdf**. Uncheck anything you want to leave in place. Press **⌘Return** to move the selection. Check Activity, then press **⌘Z** to restore the original file.
4. Choose **Start Auto-Move → Auto-Move New Files Only**. Add **Invoice-043.pdf**. It moves after it settles. The previously restored file stays put. Use **Activity → Undo** on a single row or **Undo Last Batch** for the most recent reversible group in this folder.
5. To organize a backlog, use **Auto-Move Existing & New Files**. This runs all enabled rules on existing files, including on launch, resume and rule edits. Review the full preview first. Use **Pause Automatic Moves** to stop.

A rule name is just a label. If a rule is named “File images” but its extension list contains only **zip**, a PNG will stay in place. Enter **png** in Extensions to match PNGs. Subfolder names also have no effect on matching.

| Shortcut | Action |
| --- | --- |
| ⌃⌥⌘R | Open command search globally while the app runs |
| ⌘K | Search commands, rule names and folders in the window |
| ↑ / ↓, Return, Esc | Navigate, run or dismiss search |
| ⌘O / ⌘N | Choose a folder / add a rule |
| ⌘1 / ⌘2 / ⌘3 | Rules / Preview / Activity |
| ⌘R / ⌘Return | Refresh preview / move selected files from Preview |
| ⌘Z | Undo the latest reversible move or batch in the selected folder. In an active text field it edits text |
| ⌘F / ⌥⌘F / ⇧⌘F | Search Activity / open date, rule, outcome and trigger filters / clear filters |
| ⌘, / ⌘W / ⌘Q | Settings / close window / quit |

## Make one folder self-cleaning

1. Select the folder. To review a busy folder in peace, pause its automatic moves first. Open **Templates** or press **⌘K** and search for **cleanup**. A new folder shows the six editable templates immediately.
2. Start with **Archive old files**. Choose **Last modified → Older than** and a number of calendar days. Optionally enter extensions or a filename condition. Leave them blank to cover all eligible files. For an exception, create a **Protect** rule, for example **Protect marked files**, and place it above cleanup. New protection rules go first.
3. Pick **Move to folder** to archive into a child or a same-volume folder you select. Choose **Move to Trash** for the system Trash. Check the sample, save with automatic moves off, then press **⌘R** for the full list. **Unmatched** explains protections and exclusions. No settings change when you cancel.
4. Choose **Start Auto-Move → Auto-Move Existing & New Files** to keep the whole folder clean. This applies **every enabled rule** in that folder. Choosing **New Files Only** leaves the initial contents alone, including as they age. Pause to stop processing. Manual previews consider all eligible files in both modes.

| Starter | Initial behavior |
| --- | --- |
| Archive old files | Archive files last modified more than 30 days ago |
| Keep the newest files | Keep the 20 most recently modified matches and archive older matches |
| Archive installers | File matching disk images and installers after 14 days |
| Archive screenshots | File supported image names beginning with Screenshot after 7 days |
| File invoices | Move PDFs containing invoice in their name to Invoices |
| Protect marked files | Stop later rules for names beginning with Keep- |

**Age means time since last modification.** A file newly copied into a folder may already be old enough. A running watch checks pending time thresholds on its one-minute reconciliation cycle and after wake. A file need not change again. New-arrival mode preserves pending age and rank candidates across a clean restart. Quitting stops background work. Use launch at login if desired.

**Keep the newest** accepts 1–10,000. The ranking uses modification time, breaking ties by filename. Each rule counts only files that reach it and meet its other filename, kind and size filters. The most recent N stay protected from all later rules. A date filter, if set, applies to the rest. For example, keep the newest 10 matching PDFs and move only the remainder older than 90 days. The count is per rule and folder. Protecting a file earlier removes it from that group.

**Trash is opt-in.** Automatic activation and changes to running rules that can send files to Trash require confirmation. Manual runs also ask before moving a selection containing Trash actions. Imported rules start disabled. The app asks macOS for the source volume’s Trash and uses the same exclusive, journaled move as Archive. It does not enumerate Trash, create a substitute, permanently delete files or empty Trash. Unavailable locations, conflicting names and volume changes block the action. Restore through Activity or **⌘Z** while the file remains unchanged and the original name is free. Finder’s Put Back command may be unavailable. If Trash is emptied by macOS, another app or the user, Undo cannot recover the file.

## Rules and previews

- Rules run from top to bottom. The first enabled match wins, even when blocked. Click a rule to edit it and use its menu to change priority. A rule needs at least one condition. All specified conditions must pass. List up to 32 comma-separated extensions without dots. Any one extension matches, ignoring case.
- Under **More conditions**, choose contains, starts with, ends with, is, is not or does not contain. The default is a case-insensitive comparison against the full filename. You can match case or ignore the last extension. Kind uses common filename extensions alone. Unknown extensions fail a specific kind check. Compare whole file sizes in bytes, KiB, MiB or GiB. Automatic age checks use calendar days in the current time zone.
- Choose a visible subfolder directly inside the source or use **Choose Folder** for a separate folder on the same volume. Sources cannot overlap. A destination cannot be a watched root or the app's data directory. The app checks directory identity and never falls back to copying and deleting on another volume.
- Optionally add a literal prefix or use a template such as **{year}-{month}-{name}**. Tokens include the original stem, kind and local modification date components. The final extension is preserved automatically. An explicit **.{extension}** is allowed only at the end. Captured text and unknown tokens are rejected. Names must be visible, single components of at most 255 UTF-8 bytes. No shell expansion, scripting, permanent deletion or overwriting.
- The editor previews up to six matches among the first 500 directory entries. A keep-newest rule requires ranking the whole folder, still displaying up to six matches. A disabled draft is shown as if enabled. Use **⌘R** for the entire folder. In Preview, select **Unmatched** to inspect why files were skipped. This list is read-only and stays out of the activity log. A sample can miss collisions. Preview creates no directories, changes no files and appends no activity. Automatic moves can continue once you close the editor. Pause to review without automation.

## Watching, recovery and undo

**New files only** takes a baseline on first activation or after an intentional pause. Files already present stay in place. A clean quit while watching saves a one-use checkpoint of up to 10,000 file identities per folder. On next launch, new or replaced files can catch up. An in-place edit of a preexisting file does not count as an arrival. After a crash, an upgrade from the first version, or a checkpoint overflow, use Preview to check files added while closed. **Existing & new** also evaluates the initial contents. The mode is saved per folder. Upgrading does not enable backlog processing on an existing watch.

Only visible regular files directly inside a chosen folder are eligible. Symlinks, subfolders, system files, known placeholders, Finder busy copies and targets with common browser transfer sidecars are skipped. The watcher listens to FSEvents, checks again every minute and waits for stable metadata over at least 1.5 seconds. A stalled writer without a temporary filename or sidecar can appear complete. Manual Preview checks readiness without waiting for this interval. If a folder disappears or is replaced, correct its location or permissions and use **⌘O** to reselect it, review the rules and restart.

The engine verifies file identity, dates and size, pins directory descriptors and requests an exclusive no-symlink rename. A conflict or unsupported operation leaves the source in place. The app journals intent before directory creation or a rename. After an interruption it checks identity at both locations without replaying the operation. An ambiguous result pauses that folder for review. A newly created subfolder may remain empty.

**Undo** restores the original name and location. It refuses to overwrite another item or reverse a move when the file has changed, disappeared, been replaced or is busy, or when the original directories cannot be verified. Resolve a conflict and retry from Activity. Restored files are excluded from automatic processing across restarts and rule edits until moved manually or replaced. A manual preview can still refile them. The app never deletes an empty folder on undo.

Activity and undo cover the latest **500 attempts across all folders**. Older entries rotate out, including early entries in a larger batch. A batch can succeed partially and only the retained, reversible entries are offered. The button shows how many are available. Check individual errors in Activity. Clearing activity removes undo history. Entries from the first app version, removed folders and moves without verified result metadata cannot be undone. Keep independent backups of important files.

## Permissions and local storage

| Access | Purpose and control |
| --- | --- |
| Files & Folders | Separate choosers explain access to source and destination folders. macOS may ask for access to protected locations. If denied, use **Review File Access** in the folder menu or Settings. The app explains why before offering to open System Settings. Full Disk Access is never requested. |
| Login Keychain | First use creates a random 256-bit key in the local login Keychain. The app retrieves it to open saved records. Unlock the login Keychain and use **Try Again** after a denial. Missing or mismatched keys leave existing records intact. |
| Login Items | Optional. Turn on **Launch at login** in Settings to register the bundled app with macOS. If approval is required, the app explains the reason before opening Login Items. |
| Keyboard | A single Carbon hotkey registration handles the global shortcut. Local keyboard handling is scoped to the app window. No global keyboard monitor, Accessibility, Input Monitoring or screen recording access is needed. If registration fails, use the menu bar or ⌘K. |

The app is an unsandboxed local build. It limits file actions in code to selected directories. Folder rules never read file bodies. For ordinary file events, the watcher checks changed names directly. It rescans immediate entries when a rule depends on other files or elapsed time, a notification is ambiguous, or the periodic safety check runs. The app uses temporary name and metadata sets in memory. A clean quit stores encrypted identity digests for catch-up, without a plaintext directory listing. No analytics, telemetry, accounts, cloud sync, plug-ins, marketplaces, embedded scripts or hosted control service are included. A folder or export you place in an externally synced location remains subject to your existing sync software.

- **Database** — ~/Library/Application Support/Folder Rules/FolderRules.sqlite. SQLite stores AES-GCM encrypted settings, history, the pending operation, catch-up checkpoints and watcher exclusions. Table structure and record sizes are visible. History includes paths, rule, file metadata, trigger, batch, times and outcomes. Removing a folder clears its watcher state. Its history remains until rotation or **Clear Activity**. Separate exclusions retain restored identities and up to 500 failures to prevent repeated moves. Stale exclusions are pruned when watching starts.
- **Key** — generic password **Folder Rules database key**, service **local.FolderRules.storage**, account **database-key-v1**. The app uses the local login Keychain without enabling synchronization. The key is never written to the repository, configuration exports or diagnostics.
- **Diagnostics** — **Settings → Export Diagnostics** writes JSON with OS and app versions, counts and service statuses. It excludes paths, names, error text, file contents and secrets. Nothing is sent automatically.

## Backup and restore

1. Choose **Settings → Export Configuration**. Save the versioned plain JSON somewhere private outside watched folders. It includes paths, folder identity metadata, enabled states, update preference and ordered rules. It excludes history, credentials, macOS permissions and file contents. Back up the files themselves separately.
2. To restore rules, add or select the destination folder, choose **Import Rules**, pick a JSON backup and select a group. Review and import. Imports append disabled rules with fresh IDs. Folder paths from the backup are labels only. Reselect each external destination or choose a local subfolder before enabling those rules. Re-enable rules, preview, and restore watching and preferences explicitly. Repeat per folder. Imports validate the full document and accept up to 8 MB. Configurations using Protect, keep-newest limits or Trash use backup format 2. Simpler backups remain compatible with format 1.
3. To preserve history as well, quit and back up the entire application support directory with the original login Keychain using an encrypted Mac backup. Restore both together while the app is closed. A copied database alone cannot be opened without the original key. If the key is lost, preserve the old database separately before starting fresh and importing a JSON backup.

## Update checks

Checks are off by default. Opting in performs an immediate check and another at each launch. **Check Now** is available while enabled. The app makes a credential-free HTTPS request to [GitHub’s latest release endpoint](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) using an ephemeral session. GitHub receives ordinary network request metadata. No folder information is sent. The app compares numeric three-part release tags with an optional leading v. It never downloads or installs an update.

Starting with version 1.2.1, the app checks the [latest Folder Rules release](https://github.com/tobiolutimehin/FolderRules/releases/latest) against the version of the installed app. The same repository supplies the [Homebrew tap and DMG releases](DISTRIBUTION.md). Source builds use the same update channel. A development executable without app metadata shows the latest released version only.

## Architecture and tests

Folder Rules uses MVVM with three Swift package targets. `FolderRules` depends on `RuleCore` and `RuleStorage`. `RuleStorage` depends on `RuleCore`. Neither library imports SwiftUI or AppKit.

| Layer | Owner | Example |
| --- | --- | --- |
| Presentation | `FolderRules` | A SwiftUI view sends a command to the observable `Workspace` view model. AppKit owns the menu bar and recreates the hosted window on demand. |
| Rules and file operations | `RuleCore` | The same planner decides which rule wins in editor samples, manual previews and automatic filing. macOS adapters monitor directories and verify file identities. |
| Persistence | `RuleStorage` | The store records a durable intent before a move, then commits the result and clears the journal. It owns the database connection, record encryption and key access. |

The workspace lives for the app session. Closing its window frees the hosted UI while watches, outstanding work and preview choices survive. One shared alarm handles settling deadlines and one-minute recovery checks. The watcher merges pending file names up to 1,024 distinct entries. Overflow, dropped events, renames, hard links and transfer markers trigger a full check. Each watch validates its root and each move checks live metadata before it runs.

| Component | Responsibility |
| --- | --- |
| Sources/RuleCore/Engine.swift | Shared first-match planner, immutable previews and metadata checks |
| Conditions.swift, RenameTemplate.swift, RuleSample.swift | Filename and metadata matching, safe substitutions and cancellable editor samples |
| UndoSafety.swift | Verified move receipts, exclusive moves, reversal and interruption recovery |
| FileWatcher.swift, Watcher.swift, FileFingerprint.swift, WatchBaseline.swift, TimeEvaluation.swift | Native FSEvents, settling, time-based reevaluation, ranking and catch-up |
| Sources/RuleStorage | Checked system SQLite calls, transactional journal and history, CryptoKit record encryption and Security framework Keychain access |
| Backup.swift, Models.swift, RuleCatalog.swift, TrashLocation.swift | Portable JSON, rule definitions, editable starters and macOS Trash resolution |
| Sources/FolderRules | SwiftUI workspace and single settings screen, AppKit menu bar, command window and file panels, ServiceManagement login control and optional release check |
| Workspace.swift, Workspace+Rules.swift, Workspace+Moves.swift | Main-actor ownership of the store and watchers, rule editing and imports, serialized preview, move and undo workflows, off-main planning |
| Folder/ | Rules, imports, activity and file previews. Each preview owns its selection and updates counts as files are checked or moved. |
| Editor/ | Rule fields, filename templates and live samples. The sample and Save action use the same draft conversion. |
| Commands.swift, Palette.swift | Keyboard handling and searchable commands. The palette tracks the highlighted action by ID through live updates. |
| Packaging | App metadata, original icon and its SwiftUI source |

Run from the repository root.

```sh
swift test
./test-ui.sh
```

`swift test` runs Swift Testing and XCTest, including real FSEvents, filesystem moves and SQLite reopen checks. `./test-ui.sh` builds a debug executable and briefly focuses a real window on an unlocked Mac. It sends AppKit events to its own window, verifies editor dismissal, command search, preview, selected move, persisted log, settings, text versus file undo, both auto-move modes, a separate destination, template renaming, batch undo and pause. The debug-only harness uses throwaway folders, a separate test database and a process-local key. It skips the real global shortcut, login registration and the network. Keep the test window focused. No account or permissions setup is required. For a real-window check while a 10,000-entry folder is watched, run **TEST_LARGE_FOLDER=1 ./test-ui.sh**. The core benchmark also creates 10,000 temporary entries, reports timing and peak process memory, verifies 512 moves and 12 blocked conflicts, and cleans up its fixtures.

Trash tests use a temporary stand-in by default. To also exercise the actual macOS Trash, run **TEST_SYSTEM_TRASH=1 swift test --filter CleanupSafetyTests.macOSTrashRoundTrip**. It creates one uniquely named disposable file, moves it to Trash and invokes the normal Undo path. It never lists or clears Trash.

To measure CPU locally, run [the isolated benchmark](.agents/skills/folder-rules-performance/SKILL.md) from the repository root. Each run builds optimized RuleCore and uses disposable files. It never launches the installed app.

```sh
.agents/skills/folder-rules-performance/scripts/measure.sh --arrival
.agents/skills/folder-rules-performance/scripts/measure.sh --idle
```

## Uninstall

If installed via Homebrew, use the [cask removal commands](DISTRIBUTION.md#homebrew) for the app bundle and tap after completing step 1.

1. Undo any moves you want to reverse before clearing data. Export any configuration you want to keep. Pause watchers, turn off **Launch at login** and quit from the menu bar. If needed, remove Folder Rules from **System Settings → General → Login Items & Extensions** and revoke its entries under **Privacy & Security → Files & Folders**.
2. Move **Folder Rules.app** and any copies to Trash. Remove the source checkout if unwanted, including its generated **.build** and **.swiftpm** directories. Keep or remove any separately saved JSON files yourself.
3. Remove **~/Library/Application Support/Folder Rules/**, including SQLite sidecars. If present, remove **~/Library/Preferences/local.FolderRules.app.plist**, **~/Library/Caches/local.FolderRules.app/** and **~/Library/Saved Application State/local.FolderRules.app.savedState/**.
4. In Keychain Access, find **Folder Rules database key** in the login keychain. Verify service **local.FolderRules.storage** and account **database-key-v1** before deleting it. Deleting this key makes remaining encrypted backups unreadable without a separately backed-up key.
5. The app installs no helper or launch daemon. Previously moved files and created subfolders stay in place. Items already sent to Trash stay there until restored or emptied. Review them in Finder before deleting anything.

## License

Folder Rules is distributed under [GPL-3.0-or-later](LICENSE). Earlier releases retain their own source and attribution notices in the [tagged versions](https://github.com/tobiolutimehin/FolderRules/tags).
