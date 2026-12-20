# Folder Rules

Folder Rules is a personal macOS menu-bar utility based on [Forel](https://github.com/lab421/forel). Choose folders, preview file rules, move matches automatically and undo individual moves or a batch. File organization works offline. Closing the window leaves the watcher running. Quit from the folder icon in the menu bar.

[Private project board](https://github.com/users/tobiolutimehin/projects/7/views/1) · [Milestones](https://github.com/tobiolutimehin/FolderRules/milestones) · [Issues](https://github.com/tobiolutimehin/FolderRules/issues)

## First run

Use a Mac with macOS 14 or later, Xcode 16 or later with Swift 6 and a selected macOS SDK. Open Terminal in the repository and run one command.

```sh
./run.sh
```

This builds a native release with Swift Package Manager, assembles and ad-hoc signs **Folder Rules.app** beside the script, verifies it and opens it. No downloads, account, API key or environment file are required. The app is for local use and has no Developer ID notarization. The build performs strict verification in a temporary directory because file providers can attach Finder metadata in Documents. It checks the signature again at the destination.

Double-click the app on subsequent launches. Keep it in a stable location when using launch at login. Quit before rebuilding a changed binary. A rebuild can cause macOS to ask again for Keychain or folder access. Use a local checkout outside a synced directory if you want to keep the source and builds off your file provider.

### Updating a running copy

Quit the old version from its menu bar, then run **./run.sh** in the updated checkout. The app keeps the same Keychain service and upgrades its SQLite database in place. Back up the application support folder before upgrading if you may need to return to version 1.0. After the first upgraded launch, use the new version with the migrated database. To create a signed archive without interrupting a live watch, run **./run.sh --package**. It writes **.build/Folder Rules.zip** and does not start a second watcher.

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

## Rules and previews

- Rules run from top to bottom. The first enabled match wins, even when blocked. Click a rule to edit it and use its menu to change priority. A rule needs at least one condition. All specified conditions must pass. List up to 32 comma-separated extensions without dots. Any one extension matches, ignoring case.
- Under **More conditions**, choose contains, starts with, ends with, is, is not or does not contain. The default is a case-insensitive comparison against the full filename. You can match case or ignore the last extension. Kind uses common filename extensions alone. Unknown extensions fail a specific kind check. Compare whole file sizes in bytes, KiB, MiB or GiB. Modification age uses calendar days when the file is evaluated. Crossing an age threshold alone does not start a run.
- Choose a visible subfolder directly inside the source or use **Choose Folder** for a separate folder on the same volume. Sources cannot overlap. A destination cannot be a watched root or the app's data directory. The app checks directory identity and never falls back to copying and deleting on another volume.
- Optionally add a literal prefix or use a template such as **{year}-{month}-{name}**. Tokens include the original stem, kind and local modification date components. The final extension is preserved automatically. An explicit **.{extension}** is allowed only at the end. Captured text and unknown tokens are rejected. Names must be visible, single components of at most 255 UTF-8 bytes. No shell expansion, scripting, deletion or overwriting.
- The editor previews up to six matches among the first 500 directory entries. A disabled draft is shown as if enabled. Use **⌘R** for the entire folder. In Preview, select **Unmatched** to inspect why files were skipped. This list is read-only and stays out of the activity log. A sample can miss collisions. Preview creates no directories, changes no files and appends no activity. Automatic moves can continue once you close the editor. Pause to review without automation.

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

The app is an unsandboxed local build. It limits file actions in code to selected directories. Folder rules never read file bodies. FSEvents triggers a rescan of immediate entries. The app uses temporary name and metadata sets in memory. A clean quit stores encrypted identity digests for catch-up, without a plaintext directory listing. No analytics, telemetry, accounts, cloud sync, plug-ins, marketplaces, embedded scripts or hosted control service are included. A folder or export you place in an externally synced location remains subject to your existing sync software.

- **Database** — ~/Library/Application Support/Folder Rules/FolderRules.sqlite. SQLite stores AES-GCM encrypted settings, history, the pending operation, catch-up checkpoints and watcher exclusions. Table structure and record sizes are visible. History includes paths, rule, file metadata, trigger, batch, times and outcomes. Removing a folder clears its watcher state. Its history remains until rotation or **Clear Activity**. Separate exclusions retain restored identities and up to 500 failures to prevent repeated moves. Stale exclusions are pruned when watching starts.
- **Key** — generic password **Folder Rules database key**, service **local.FolderRules.storage**, account **database-key-v1**. The app uses the local login Keychain without enabling synchronization. The key is never written to the repository, configuration exports or diagnostics.
- **Diagnostics** — **Settings → Export Diagnostics** writes JSON with OS and app versions, counts and service statuses. It excludes paths, names, error text, file contents and secrets. Nothing is sent automatically.

## Backup and restore

1. Choose **Settings → Export Configuration**. Save the versioned plain JSON somewhere private outside watched folders. It includes paths, folder identity metadata, enabled states, update preference and ordered rules. It excludes history, credentials, macOS permissions and file contents. Back up the files themselves separately.
2. To restore rules, add or select the destination folder, choose **Import Rules**, pick a JSON backup and select a group. Review and import. Imports append disabled rules with fresh IDs. Folder paths from the backup are labels only. Reselect each external destination or choose a local subfolder before enabling those rules. Re-enable rules, preview, and restore watching and preferences explicitly. Repeat per folder. Imports validate the full document and accept up to 8 MB.
3. To preserve history as well, quit and back up the entire application support directory with the original login Keychain using an encrypted Mac backup. Restore both together while the app is closed. A copied database alone cannot be opened without the original key. If the key is lost, preserve the old database separately before starting fresh and importing a JSON backup.

## Update checks and environment

Checks are off by default. Opting in performs an immediate check and another at each launch. **Check Now** is available while enabled. The app makes a credential-free HTTPS request to [GitHub’s latest release endpoint](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) using an ephemeral session. GitHub receives ordinary network request metadata. No folder information is sent. The app compares numeric three-part release tags with an optional leading v. It never downloads or installs an update.

This personal checkout has no published release channel. By default the check follows **Forel source** releases against the upstream 1.3.0 baseline. Those releases are for reviewing upstream changes. To check your own Folder Rules builds instead, copy **.env.example** to **.env**, set **PUBLIC_RELEASE_REPO=owner/repository** to your public release repository, and rebuild. The comparison then uses the app bundle version. The script reads only that public identifier as data. Keep any local development secrets in the ignored **.env** and never put credentials in the repository name, examples or source.

## Architecture and tests

| Component | Responsibility |
| --- | --- |
| Sources/RuleCore/Engine.swift | Shared first-match planner, immutable previews and metadata checks |
| Conditions.swift, RenameTemplate.swift, DraftPreview.swift | Filename and metadata matching, safe substitutions and cancellable editor samples |
| UndoSafety.swift | Verified move receipts, exclusive moves, reversal and interruption recovery |
| FileWatcher.swift, Watcher.swift, FileFingerprint.swift, WatchBaseline.swift | Native FSEvents signals, per-folder catch-up, settling and identity validation |
| Store.swift, StoreSQLite.swift, StoreKey.swift | Checked system SQLite calls, transactional journal and history, CryptoKit record encryption and Security framework Keychain access |
| Backup.swift and Models.swift | Versioned portable JSON and typed rules |
| Sources/FolderRules | SwiftUI workspace and single settings screen, AppKit menu bar, command window and file panels, ServiceManagement login control and optional release check |
| Workspace.swift | Main-actor ownership of the store and UI, serialized work, off-main planning and file operations |
| Packaging | App metadata, original icon and its SwiftUI source |

Run from the repository root.

```sh
swift test
./test-ui.sh
```

The first command runs Swift Testing and XCTest, including real FSEvents, filesystem moves and SQLite reopen checks. The UI command builds a debug executable and briefly focuses a real window on an unlocked Mac. It sends AppKit events to its own window, verifies editor dismissal, command search, preview, selected move, persisted log, settings, text versus file undo, both auto-move modes, a separate destination, template renaming, batch undo and pause. The debug-only harness uses throwaway folders, a separate test database and a process-local key. It skips the real global shortcut, login registration and the network. Keep the test window focused. No account or permissions setup is required. For a real-window check while a 10,000-entry folder is watched, run **TEST_LARGE_FOLDER=1 ./test-ui.sh**. The core benchmark also creates 10,000 temporary entries, reports timing and peak process memory, verifies 512 moves and 12 blocked conflicts, and cleans up its fixtures.

## Uninstall

1. Undo any moves you want to reverse before clearing data. Export any configuration you want to keep. Pause watchers, turn off **Launch at login** and quit from the menu bar. If needed, remove Folder Rules from **System Settings → General → Login Items & Extensions** and revoke its entries under **Privacy & Security → Files & Folders**.
2. Move **Folder Rules.app** and any copies to Trash. Remove the source checkout if unwanted, including its ignored **.build**, **.swiftpm** and **.env**. Keep or remove any separately saved JSON files yourself.
3. Remove **~/Library/Application Support/Folder Rules/**, including SQLite sidecars. If present, remove **~/Library/Preferences/local.FolderRules.app.plist**, **~/Library/Caches/local.FolderRules.app/** and **~/Library/Saved Application State/local.FolderRules.app.savedState/**.
4. In Keychain Access, find **Folder Rules database key** in the login keychain. Verify service **local.FolderRules.storage** and account **database-key-v1** before deleting it. Deleting this key makes remaining encrypted backups unreadable without a separately backed-up key.
5. The app installs no helper or launch daemon. Previously moved files and created subfolders stay in place. Review them in Finder before deleting anything.

## License and origin

GPL-3.0-or-later. See [LICENSE](LICENSE). This independent build adapts [Forel at a9c4ce6](https://github.com/lab421/forel/tree/a9c4ce6211cde6327ee44fb15ade52d4d44c1a8c), copyright 2026 Lab421. Adapted files retain notices and modification dates. The adaptations cover FSEvents and settling, identity and catch-up checks, transfer readiness, system-file filtering, SQLite statements, undo safety, conditions, rename token handling, the editor preview and their tests. Reference implementations include Forel’s WatcherCoordinator, UndoSafety, ConditionEvaluator, ActionExecutor, RenamePatternTokens, RuleMatchPreview and RuleEditorView. The related private issues link to pinned upstream sources and test cases. The command window, icon, focused move engine, local data model and application are independent of Forel’s branding, database and licensing service. This project is unaffiliated with Lab421.
