# Install and update Folder Rules

For a first installation, follow the [Mac download instructions](README.md#installation). The [Homebrew cask](Casks/folder-rules.rb) and the [release](https://github.com/tobiolutimehin/FolderRules/releases/latest) provide the same Apple silicon app for macOS 14 or later.

## Before you update

1. Choose **Settings → Export Configuration**. To keep your history as well, follow the [backup instructions](GUIDE.md#backup-and-restore).
2. Click the folder with a gear in the menu bar and choose **Quit Folder Rules**. Closing the window leaves the app running.
3. Update using the same method you used to install. Run only one copy at a time. Version 1.2 upgrades the local database on first launch. Keep using the newer version with that database.

[Update checks](GUIDE.md#update-checks) are optional. They tell you about releases and leave installation to you.

## Drag-and-drop DMG

On the [latest release page](https://github.com/tobiolutimehin/FolderRules/releases/latest), download the file ending in `.dmg`. Open it, drag **Folder Rules** to **Applications** and eject the disk image. To update a manual installation, replace the previous app when Finder asks. Open the copy in Applications. If you installed with Homebrew, use the [Homebrew upgrade instructions](#homebrew).

**First launch.** Version 1.2.1 is ad-hoc signed and lacks Apple notarization. Gatekeeper rejected the app from the public disk image during testing. The same limitation applies to Homebrew. See [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445). Developers can also [build from source](#build-from-source).

### Verify the download

To check the DMG before opening it, download the matching `.dmg.sha256` file from the same release. In Terminal, go to the folder containing both files. For version 1.2.1, run

```sh
shasum -a 256 -c FolderRules-1.2.1-arm64.dmg.sha256
```

Look for **OK**. If the check fails, discard the download. A match confirms that the file agrees with the published checksum. It cannot establish developer identity or Apple notarization.

## Homebrew

No GitHub login is required. This custom [tap](https://docs.brew.sh/Taps) uses the existing source repository, so specify both the tap name and Git URL. The tap’s Git clone provides the checked-in DMG. The cask checks its SHA-256 before installing. There is no access token in the cask or app. The fully qualified name limits trust to this cask on current Homebrew.

If a standalone copy already occupies `/Applications/Folder Rules.app`, quit it and move that app bundle aside first. Leave the application support directory and Keychain item in place.

```sh
brew tap tobiolutimehin/folderrules https://github.com/tobiolutimehin/FolderRules.git
brew install --cask tobiolutimehin/folderrules/folder-rules
```

To see available updates, refresh the taps and check this cask.

```sh
brew update
brew outdated --cask tobiolutimehin/folderrules/folder-rules
```

Quit Folder Rules, then upgrade and reopen the app in Applications.

```sh
brew upgrade --cask tobiolutimehin/folderrules/folder-rules
brew list --cask --versions folder-rules
```

Homebrew installs a new version when you run the upgrade command. There is no background upgrade job. The optional in-app check looks for Folder Rules releases on GitHub and leaves installation to you. If login launch was enabled for a different copy, turn it off there and re-enable it with the installed copy.

To remove the Homebrew app and this tap, quit first, then run the following. Configuration and history remain available. The [uninstall guide](GUIDE.md#uninstall) covers deleting them.

```sh
brew uninstall --cask tobiolutimehin/folderrules/folder-rules
brew untap tobiolutimehin/folderrules
```

## Build from source

With Xcode 16 or later, Swift 6 and a selected macOS SDK, open Terminal in a trusted checkout of this repository and run one command.

```sh
./run.sh
```

The script creates **Folder Rules.app** in the repository, signs it locally, verifies it and opens it. Once you have the source and toolchain, the build needs no downloads, account, API key or environment file.

Double-click the app on subsequent launches. Keep it in a stable location when using launch at login. Quit before rebuilding a changed binary. A rebuild can cause macOS to ask again for Keychain or folder access. Use a local checkout outside a synced directory if you want to keep the source and builds off your file provider.

To update a source build, quit the app and run `./run.sh` in the updated checkout. To package without launching, use `./run.sh --dmg` or `./run.sh --package` for a ZIP. Both write to `.build/`. See [Build and publish](#build-and-publish) for publishing a new Homebrew version.

## Architecture and tests

| Component | Responsibility |
| --- | --- |
| Sources/RuleCore/Engine.swift | Shared first-match planner, immutable previews and metadata checks |
| Conditions.swift, RenameTemplate.swift, RuleSample.swift | Filename and metadata matching, safe substitutions and cancellable editor samples |
| UndoSafety.swift | Verified move receipts, exclusive moves, reversal and interruption recovery |
| FileWatcher.swift, Watcher.swift, FileFingerprint.swift, WatchBaseline.swift, TimeEvaluation.swift | Native FSEvents, settling, time-based reevaluation, ranking and catch-up |
| Store.swift, StoreSQLite.swift, StoreKey.swift | Checked system SQLite calls, transactional journal and history, CryptoKit record encryption and Security framework Keychain access |
| Backup.swift, Models.swift, RuleCatalog.swift, TrashLocation.swift | Portable JSON, rule definitions, editable starters and macOS Trash resolution |
| Sources/FolderRules | SwiftUI workspace and single settings screen, AppKit menu bar, command window and file panels, ServiceManagement login control and optional release check |
| Workspace.swift | Main-actor ownership of the store and UI, serialized work, off-main planning and file operations |
| Packaging | App metadata, original icon and its SwiftUI source |

Run from the repository root.

```sh
swift test
./test-ui.sh
```

The first command runs Swift Testing and XCTest, including real FSEvents, filesystem moves and SQLite reopen checks. The UI command builds a debug executable and briefly focuses a real window on an unlocked Mac. It sends AppKit events to its own window, verifies editor dismissal, command search, preview, selected move, persisted log, settings, text versus file undo, both auto-move modes, a separate destination, template renaming, batch undo and pause. The debug-only harness uses throwaway folders, a separate test database and a process-local key. It skips the real global shortcut, login registration and the network. Keep the test window focused. No account or permissions setup is required. For a real-window check while a 10,000-entry folder is watched, run **TEST_LARGE_FOLDER=1 ./test-ui.sh**. The core benchmark also creates 10,000 temporary entries, reports timing and peak process memory, verifies 512 moves and 12 blocked conflicts, and cleans up its fixtures.

Trash tests use a temporary stand-in by default. To also exercise the actual macOS Trash, run **TEST_SYSTEM_TRASH=1 swift test --filter CleanupSafetyTests.macOSTrashRoundTrip**. It creates one uniquely named disposable file, moves it to Trash and invokes the normal Undo path. It never lists or clears Trash.

## Build and publish

`./run.sh --dmg` creates a native-architecture DMG and matching checksum in `.build/`. It validates the image, mounts it read-only, verifies the signature, compares the binary and property list, checks the Applications link, then ejects the image. This does not launch the app or change the active watcher.

For the next release, build on Apple silicon and increment **both** version values in [Info.plist](Packaging/Info.plist). Commit the intended application changes before staging. Then run

```sh
swift test
./test-ui.sh
./run.sh --stage-release
version="$(plutil -extract CFBundleShortVersionString raw Packaging/Info.plist)"
image="FolderRules-$version-arm64.dmg"
(cd Releases && shasum -a 256 -c "$image.sha256")
git add -- Packaging/Info.plist Casks/folder-rules.rb "Releases/$image" "Releases/$image.sha256"
git diff --cached --stat
```

Staging builds the DMG once, pins that exact file in the cask and refuses to replace an existing version. Keep the previous installer in its original release tag. Once that copy is verified, the current branch only needs the installer and checksum referenced by its cask. Disk image metadata can change between builds. Publish the staged pair from **Releases/** so direct downloads match Homebrew.

After reviewing the staged diff and confirming that all staged files are safe to publish publicly, publish from the default branch. Pushing the cask to main makes the version available to Homebrew. Creating the [GitHub release](https://cli.github.com/manual/gh_release_create) also makes the files downloadable through the Releases page.

```sh
git commit -m "Package Folder Rules $version"
git tag -a "v$version" -m "Folder Rules $version"
git push --atomic origin main "refs/tags/v$version"
gh release create "v$version" --verify-tag --title "Folder Rules $version" --generate-notes \
  "Releases/$image" "Releases/$image.sha256"
```

After publishing, download the public DMG and verify it against the staged copy. Update the direct download URL, version, filename, size, system requirements and signing guidance in [README.md](README.md). Update the checksum example here. The button links to a specific release because the asset name includes the version.

For an identified-developer release, arrange a Developer ID Application certificate and Apple notarization credentials. Follow Apple's [packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) workflows. Sign the hardened app and disk image, notarize and staple the final image, and then generate checksums and the cask from those final bytes. The current scripts produce personal ad-hoc builds only.
