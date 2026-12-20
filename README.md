# Folder Rules

Folder Rules is a personal macOS menu-bar utility based on [Forel](https://github.com/lab421/forel). Choose folders, write simple rules, preview exact moves and watch new arrivals. Everything works offline. Closing the window leaves the watcher running. Quit from the folder icon in the menu bar.

## First run

Use a Mac with macOS 14 or later, Xcode 16 or later with Swift 6 and a selected macOS SDK. Open Terminal in the repository and run one command.

```sh
./run.sh
```

This builds a native release with Swift Package Manager, assembles and ad-hoc signs **Folder Rules.app** beside the script, verifies it and opens it. No downloads, account, API key or environment file are required. The app is for local use and has no Developer ID notarization. The build performs strict verification in a temporary directory because file providers can attach Finder metadata in Documents. It checks the signature again at the destination.

Double-click the app on subsequent launches. Keep it in a stable location when using launch at login. Quit before rebuilding a changed binary. A rebuild can cause macOS to ask again for Keychain or folder access. Use a local checkout outside a synced directory if you want to keep the source and builds off your file provider.

## Try it with a disposable folder

1. Put a sample file named **Invoice-042.pdf** in a new folder. Press **⌘O** to choose that folder. Watching starts paused.
2. Press **⌘N**. Set the rule name to **File invoices**, extensions to **pdf**, name contains to **invoice**, move into to **Invoices** and prefix to **Filed-**. Save the rule.
3. Press **⌘K**, type **prev** and press **Return**. Check the proposed move to **Invoices/Filed-Invoice-042.pdf**. Preview only inspects names and metadata. It creates no folders and writes no activity.
4. Uncheck anything you want to leave in place. Press **⌘Return** to move the selected files. The Activity tab shows the results and any errors.
5. Turn on **Watching** or search for **Watch new arrivals**. Add **Invoice-043.pdf**. After the file settles, it moves automatically. Pause from the window or menu bar.

| Shortcut | Action |
| --- | --- |
| ⌃⌥⌘R | Open command search globally while the app runs |
| ⌘K | Search commands, rule names and folders in the window |
| ↑ / ↓, Return, Esc | Navigate, run or dismiss search |
| ⌘O / ⌘N | Choose a folder / add a rule |
| ⌘1 / ⌘2 / ⌘3 | Rules / Preview / Activity |
| ⌘R / ⌘Return | Refresh preview / move selected files from Preview |
| ⌘, / ⌘W / ⌘Q | Settings / close window / quit |

## How files are handled

- Only visible regular files directly inside the chosen folder are eligible. Nested folders, symbolic links, Finder metadata, common download placeholders and busy copies are skipped. Choose separate, non-overlapping folders. Picking a symlink resolves to its real location.
- Rules run in list order. Click a rule to edit it or use its menu to change priority. The first enabled match wins. Match any of 1–32 comma-separated extensions without leading dots, plus an optional substring of the full filename. Both comparisons ignore case. A blocked match stops there.
- The only action moves into a single visible subfolder on the same volume and optionally adds a literal prefix. No arbitrary paths, scripts, shell expansion, deletion or overwrites. Keep generated names within 255 UTF-8 bytes. Paths with traversal, separators, control characters or hidden names are rejected.
- The engine rechecks the source identity, timestamps and size before applying a plan. It checks the destination and performs an exclusive, no-symlink rename relative to an open directory. Unsupported filesystems fail closed. A batch can succeed partially. Check Activity before retrying. There is no automatic undo. Move files back with Finder while watching is paused.
- Enabling or resuming a watch, including at launch, takes a fresh baseline. Use Preview for existing files and files added while paused or quit. Edits and rapid external replacements of an existing name without an observed gap can count as the same file. After a successful app move the same name can arrive again.
- The watcher waits for unchanged metadata across scans at least 1.5 seconds apart. This is a heuristic. For slow transfers, use a temporary download extension until complete. Manual Preview skips known busy files but does not wait for the settling interval.
- A replacement folder at the same path is checked against the stored inode and birth time. If the folder disappears, changes or becomes inaccessible, check its location and permissions. Select it again with **⌘O** if you intend to use a replacement. Review the preview before resuming.

## Permissions and local storage

| Access | Purpose and control |
| --- | --- |
| Files & Folders | The chooser explains access when you add a folder. macOS may ask for access to protected locations. If denied, use **Review File Access** in the folder menu or Settings. The app explains why before offering to open System Settings. Full Disk Access is never requested. |
| Login Keychain | First use creates a random 256-bit key in the local login Keychain. The app retrieves it to open saved records. Unlock the login Keychain and use **Try Again** after a denial. Missing or mismatched keys leave existing records intact. |
| Login Items | Optional. Turn on **Launch at login** in Settings to register the bundled app with macOS. If approval is required, the app explains the reason before opening Login Items. |
| Keyboard | A single Carbon hotkey registration handles the global shortcut. Local keyboard handling is scoped to the app window. No global keyboard monitor, Accessibility, Input Monitoring or screen recording access is needed. If registration fails, use the menu bar or ⌘K. |

The app is an unsandboxed local build. It limits file actions in code to selected directories. Folder rules never read file bodies. FSEvents triggers a rescan of immediate entries. The app keeps temporary name and metadata sets in memory. No analytics, telemetry, accounts, cloud sync, plug-ins, marketplaces, embedded scripts or hosted control service are included. A folder or export you place in an externally synced location remains subject to your existing sync software.

- **Database** — ~/Library/Application Support/Folder Rules/FolderRules.sqlite. SQLite stores AES-GCM encrypted JSON records for settings and the newest 500 attempted actions across all folders. Table structure and record sizes are visible. Activity includes the rule, folder ID, original name, relative destination, time and any error. Removing a folder leaves past records until rotation or **Clear Activity**.
- **Key** — generic password **Folder Rules database key**, service **local.FolderRules.storage**, account **database-key-v1**. The app uses the local login Keychain without enabling synchronization. The key is never written to the repository, configuration exports or diagnostics.
- **Diagnostics** — **Settings → Export Diagnostics** writes JSON with OS and app versions, counts and service statuses. It excludes paths, names, error text, file contents and secrets. Nothing is sent automatically.

## Backup and restore

1. Choose **Settings → Export Configuration**. Save the versioned plain JSON somewhere private outside watched folders. It includes paths, folder identity metadata, enabled states, update preference and ordered rules. It excludes history, credentials, macOS permissions and file contents. Back up the files themselves separately.
2. To restore rules, add or select the destination folder, choose **Import Rules**, pick a JSON backup and select a group. Review and import. Imports append disabled rules with fresh IDs. Folder paths from the backup are labels only. Re-enable rules, preview, and restore watching and preferences explicitly. Repeat per folder. Imports validate the full document and accept up to 8 MB.
3. To preserve history as well, quit and back up the entire application support directory with the original login Keychain using an encrypted Mac backup. Restore both together while the app is closed. A copied database alone cannot be opened without the original key. If the key is lost, preserve the old database separately before starting fresh and importing a JSON backup.

## Update checks and environment

Checks are off by default. Opting in performs an immediate check and another at each launch. **Check Now** is available while enabled. The app makes a credential-free HTTPS request to [GitHub’s latest release endpoint](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) using an ephemeral session. GitHub receives ordinary network request metadata. No folder information is sent. The app compares numeric three-part release tags with an optional leading v. It never downloads or installs an update.

This personal checkout has no published release channel. By default the check follows **Forel source** releases against the upstream 1.3.0 baseline. Those releases are for reviewing upstream changes. To check your own Folder Rules builds instead, copy **.env.example** to **.env**, set **PUBLIC_RELEASE_REPO=owner/repository** to your public release repository, and rebuild. The comparison then uses the app bundle version. The script reads only that public identifier as data. Keep any local development secrets in the ignored **.env** and never put credentials in the repository name, examples or source.

## Architecture and tests

| Component | Responsibility |
| --- | --- |
| Sources/RuleCore/Engine.swift | Shared first-match planner, immutable previews, metadata checks and exclusive moves |
| FileWatcher.swift, Watcher.swift, FileFingerprint.swift | Native FSEvents signals, a per-folder baseline, settling and identity validation |
| Store.swift, StoreSQLite.swift, StoreKey.swift | Checked system SQLite calls, transactional history, CryptoKit record encryption and Security framework Keychain access |
| Backup.swift and Models.swift | Versioned portable JSON and typed rules |
| Sources/FolderRules | SwiftUI workspace and single settings screen, AppKit menu bar, command window and file panels, ServiceManagement login control and optional release check |
| Workspace.swift | Main-actor ownership of the store and UI, serialized work, off-main planning and file operations |
| Packaging | App metadata, original icon and its SwiftUI source |

Run from the repository root.

```sh
swift test
./test-ui.sh
```

The first command runs Swift Testing and XCTest, including real FSEvents, filesystem moves and SQLite reopen checks. The UI command builds a debug executable and briefly focuses a real window on an unlocked Mac. It sends AppKit events to its own window, verifies editor dismissal, command search, preview, selected move, persisted log, settings, automatic move and pause. The debug-only harness uses throwaway folders, a separate test database and a process-local key. It skips the real global shortcut, login registration and the network. Keep the test window focused. No account or permissions setup is required.

## Uninstall

1. Export any configuration you want to keep. Pause watchers, turn off **Launch at login** and quit from the menu bar. If needed, remove Folder Rules from **System Settings → General → Login Items & Extensions** and revoke its entries under **Privacy & Security → Files & Folders**.
2. Move **Folder Rules.app** and any copies to Trash. Remove the source checkout if unwanted, including its ignored **.build**, **.swiftpm** and **.env**. Keep or remove any separately saved JSON files yourself.
3. Remove **~/Library/Application Support/Folder Rules/**, including SQLite sidecars. If present, remove **~/Library/Preferences/local.FolderRules.app.plist**, **~/Library/Caches/local.FolderRules.app/** and **~/Library/Saved Application State/local.FolderRules.app.savedState/**.
4. In Keychain Access, find **Folder Rules database key** in the login keychain. Verify service **local.FolderRules.storage** and account **database-key-v1** before deleting it. Deleting this key makes remaining encrypted backups unreadable without a separately backed-up key.
5. The app installs no helper or launch daemon. Previously moved files and created subfolders stay in place. Review them in Finder before deleting anything.

## License and origin

GPL-3.0-or-later. See [LICENSE](LICENSE). This independent build adapts [Forel at a9c4ce6](https://github.com/lab421/forel/tree/a9c4ce6211cde6327ee44fb15ade52d4d44c1a8c), copyright 2026 Lab421. Adapted files retain notices and modification dates. They cover the native watcher, file identity, busy-file checks, system-file filters and SQLite statement handling. The command window, icon, focused move engine, local data model and application are independent of Forel’s branding, database and licensing service. This project is unaffiliated with Lab421.
