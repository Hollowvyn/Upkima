<h1 align="center">
  <img src="docs/images/folder-rules.png" alt="" width="88"><br>
  Folder Rules
</h1>

<p align="center">
  Automatically sort invoices, screenshots and installers into folders on your Mac.<br>
  Preview where each file will go and undo recent moves.
</p>

<p align="center">
  <a href="https://github.com/tobiolutimehin/FolderRules/releases/download/v1.2.1/FolderRules-1.2.1-arm64.dmg"><img src="docs/images/download.svg" alt="Download Folder Rules for Mac" width="226"></a><br>
  1.2.1 · 2.1 MB · Apple silicon · macOS 14+
</p>

> **Your Mac may block this download.** Apple hasn’t notarized this version. [What to do if you see a warning](#if-your-mac-blocks-folder-rules)

## Installation

Check **Apple menu → About This Mac**. You’ll need an [Apple chip](https://support.apple.com/en-us/116943) (such as Apple M1) and **macOS 14 or later**. Intel Macs can’t run this download.

1. [Download Folder Rules](https://github.com/tobiolutimehin/FolderRules/releases/download/v1.2.1/FolderRules-1.2.1-arm64.dmg). In **Downloads**, double-click `FolderRules-1.2.1-arm64.dmg`.
2. In the window that opens, drag **Folder Rules** onto **Applications**.
3. In Finder, open **Applications** and double-click **Folder Rules**.

Closing the window leaves the app running. To reopen it or quit, click the folder with a gear in the menu bar at the top of your screen.

### If your Mac blocks Folder Rules

If macOS can’t verify Folder Rules, [check what the warning means](https://support.apple.com/en-us/102445). **Don’t open the app** if you’re unsure or if your Mac says it’s damaged or harmful.

If you trust the source and are sure the app hasn’t been altered, go to **System Settings → Privacy & Security** after trying to open it. Look for **Open Anyway** next to Folder Rules.

## Try it with one PDF

1. Make a folder called **Practice** on your Desktop. Put a **copy** of any PDF inside. Rename the copy **Invoice**, keeping the `.pdf` extension.
2. In Folder Rules, click **Choose Folder…**, select **Practice** and click **Add Folder**.
3. Click **File invoices**. Leave **After saving** set to **Keep auto-move off** and click **Save Rule**.
4. Click **Preview Matches**. You’ll see that **Invoice.pdf** will go into a new **Invoices** folder inside **Practice**. Nothing has moved yet.
5. Click **Move 1 Selected**. **Activity** opens. Click **Undo** beside the file to put it back.

## Organize your Downloads

Click **+** next to **Folders** and add **Downloads**. If macOS asks for access, Folder Rules needs it to find and move matching files. Choose **File invoices** or try **Archive screenshots** for screenshots over a week old. Click **Save Rule**, then **Preview Matches**.

Uncheck anything you want to leave in place. Click the green **Move** button to move just the checked files. In this example, `Studio Invoice.pdf` stays in Downloads.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/preview-dark.png">
  <img src="docs/images/preview.png" alt="Preview of Downloads with three moves selected. Studio Invoice.pdf is unchecked and will stay in Downloads.">
</picture>

To sort future downloads automatically, choose **Start Auto-Move → Auto-Move New Files Only**. This leaves existing files alone. You can stop at any time with **Auto · New Files → Pause Automatic Moves**.

Folder Rules works offline without an account. It checks file names, sizes and dates without reading the contents of your documents. [More about privacy and permissions](GUIDE.md#permissions-and-local-storage)

## Help and updates

- [Using Folder Rules](GUIDE.md) · [Undo a move](GUIDE.md#undo-a-move) · [Back up your rules](GUIDE.md#backup-and-restore) · [Uninstall](GUIDE.md#uninstall)
- [Update the app](DISTRIBUTION.md#before-you-update) · [Verify the download](DISTRIBUTION.md#verify-the-download) · [Homebrew](DISTRIBUTION.md#homebrew) · [Build from source](DISTRIBUTION.md#build-from-source)
- [Compare with Hazel 6](HAZEL-6.md) · [Report a problem](https://github.com/tobiolutimehin/FolderRules/issues) · [Release notes](https://github.com/tobiolutimehin/FolderRules/releases/latest)

Folder Rules is distributed under [GPL-3.0-or-later](LICENSE). Earlier releases retain their own source and attribution notices in the [tagged versions](https://github.com/tobiolutimehin/FolderRules/tags).
