# Folder Rules 1.2 compared with Hazel 6

Use **Folder Rules** for the files immediately inside a selected folder. It can file new downloads, keep the newest matching files, archive older ones or move them to macOS Trash. Keep a separate workflow for anything that needs to read documents, descend into a folder tree, apply Finder tags or run a sequence of actions.

## A cleanup rule you can try

In a paused folder, add **Protect marked files** first. Then choose **Archive old files**, enter `pdf` in Extensions, set **Keep the newest** to 20 and leave **Older than** at 30 days. Choose **Move to folder** or **Move to Trash**. Save, then press **⌘R** for the full preview.

For example, with 26 matching PDFs including two marked `Keep-`, the two protected files are excluded first. The rule leaves the newest 20 of the remaining 24 in place. Of the four candidates, only those past the modification threshold will move. A freshly downloaded PDF can already be old enough if its modification date was preserved.

Choose **Auto-Move Existing & New Files** only after reviewing every enabled rule in this folder. **New Files Only** leaves the initial files alone even as they age. See the [setup and recovery guide](GUIDE.md#make-one-folder-self-cleaning).

## Feature comparison

The links in the Hazel column go to Noodlesoft's documentation. The Folder Rules column describes the shipped build. Linked issues track gaps.

| Workflow | Folder Rules 1.2 | Hazel 6 |
| --- | --- | --- |
| Watch folders | Pause per folder, start with new arrivals or include existing files. Watch visible regular files one level deep. [Recursive processing](https://github.com/tobiolutimehin/FolderRules/issues/30) is open. | Watches chosen folders and can descend into subfolders using a [folder contents action](https://www.noodlesoft.com/manual/hazel/attributes-actions/action-reference/). |
| Choose files | Combine extensions, filename comparisons, kind inferred from extension, size and modification age. All specified tests must pass. | [Attributes](https://www.noodlesoft.com/manual/hazel/attributes-actions/attribute-reference/) also include tags, where a download came from, text patterns and custom values. |
| Age and retention | Checks modification age about once a minute while running. Keep the newest 1–10,000 matching files by modification date. | Can use [date added, created, modified, last opened, last matched and current time](https://www.noodlesoft.com/manual/hazel/attributes-actions/attribute-reference/). Date added is useful for time spent in a particular folder. |
| Exceptions and priority | Protect stops later rules for that file. Otherwise the first enabled match wins. | [Ignore and Continue matching rules](https://www.noodlesoft.com/manual/hazel/attributes-actions/action-reference/) give separate controls over stopping and continuing. |
| Preview | Six editable starters, sample matches while editing, full preview with destinations, conflicts, exclusions and checkboxes. | [Live preview](https://www.noodlesoft.com/manual/hazel/work-with-folders-rules/create-edit-rules/preview-a-rule/) inspects individual conditions for one item. [Rule Status](https://www.noodlesoft.com/manual/hazel/work-with-folders-rules/manage-rules/show-rule-status/) shows matches across the folder. |
| Move and rename | Move to a child folder or a selected same-volume destination. Optionally change the name using a prefix or tokens during that move. Existing names block the move. | [Actions](https://www.noodlesoft.com/manual/hazel/attributes-actions/action-reference/) include copying, standalone renaming, generated subfolders, duplicate checks, conflict policies and multiple actions in order. |
| Archive | Moves the original file into a folder such as Archive. Leaves its format unchanged. | [Archive and Unarchive](https://www.noodlesoft.com/manual/hazel/attributes-actions/action-reference/) can compress or extract files. Use a Move action for plain filing. |
| Trash | Confirm automatic Trash rules explicitly. No emptying Trash, permanent deletion or application removal. | [Trash management and App Sweep](https://www.noodlesoft.com/) can manage already trashed items by age or total size and find leftover application files. |
| Undo | Activity or ⌘Z restores unchanged moved files individually or by batch if the original path is free. The log holds 500 attempts in total. Emptying Trash ends recovery for affected items. | [Revert](https://www.noodlesoft.com/manual/hazel/work-with-folders-rules/manage-rules/revert-a-file/) through Finder or the menu bar covers moves, renames, tags, comments and other supported changes. Some actions cannot be reversed. |
| Documents | No file contents are read for matching. Invoice and screenshot starters use filenames and extensions. | [Text recognition and protected PDFs](https://www.noodlesoft.com/manual/hazel/whats-new-in-hazel/) support rules based on document contents. |
| Mac integration | Menu bar, searchable command window, global shortcut, launch at login, Keychain and local diagnostics. | [Mac integrations](https://www.noodlesoft.com/) include Spotlight, tags, notifications, Shortcuts, Automator and media imports. |
| Portability | Export local JSON. Import selected rules disabled and review their folder access. No sync or Hazel rule-file import. | [Export](https://www.noodlesoft.com/manual/hazel/work-with-folders-rules/manage-rules/export-rules/) and [synchronize](https://www.noodlesoft.com/manual/hazel/work-with-folders-rules/manage-rules/sync-rules/) rule sets via a shared file. |

## Operating limits

Folder Rules is a personal, ad-hoc signed build. The tests exercise local moves, recovery, the keyboard workflow and a 10,000-entry folder. They do not establish equivalent reliability across OS versions, file providers or removable drives. There is no commercial support agreement. Optional update checks announce new releases on GitHub. [Homebrew installations](DISTRIBUTION.md#update-with-homebrew) support **Update & Restart** in Settings from version 1.3.0 onward.

The [issue tracker](https://github.com/tobiolutimehin/FolderRules/issues) shows remaining work and completed issues. Examples include [nested conditions](https://github.com/tobiolutimehin/FolderRules/issues/12), [date options](https://github.com/tobiolutimehin/FolderRules/issues/15), [ordered actions](https://github.com/tobiolutimehin/FolderRules/issues/27) and [Finder integration](https://github.com/tobiolutimehin/FolderRules/issues/35). Cloud accounts, cross-device sync, arbitrary scripts and an extension marketplace are deliberately outside this project.
