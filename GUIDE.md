# Using Upkima

[About Upkima](README.md) · [Updates](#update-checks) · [Try one PDF](#try-it-with-one-pdf) · [Templates](#make-one-folder-self-cleaning) · [Shortcuts](#keyboard-shortcuts) · [Undo](#undo-a-move) · [Backups](#backup-and-restore) · [Uninstall](#uninstall)

## Installation

Check **Apple menu → About This Mac**. You’ll need an [Apple chip](https://support.apple.com/en-us/116943) (such as Apple M1) and **macOS 14 or later**. Intel Macs can’t run this download.

We recommend Homebrew for easy updates. If you don’t use Homebrew, [download the app directly](#install-without-homebrew). Both install the same app. Apple hasn’t notarized this version, so [macOS may block it on first launch](#if-your-mac-blocks-upkima).

### Install with Homebrew

If you already installed the app by dragging it into Applications, follow the [switching instructions](DISTRIBUTION.md#switch-to-homebrew) first.

Open **Terminal** and run these commands to add and trust the Upkima tap in [Homebrew](https://brew.sh/), then install the app.

```sh
brew tap hollowvyn/upkima https://github.com/Hollowvyn/Upkima.git
brew trust --tap hollowvyn/upkima
brew install --cask upkima
```

When the installation finishes, open **Upkima.app** in Applications. [Try your first rule](#try-it-with-one-pdf) or [upgrade an existing installation](DISTRIBUTION.md#upgrade-from-211-or-earlier).

### Install without Homebrew

[![Download Upkima for Mac](docs/images/download.svg)](https://github.com/Hollowvyn/Upkima/releases/download/v2.9.0/Upkima-2.9.0-arm64.dmg)

1. In **Downloads**, double-click `Upkima-2.9.0-arm64.dmg`.
2. Drag **Upkima.app** onto **Applications** and eject the disk image.
3. Open **Upkima.app** from **Applications**.

<a id="if-your-mac-blocks-folder-rules"></a>

### If your Mac blocks Upkima

If macOS can’t verify Upkima, [check what the warning means](https://support.apple.com/en-us/102445). **Don’t open the app** if you’re unsure or if your Mac says it’s damaged or harmful.

If you trust the source and are sure the app hasn’t been altered, go to **System Settings → Privacy & Security** after trying to open it. Look for **Open Anyway** next to Upkima.

## Try it with one PDF

Closing the window leaves the app running. To reopen it or quit, click the folder with a gear in the menu bar at the top of your screen.

1. Make a folder called **Practice** on your Desktop. Put a **copy** of any PDF inside. Rename the copy **Invoice**, keeping the `.pdf` extension.
2. In Upkima, click **Choose Folder…**, select **Practice** and click **Add Folder**.
3. Click **File invoices**. Leave **After saving** set to **Keep auto-move off** and click **Save Rule**.
4. Click **Preview Matches**. You’ll see that **Invoice.pdf** will go into a new **Invoices** folder inside **Practice**. Nothing has moved yet.
5. Click **Move 1 Selected**. **Activity** opens. Click **Undo** beside the file to put it back.

## Organize your Downloads

Click **+** next to **Folders** and add **Downloads**. If macOS asks for access, Upkima needs it to find and move matching files. Choose **File invoices** or try **Archive screenshots** for screenshots over a week old. Click **Save Rule**, then **Preview Matches**.

Uncheck anything you want to leave in place. Click the green **Move** button to move just the checked files. [See an example preview](README.md#what-moves-and-why)

To sort future downloads automatically, choose **Start Auto-Move → Auto-Move New Files Only**. This leaves existing files alone. You can stop at any time with **Auto · New Files → Pause Automatic Moves**.

Upkima works offline without an account. By default it checks file names, sizes and dates. Reading local text requires separate approval for each rule. [More about privacy and permissions](#permissions-and-local-storage)

## Choose a folder

Click the folder with a gear in the Mac menu bar and choose **Open Upkima**. Click **Choose Folder…** or **+** next to **Folders**. Select the folder and click **Add Folder**. Each folder starts paused and has its own rules.

- **Start with a template.** Click a [template](#make-one-folder-self-cleaning) to see the conditions and destination. Keep **After saving** set to **Keep auto-move off** to review the results first.
- **Create your own rule.** Click **New Rule**. The first blank rule suggests moving new arrivals automatically. Choose **Keep auto-move off** for a manual preview.
- **Restore saved rules.** Use **Import Rules…** in the folder menu to load a [configuration backup](#backup-and-restore). Imported rules start disabled. Check their destinations, then enable the rules you want.

Click **Preview Matches** to review the folder. Uncheck files you want to leave in place for this run. If the preview finds files but none match, click **See Why Files Didn’t Match**.

**Can’t add a folder?** Two watched folders can’t be inside one another. For example, if you already added **Downloads/Practice**, remove it from Upkima before adding **Downloads**. Select **Practice**, open the **…** menu and choose **Remove Folder…**. This removes its rules and the ability to undo its moves. Your files stay where they are.

## Create a custom rule and try the shortcuts

1. In a new disposable folder, add **Invoice-042.pdf**. Press **⌘O** to choose the folder. It starts paused.
2. Press **⌘N**. Enter **File invoices**, extension **pdf**, name contains **invoice** and subfolder **Invoices**. Expand **Rename files (optional)** and set the prefix to **Filed-**. Check the read-only sample. The first new rule suggests automatic moves for new arrivals. For this exercise, choose **Keep auto-move off**, then **Save Rule**.
3. Press **⌘K**, type **prev** and press **Return**. Check the proposed move to **Invoices/Filed-Invoice-042.pdf**. Uncheck anything you want to leave in place. Press **⌘Return** to move the selection. Check Activity, then press **⌘Z** to restore the original file.
4. Choose **Start Auto-Move → Auto-Move New Files Only**. Add **Invoice-043.pdf**. It moves after it settles. The previously restored file stays put. Use **Activity → Undo** on a single row or **Undo Last Batch** for the most recent reversible group in this folder.
5. To organize a backlog, use **Auto-Move Existing & New Files**. This runs all enabled rules on existing files, including on launch, resume and rule edits. Review the full preview first. Use **Pause Automatic Moves** to stop.

A rule name is just a label. If a rule is named “File images” but its extension list contains only **zip**, a PNG will stay in place. Enter **png** in Extensions to match PNGs. Subfolder names also have no effect on matching.

## Keyboard shortcuts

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

If the global shortcut is taken, press **⌘K** in Upkima or choose **Search Commands** from its menu bar icon. See the [login and shortcut verification matrix](docs/login-and-shortcuts.md) for tested systems and approval behavior.

## Make one folder self-cleaning

1. Select the folder. To review a busy folder in peace, pause its automatic moves first. Open **Templates** or press **⌘K** and search for **cleanup**. A new folder shows the six editable templates immediately.
2. Start with **Archive old files**. Choose **Age → Older than**, measure from **Last modified**, and enter a number of calendar days. Optionally enter extensions or a filename condition. Leave them blank to cover all eligible files. For an exception, create a **Protect** rule, for example **Protect marked files**, and place it above cleanup. New protection rules go first.
3. Pick **Move to folder** to archive into a child or a same-volume folder you select. Choose **Move to Trash** for the system Trash. Check the sample, save with automatic moves off, then press **⌘R** for the full list. **Unmatched** explains protections and exclusions. No settings change when you cancel.
4. Choose **Start Auto-Move → Auto-Move Existing & New Files** to keep the whole folder clean. This applies **every enabled rule** in that folder. Choosing **New Files Only** leaves the initial contents alone, including as they age. Pause to stop processing. Manual previews consider all eligible files in both modes.

![The six starter rules in a new folder, with File invoices at the bottom right.](docs/images/templates.png)

| Starter | Initial behavior |
| --- | --- |
| Archive old files | Archive files last modified more than 30 days ago |
| Keep the newest files | Keep the 20 most recently modified matches and archive older matches |
| Archive installers | File matching disk images and installers after 14 days |
| Archive screenshots | File supported image names beginning with Screenshot after 7 days |
| File invoices | Move PDFs containing invoice in their name to Invoices |
| Protect marked files | Stop later rules for names beginning with Keep- |

**Extract fields from the filename.** A case-sensitive pattern like `Invoice-{project}-{number}` matches the entire name before the extension. For `Invoice-Atlas-042.pdf`, use `{project}` as the subfolder and `{number}-{project}` as the filename template to preview `Atlas/042-Atlas.pdf`. Name up to eight fields with letters, digits and underscores, starting with an ASCII letter. Separate them with literal text. Missing, ambiguous or unsafe fields fail this rule. Check Preview for the captured values before applying.

**Choose where age starts.** Existing rules and new templates use the last modification date by default. For temporary intake folders, choose **Arrival in this folder**. An older document gets its full retention period when it arrives. Upkima uses the filesystem’s Date Added value, which survives same-folder renames and restarts on supported volumes. Missing arrival dates are held for review. For a screenshot or screen recording, choose the appropriate **Capture type** and measure from **Original capture time**. If the required date is unavailable or ambiguous, review the file manually. A running watch checks pending time thresholds on its one-minute reconciliation cycle and after wake. A file need not change again. New-arrival mode preserves pending age and rank candidates across a clean restart. Quitting stops background work. Use launch at login if desired.

## Review downloads and captures

Try these rules first in temporary test folders containing disposable copies. Save with automatic moves off and use **⌘R** to review the proposed actions.

- For intake files, use **Move to folder**, an age measured from folder arrival, and a destination such as `Archive`. Select **Create a dated batch inside this subfolder**. Upkima preserves filenames and puts successful transfers in a local-date batch such as `Archive/2026-12-31/`. A conflicting name blocks the move for review. Keep owner-specific rules above the intake rule.
- Use **Folder options → Archive Review…** to set how long files remain in their dated archive batches. For example, use 60 days in the intake rule followed by 30 days in archive. The second period starts at successful transfer. Preview checks the archive from its source folder. With automatic cleanup approved, Upkima checks tracked batches at startup, daily and after wake using the source watch. Only tracked, unchanged transfers qualify; existing or manually added batches require independent review. Saving the retention setting pauses the watch.
- For captures, create separate rules in the screenshot and screen recording folders. Match the appropriate **Capture type** and use **Move to Trash** after 30 days measured from **Original capture time**. Place that rule above **Rename in place**, with the same capture type and no age restriction. Captures enter Trash directly when due.
- Choose **Sequence** to run two to five actions in order. Use the arrows to reorder them. **Copy into** keeps the original and passes the copy to the next step. It requires local filesystem cloning support. **Move into** uses a subfolder of the current location. **Add prefix** renames the current file. Preview lists each path before anything changes. Sequences require export format 14.
- A conflict during Preview blocks the entire sequence. A failure during Apply stops that file and leaves completed steps in Activity. After interruption, check Activity before trying again. Upkima never repeats a completed action during recovery. Undo on any step reverses the remaining verified steps from last to first and stops on a conflict. Undo of a copy sends only the verified copy to macOS Trash and requires the original to be unchanged.
- **If the name is taken** applies to ordinary moves and renames. **Block** leaves a conflict visible in Matches. **Skip** lists the occupied target in Unmatched. **Use a unique name** adds a number before the extension, shortening a long stem if needed. The same choices apply to names reserved by other files in this preview. A new conflict during Apply always stops that file. Refresh Preview to approve a different target.
- **Sort into date folders** adds a year, year/month, or year/month/day beneath the chosen destination. Choose Modified, Created, Added to folder or Captured. Captured requires a verified native capture. The calendar uses your local time zone. Preview creates nothing. Missing dates, conflicts and unsafe folders block the move. These paths are separate from fixed daily archives and their retention settings.
- **Rename in place** keeps files in their current folder. For ordinary files, expand **Set the new name** to add a prefix or choose a template. The original extension is always kept. Existing targets, unchanged names, repeated prefixes and case-only changes are blocked. A watch leaves the renamed file alone until its enabled rules change or a different file takes its place. Use Activity to undo a rename.
- **Rename in place** with a native capture type uses the original capture time in the local clock, including seconds. Example names are `2026-12-31_134257_screenshot.png` and `2026-12-31_134257_screen-recording.mov`. Same-second captures receive `_02`, `_03` and subsequent collision suffixes. Extensions stay unchanged. A canonical name remains stable on later checks. Capture rules recognize the English macOS names beginning with “Screenshot” or “Screen Recording” and matching canonical names when their dates agree with local filesystem evidence. The capture name must agree with creation time within two seconds, and Date Added must be within five minutes of creation. This also holds old imports, unsupported name formats and captures whose timestamp cannot be verified after a timezone change for manual review.

Enable automatic moves after reviewing the rules and preview. Archive and capture cleanup require the same explicit Trash confirmation as other automated Trash rules. Activity provides Undo for eligible renames and moves.

**Keep the newest** accepts 1–10,000. The ranking uses modification time, breaking ties by filename. Each rule counts only files that reach it and meet its other filename, kind and size filters. The most recent N stay protected from all later rules. A date filter, if set, applies to the rest. For example, keep the newest 10 matching PDFs and move only the remainder older than 90 days. The count is per rule and folder. Protecting a file earlier removes it from that group.

**Trash is opt-in.** Automatic activation and changes to running rules that can send files to Trash require confirmation. Manual runs also ask before moving a selection containing Trash actions. Imported rules start disabled. The app asks macOS for the source volume’s Trash and uses the same exclusive, journaled move as Archive. It does not enumerate Trash, create a substitute, permanently delete files or empty Trash. Unavailable locations, conflicting names and volume changes block the action. Restore through Activity or **⌘Z** while the file remains unchanged and the original name is free. Finder’s Put Back command may be unavailable. If Trash is emptied by macOS, another app or the user, Undo cannot recover the file.

## Organize the sidebar

Click **New folder group** beside Folders or press **⌘K** and search for **New folder group**. Name the group and check the folders to include. The current folder starts checked if it’s ungrouped. Checking a folder in another group moves its sidebar entry. Click a group name to collapse or expand it. Its **…** menu lets you edit the name and membership, move the group up or down, or ungroup its folders.

Search for the group name with **⌘K** to access these actions by keyboard. Use Tab and Space to change checkboxes with macOS Keyboard Navigation enabled. Grouping is local to this Mac. It preserves folder paths, processing order and watch settings.

## Copy rules between folders

Select a folder and choose **… → Copy Rules to Folder…** or search for **Copy rules** with ⌘K. Use a rule’s **… → Copy to Folder…** to start with just that rule checked. Pick a destination, check its path and select the rules you want. Upkima appends independent, disabled copies in source order. Review each copy and choose any external destination again before enabling it.

## Rules and previews

- In Preview, choose **Why?** beside a matched, blocked or unmatched file. **⌘I** opens the first visible result’s explanation. See which checks passed, failed or lacked information, which rule won and what was skipped. The explanation uses the last preview. It leaves your selection and files untouched.
- Rules run from top to bottom. The first enabled match wins, even when blocked. Click a rule to edit it and use its menu to change priority. A rule needs at least one condition. All specified conditions must pass. List up to 32 comma-separated extensions without dots. Any one extension matches, ignoring case.
- Use **Add condition** (⇧⌘N for a filename) to add up to 32 more checks. Choose an attribute from its menu, change the comparison or value, and use the minus button to remove a row. For example, combine **Larger than 1 MiB** with **Smaller than 5 MiB**. Each row must pass. The live preview updates as you edit. Rules with extra rows use backup format 5.
- Choose **Add condition → Group** and set **All**, **Any** or **None**. Add comparisons inside the group. **Group as Any** (⇧⌘G) wraps the extra rows while keeping the original fields required. **Not** inverts one known result. Missing information stays unknown, including under **Not** or **None**. An unresolved rule stops evaluation for review. Groups require at least one child. Use at most four nested groups and 32 rows in total, counting groups. Grouping or negation uses backup format 6.
- Under **Add condition → Date**, compare creation, modification, folder arrival, verified capture or last-opened dates. **Before**, **on** and **after** use a whole local calendar day (YYYY-MM-DD). **Older than** and **within last** use calendar days back from the scan time. Choose **Current date or time** for a date or 24-hour clock check (HH:mm). Combine two time checks for a window. Watches recheck every minute, and moves recheck the current winning rule. A missing last-opened date stays unknown even under **Not**. These rules require backup format 7.
- Under **More conditions**, choose contains, starts with, ends with, is, is not or does not contain. The default is a case-insensitive comparison against the full filename. You can match case or ignore the last extension. Kind uses common filename extensions alone. Unknown extensions fail a specific kind check. Compare whole file sizes in bytes, KiB, MiB or GiB. Automatic age checks use calendar days in the current time zone.
- Choose a visible subfolder directly inside the source or use **Choose Folder** for a separate folder on the same volume. Sources cannot overlap. A destination cannot be a watched root or the app's data directory. The app checks directory identity and never falls back to copying and deleting on another volume.
- Optionally add a literal prefix or use a template such as **{year}-{month}-{name}**. Tokens include the original stem, kind and local modification date components. The final extension is preserved automatically. An explicit **.{extension}** is allowed only at the end. Captured text and unknown tokens are rejected. Names must be visible, single components of at most 255 UTF-8 bytes. No shell expansion, scripting, permanent deletion or overwriting.
- The editor previews up to six matches among the first 500 directory entries. A keep-newest rule requires ranking the whole folder, still displaying up to six matches. A disabled draft is shown as if enabled. Use **⌘R** for the entire folder. In Preview, select **Unmatched** to inspect why files were skipped. This list is read-only and stays out of the activity log. A sample can miss collisions. Preview creates no directories, changes no files and appends no activity. Automatic moves can continue once you close the editor. Pause to review without automation.

## Watching and recovery

Turn on **Settings → Folder rule alerts** to receive a short summary of completed and failed actions, stalled checks and disconnected drives. macOS asks for permission when you opt in. Events for one folder are grouped over four seconds. Alerts omit names, paths and document data. Click a summary to open Activity or review the affected watch. Denying permission leaves Activity available. This preference stays on this Mac.

Use **Review Watches** in the menu bar to see the latest check and pending count for each watch. Select a folder to review its status and Activity. A transfer marker keeps a download waiting. Settling means Upkima is waiting for writes to finish. A scan taking ten seconds shows **Slow scan**. After two minutes without a completed check, review a **Watch stalled** warning, check drive access and pause before restarting. Review missed files with Preview after a pause. Status updates reuse existing watch data. Optional diagnostics include aggregate scan durations and queue counts.

When you edit a rule, automatic moves for that folder wait at the next file boundary. Other folders keep working. Save checks waiting files against the saved rules. Cancel releases the hold under the previous rules, including any previously approved Trash rules.

**Sleep and access changes** · The quiet period for an arriving file counts awake time. When macOS reports a wake, Upkima rechecks active folders without resetting your new-files baseline. If a folder loses access, verify its permissions and restart its watch. Other folders continue independently. See the [lifecycle checks](docs/folder-lifecycle.md) for the recovery steps and tested environments.

**New files only** takes a baseline on first activation or after an intentional pause. Files already present stay in place. A clean quit while watching saves a one-use checkpoint of up to 10,000 file identities per folder. On next launch, new or replaced files can catch up. An in-place edit of a preexisting file does not count as an arrival. After a crash, Upkima can resume saved automatic jobs when the original file and folder still match. Use Preview for other files added while closed or after checkpoint overflow. A manual batch stops at the interrupted file. Check Activity and start a new Preview or Undo for the rest. **Existing & new** also evaluates the initial contents. The mode is saved per folder. Upgrading does not enable backlog processing on an existing watch.

**Waiting for Drive** means an approved external folder is offline. Reconnect the same drive at the same path. Upkima checks its volume ID and the original folder before resuming pending work. Other folders keep running. Choose **Pause Automatic Moves** to cancel automatic resumption. A different drive or replacement folder requires review and reselection with **⌘O**. Select older watches again to save the volume ID. Volumes without a stable ID require manual recovery.

When an automatic move encounters a temporary busy or interrupted operation, Upkima checks the same file and destination again after 1, 2 and 4 seconds. A successful move creates one Activity entry. A lasting failure is recorded for review. Conflicts, denied permissions and changed identities require review. Pausing the watch cancels retries.

Ordinary rules process direct files by default. Pause the watch, open **Folder options → Subfolder Depth** and choose one through five levels to include nested files. Preview shows relative paths. Each directory ranks its own files. A local output such as Filed is created beside the source file. Child scans skip packages, symlinks, hidden or inaccessible folders, other volumes, protected paths and output directories. A destination template reserves folders matching its fixed beginning and ending. A field-only destination can reserve every subfolder. Dated archive tracking stays at the selected root. Review before restarting Auto-Move.

Only visible regular files enter ordinary rules. Symlinks, system files, known placeholders, Finder busy copies and targets with common browser transfer sidecars are skipped. Dated archive review checks the recorded paths of successfully transferred files using the same source folder. The watcher listens to FSEvents, checks again every minute and waits for five seconds of unchanged metadata. An empty file or a write during that wait needs eight quiet seconds. Repeated writes extend the quiet period to 30 seconds after the latest change. A sidecar or busy marker keeps the file in place until cleared. Preview blocks pending transfers while the watch is running. Refresh after the wait. With Auto-Move off, Preview checks visible markers immediately. A writer paused longer than the quiet period can still look complete. For transfers with long pauses, use a temporary filename ending in .part until the final rename. If a folder disappears or is replaced, correct its location or permissions and use **⌘O** to reselect it, review the rules and restart.

The engine verifies file identity, dates and size, pins directory descriptors and requests an exclusive no-symlink rename. A conflict or unsupported operation leaves the source in place. The app journals intent before directory creation or a rename. After an interruption it checks identity at both locations without replaying the operation. An ambiguous result pauses that folder for review. A newly created subfolder may remain empty.

## Undo a move

Select the folder where the file started and click **Activity**. Find the file and click **Undo** beside it. To reverse the most recent group of moves, click **Undo Last Batch**. The app restores the original names and locations. Any empty folders it created stay in place.

**Why is Undo unavailable?** Upkima won’t replace another item or move a file that has changed, disappeared, been replaced or is busy. It also checks that the original folders are still the same. Resolve any conflict and retry from Activity. Restored files stay out of automatic processing across restarts and rule edits until moved manually or replaced. A manual preview can still refile them.

Activity and undo cover the latest **500 attempts across all folders**. Older entries rotate out, including early entries in a larger batch. A batch can succeed partially and only the retained, reversible entries are offered. The button shows how many are available. Check individual errors in Activity. Clearing activity removes undo history. Entries from the first app version, removed folders and moves without verified result metadata cannot be undone. Keep independent backups of important files.

## Protect application data and folders

Upkima protects application bundles, application settings and support locations, shared containers, credentials, source repositories and system-managed files during folder-rule preview, moves and Undo. Protected matches include a reason and stay in place.

Choose **Settings → Protected folders → Protect Folder…** to protect another directory and its contents. Existing rules respect this setting at the next check. Removing a protection requires confirmation. Review any existing automatic rules before changing that protection.

## Permissions and local storage

| Access | Purpose and control |
| --- | --- |
| Files & Folders | Separate choosers explain access to source and destination folders. macOS may ask for access to protected locations. If denied, use **Review File Access** in the folder menu or Settings. The app explains why before offering to open System Settings. Full Disk Access is never requested. |
| Login Keychain | First use creates a random 256-bit key in the local login Keychain. The app retrieves it to open saved records. Unlock the login Keychain and use **Try Again** after a denial. Missing or mismatched keys leave existing records intact. |
| Login Items | Optional. Turn on **Launch at login** in Settings to register the bundled app with macOS. If approval is required, the app explains the reason before opening Login Items. |
| Keyboard | A single Carbon hotkey registration handles the global shortcut. Local keyboard handling is scoped to the app window. No global keyboard monitor, Accessibility, Input Monitoring or screen recording access is needed. If registration fails, use the menu bar or ⌘K. |

The app is an unsandboxed local build. It limits file actions in code to selected directories. Folder rules use metadata by default. **Match local text** enables a separate condition. Choose **Allow text access** for that rule and folder, then save and start the watch. Only eligible local UTF-8 TXT, MD, CSV and TSV files up to 256 KiB are read in full, after the cheaper filters pass. A running watch and its full Preview can read those files. Editor samples and paused watches never read text. To revoke access, clear the approval and disable the rule, or remove the condition.

Missing approval, unsupported or unreadable text and cloud placeholders cannot satisfy even a negative match. Unavailable text stops later rules for that file. No PDF, OCR, indexing or network lookup is used. Upkima saves the search phrase with the rule. It never stores the file body or adds excerpts to diagnostics. Format 15 exports and copied rules omit the approval. Review and approve each imported text condition locally before enabling it.

**Invoice fields** can disclose document details in Finder, Activity and any service that syncs your folders. Approve only the fields you want to appear. The rule reads one labelled line for each chosen field. For example, a document with `Invoice date: 2026-04-15` and `Invoice number: INV-104` can use subfolder `{invoice_date}` and template `{invoice_number}-{name}` to file `April.txt` as `2026-04-15/INV-104-April.txt`. Imported rules require fresh local approval for both reading and naming. Only calendar-valid YYYY-MM-DD dates and identifiers of 1–64 ASCII letters, digits, underscores or hyphens with at least one digit and an alphanumeric first character are supported. Repeated or missing labels block the file. Check full Preview before applying. Exports with invoice fields require format 16.

FSEvents triggers a rescan within the configured depth. The app uses temporary name and metadata sets in memory. A clean quit stores encrypted identity digests for catch-up, without a plaintext directory listing. No analytics, telemetry, accounts, cloud sync, plug-ins, marketplaces, embedded scripts or hosted control service are included. A folder or export you place in an externally synced location remains subject to your existing sync software.

- **Database** — Back up all of `~/Library/Application Support/Folder Rules/` while the app is closed. Version 2.0 and later use `FolderRules.sqlite` as a version marker and keeps the active local SwiftData store under `FolderRules.sqlite.stores/`. The first launch imports the older database, verifies the result, and retains an encrypted safety copy until a later verified launch or Clear Activity. Earlier releases cannot open the converted store. AES-GCM protects settings, pending work, checkpoints, exclusions, app inventory and Activity. Record types, order and sizes are visible. History includes paths, rule, file metadata, trigger, batch, times and outcomes. Removing a folder clears its watcher state. Its history remains until rotation or **Clear Activity**. Separate exclusions retain restored identities and up to 500 failures to prevent repeated moves. Stale exclusions are pruned when watching starts.
- **Key** — generic password **Folder Rules database key**, service **local.FolderRules.storage**, account **database-key-v1**. The app uses the local login Keychain without enabling synchronization. The key is never written to the repository, configuration exports or diagnostics.
- **Diagnostics** — **Settings → Export Diagnostics** writes JSON with OS and app versions, counts and service statuses. It excludes paths, names, error text, file contents and secrets. Nothing is sent automatically.

## Backup and restore

1. Choose **Settings → Export Configuration**. Save the JSON outside watched folders. Format 12 and later include folder paths, ordered rules, folder groups, watch preferences, protected paths and the launch update-check preference. Subfolder depth requires format 13. Keep the backup private. The export excludes file contents, history, local identity stamps, permissions and credentials.
2. Choose **Restore Configuration** to review a replacement. Choose each original source and external destination on this Mac. Restore replaces the folder list and groups, retains local protections and adds imported protections. It clears pending automatic work. Every restored watch starts paused. Review the rules before restarting each watch. Launch update checks change only if you select that option. **Undo Configuration Restore** in Settings returns to the previous configuration with watches paused, until another configuration change or quit. It does not restore pending jobs. To add only selected rules, choose **Import Rules** in a destination folder. Copies start disabled with fresh IDs and need fresh destination approval. Both paths accept older JSON backups up to 8 MB.
3. To preserve history as well, quit and back up the entire application support directory with the original login Keychain using an encrypted Mac backup. Restore both together while the app is closed. A copied database alone cannot be opened without the original key. If the key is lost, preserve the old database separately before starting fresh and importing a JSON backup.

## App Cleaner

Open **App Cleaner** from the sidebar or menu bar. Search Applications by name, identifier or path, select the exact installation, and click **Review Selected**. Drop application bundles from Finder onto **Drop Zone** to review selected copies outside the normal application folders. Each dropped copy is checked individually.

- Click **Include Related Files…** and choose your current home Library. Other users’ and backup Libraries are excluded. Upkima checks metadata for exact identifiers and related copies. The review shows categories, paths, evidence, selection, and known or unknown sizes. Shared or uncertain data remains protected.
- Right-click a specific row for **Show in Finder** or **Protect Application**. Personal locks follow known bundle identifiers across versions. **Settings → App Cleaner** controls the starting view, protected-app visibility, and running-app protection. When running-app protection is off, **Quit & Review Again** requests a normal quit before reassessing the copy.
- Ordinary user-controlled applications and eligible App Store copies can move to Trash with their separately selected related files. Verified Homebrew removals require a separate review and confirmation. If the installation requires vendor instructions or ownership is unclear, the review explains the restriction. Upkima never invokes Homebrew zap, forced removal or automatic Trash emptying.
- The application is removed first. If its removal fails, associated files stay in place. Review the result of each selected item in Cleaner **Activity**. **Restore…** is available for verified reversible moves while the original location is free and identities still match. An interrupted operation can be checked again. If its result remains uncertain, **Close Without Further Cleanup** preserves that uncertainty in Activity.

App Cleaner keeps its review and selection when the window closes. It uses its own filters and the same local installed-app facts as App Updates. Ordinary folder rules continue independently during reviewed application operations.

### SmartDelete

SmartDelete starts off. In **Settings → App Cleaner**, choose **Choose Trash…** and approve an accessible macOS Trash directory, then enable SmartDelete. A separate approval is required for each monitored Trash location.

When a previously verified, manually installed application moves to approved Trash, Upkima waits for two consistent inventory observations and checks for related copies, active processes, managed installation claims and ongoing application operations. An exact removal can appear in **App Cleaner → Leftovers** and **Review Leftovers** in the menu bar. Managed, vendor-updated and uncertain removals stay outside automatic offers.

Choose **Review…** to inspect remaining files, then authorize your current Library. Review the preselected exclusively owned items before confirming a move to Trash. **Ignore** dismisses that removal event. Restoring or reinstalling the app withdraws its proposal. Background monitoring never moves support files or opens a detected application.

Monitoring continues while the window is closed. Disabling SmartDelete or quitting Upkima stops monitoring. New sessions establish a fresh baseline and do not create offers from historical Trash contents.

### Widgets & Plug-ins

Open **App Cleaner → Widgets & Plug-ins**. Search by component name, identifier or host, and filter Widgets or Plug-ins. Upkima lists embedded extensions from identified application hosts and only inspects standalone component directories you explicitly select in **Choose Locations…**. The list shows the exact path, format, host or location, and protection reason. Right-click a row to reveal that component in Finder.

Verified user-owned legacy Dashboard widgets and standalone preference panes can be reviewed for a reversible move to Trash. A preference pane requires an inactive settings host and verified standalone ownership. Embedded, system, shared, managed and other host-loaded or uncertain component formats—including audio and Quick Look plug-ins—remain protected. The reviewed move is for the exact component bundle. Related application preferences and data stay in place. Review results and safe restore actions appear in Cleaner Activity.

You can reopen **Choose Locations…** to remove an approval. The selected known locations persist locally. Folder rules also protect application component bundles and recognized component directories.

### Duplicates

Open **App Cleaner → Duplicates** to compare exact application copies. Groups show bundle identifier and corroborating identity evidence, version and build, installation source, running state, location and edition. Separate stable and preview editions and uncertain matches are review-only. A historical backup or development build is never treated as a verified installed copy merely because its version is newer.

**Add Folder…** approves a specific directory for local application-copy discovery. You can choose a narrow historical backup folder and remove its approval later. A changed or inaccessible directory needs reapproval; incomplete scans prevent duplicate removal. Additional discovery folders are part of the shared inventory and are excluded from continuous SmartDelete observation. Use **Estimate Size** for a lazy logical bundle-size measurement; unknown sizes and actual storage recovery can differ.

For a verified eligible duplicate, choose **Review Removal…**, explicitly select the exact installed copy to retain, then independently select the removal target and confirm. Recommendations use running state and verified installation evidence. Associated support files and preferences stay protected. The selected eligible duplicate bundle moves to Trash, with the retained copy rechecked before the move and the result recorded in Cleaner Activity.

### App Health

Open **App Cleaner → App Health** and select the application to inspect. Choose **Choose Library…** and **Approve Trash…** for separate session approval of relevant locations. Health checks the selected application's installation, known paths, targeted open files and relevant Activity. The approvals can be revoked at any time.

Typical bundle-identifier paths may be absent during normal use. Findings explain the evidence and uncertainty, including active files in Trash. Review the affected files before emptying Trash.

Eligible findings offer **Preview Recovery…**. Confirm the exact original location, save your work and close the affected application and helpers, or use **Quit & Review Again…** when offered. Upkima rechecks ownership, access, open files and the vacant destination before restoring a complete support directory or exact preferences file. Conflicting existing files and ambiguous ownership remain protected. Health recovery results appear in Cleaner Activity.

### Existing application archives

If you created a verified application archive with Upkima 2.7.0, **App Cleaner → Archives** provides access to the saved archive and manifest. The section appears when an existing archive or interrupted archive operation is recorded. Choose **Verify**, **Preview Restore…**, **Show in Finder**, or **Remove…** to review the exact existing archive. The archive is preserved until you independently confirm its removal to Trash.

Restoration checks integrity, current ownership, permissions, and whether the original application path is vacant. Eligible user-controlled copies can be restored without overwriting an existing destination. Managed or ambiguous installations receive guidance to use their supported installer. Upkima retains recorded archive-root protection and previous archive Activity; interrupted operations can be reviewed through their exact recorded paths.

## App Updates

Open **App Updates** above Settings or from the menu bar. **All Apps** lists the apps in Applications and your personal Applications folder. **Updates** shows verified offers and any action needed. Use the available shortcut to check apps managed by the App Store or a vendor.

The sidebar count includes updates that need review. **Update Selected** counts only the selected apps Homebrew can update. Eligible major releases are selected and labeled. Updates that need an administrator, a licensing decision or additional package changes appear for review.

Click **Update Selected** to install the reviewed versions. If selected apps are open, approve which ones may quit and reopen. You can also skip them and use **Quit & Update** later. If an app stays open or the offered version changes, review its row for the next action.

Checks run daily while Upkima is in the menu bar. Change the interval or enable notifications under **Settings → App Updates**. Use **Check Now** from the App Updates screen. After a missed check, Upkima catches up when the Mac wakes or the app opens. Failed checks keep the last result visible with a warning.

The check downloads Homebrew's public cask catalog and matches it to local app versions on your Mac. The catalog request includes no app inventory, paths or installed versions. Upkima stores the check schedule and results in its encrypted local database.

## Update checks

To update Upkima itself, open **Settings** and click **Check Now**. For reminders, turn on **Check for Upkima updates at launch**. It’s off by default. Turning it on checks immediately and each time the app opens.

[Back up before updating](DISTRIBUTION.md#before-you-update), especially when moving from 1.x to 2.0.0.

**When a new version is available**

- **Homebrew, version 2.1.2 or later** — Click **Update & Restart**. Upkima saves your place, quits while Homebrew installs the update and reopens. Automatic moves pause while it’s closed. [Upgrade from an earlier version](DISTRIBUTION.md#upgrade-from-211-or-earlier).
- **Disk image** — Click **View release**, then [replace the app in Finder](DISTRIBUTION.md#drag-and-drop-dmg).

If you expected a button and see only **View release**, make sure you opened the copy Homebrew installed. [Troubleshoot Homebrew updates](DISTRIBUTION.md#update-with-homebrew). If your Mac blocks the updated app, [review the warning](#if-your-mac-blocks-upkima).

Starting with version 1.2.1, the app compares its version to the [latest Upkima release](https://github.com/Hollowvyn/Upkima/releases/latest). It sends an HTTPS request to [GitHub’s release API](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) using an ephemeral session. GitHub receives normal network request metadata. The app sends no credentials or folder data. Release tags use three numeric parts with an optional leading `v`. Source builds use the same channel. Development executables without version metadata show the latest release only.

## Uninstall

If installed via Homebrew, use the [cask removal commands](DISTRIBUTION.md#remove-the-homebrew-installation) for the app bundle and tap after completing step 1.

1. Undo any moves you want to reverse before clearing data. Export any configuration you want to keep. Pause watchers, turn off **Launch at login** and quit from the menu bar. If needed, remove Upkima from **System Settings → General → Login Items & Extensions** and revoke its entries under **Privacy & Security → Files & Folders**.
2. Move **Upkima.app** and any copies to Trash. Remove the source checkout if unwanted, including its generated **.build** and **.swiftpm** directories. Keep or remove any separately saved JSON files yourself.
3. Remove **~/Library/Application Support/Folder Rules/**, including SQLite sidecars. If present, remove **~/Library/Preferences/local.FolderRules.app.plist**, **~/Library/Caches/local.FolderRules.app/** and **~/Library/Saved Application State/local.FolderRules.app.savedState/**.
4. In Keychain Access, find **Folder Rules database key** in the login keychain. Verify service **local.FolderRules.storage** and account **database-key-v1** before deleting it. Deleting this key makes remaining encrypted backups unreadable without a separately backed-up key.
5. The updater is inside the app and goes away with it. There’s no separate background service to remove. Previously moved files and created subfolders stay in place. Items already sent to Trash stay there until restored or emptied. Review them in Finder before deleting anything.
