# Install and update Folder Rules

Use [Homebrew](#homebrew) for installation and updates, or [install with Finder](GUIDE.md#install-without-homebrew). Both methods provide the same Apple silicon app for macOS 14 or later. Use one method per Mac.

**First launch.** Version 1.2.1 is ad-hoc signed and lacks Apple notarization. Gatekeeper rejected both the Homebrew installation and the app from the public disk image during testing. See [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445). Developers can also [build from source](#build-from-source).

## Homebrew

Folder Rules has its own [Homebrew tap](https://docs.brew.sh/Taps) in this public repository. You don’t need a GitHub account. If you already have a copy in Applications, [check how to switch](#switch-to-homebrew) first.

```sh
brew tap tobiolutimehin/folderrules https://github.com/tobiolutimehin/FolderRules.git
brew install --cask tobiolutimehin/folderrules/folder-rules
```

Open **Folder Rules** from Applications. The explicit URL points Homebrew at the existing `FolderRules` repository. The full cask name [limits trust to this cask](https://docs.brew.sh/Tap-Trust). The [cask](Casks/folder-rules.rb) checks the SHA-256 of the DMG in the tap’s `Releases/` directory before installing it.

### Switch to Homebrew

If Homebrew already manages your copy, [use the upgrade commands](#update-with-homebrew).

1. For a manual copy, [back up your rules and history](GUIDE.md#backup-and-restore). If **Launch at login** is on, turn it off in the old app.
2. Choose **Quit Folder Rules** from the menu bar. Move the old `Folder Rules.app` out of Applications. Leave the Application Support folder and Keychain item in place.
3. Follow the [Homebrew installation steps](#homebrew). Open Folder Rules from Applications, check your rules and re-enable **Launch at login** if needed.

## Before you update

1. Choose **Settings → Export Configuration**. To keep your history as well, follow the [backup instructions](GUIDE.md#backup-and-restore).
2. Click the folder with a gear in the menu bar and choose **Quit Folder Rules**. Closing the window leaves the app running.
3. Update using the same method you used to install. Run only one copy at a time. Version 1.2 upgrades the local database on first launch. Keep using the newer version with that database.

[Update checks](GUIDE.md#update-checks) are optional. They tell you about releases and leave installation to you.

## Update with Homebrew

After [backing up and quitting the app](#before-you-update), run these commands and reopen Folder Rules from Applications.

```sh
brew update
brew upgrade --cask tobiolutimehin/folderrules/folder-rules
```

`brew update` refreshes Homebrew and its taps. The second command upgrades Folder Rules.

To check for an available update after refreshing the tap, run `brew outdated --cask tobiolutimehin/folderrules/folder-rules`. To check the installed version, run `brew list --cask --versions folder-rules`.

### Does Homebrew install updates automatically?

By default, Homebrew refreshes package information during certain commands. [Unattended upgrades need a separate schedule](https://docs.brew.sh/Homebrew-Fleet-Management#schedule-updates-and-staged-rollouts). Folder Rules doesn’t set one up. If you automate upgrades, wait until the app has quit so you don’t interrupt file moves. macOS may still prompt when you open an updated build.

## Remove the Homebrew installation

To remove the Homebrew app and this tap, quit first, then run the following. Configuration and history remain available. The [uninstall guide](GUIDE.md#uninstall) covers deleting them.

```sh
brew uninstall --cask tobiolutimehin/folderrules/folder-rules
brew untap tobiolutimehin/folderrules
```

## Drag-and-drop DMG

On the [latest release page](https://github.com/tobiolutimehin/FolderRules/releases/latest), download the file ending in `.dmg`. Open it, drag **Folder Rules** to **Applications** and eject the disk image. To update a manual installation, replace the previous app when Finder asks. Open the copy in Applications. If you installed with Homebrew, use the [Homebrew upgrade instructions](#update-with-homebrew).

### Verify the download

To check the DMG before opening it, download the matching `.dmg.sha256` file from the same release. In Terminal, go to the folder containing both files. For version 1.2.1, run

```sh
shasum -a 256 -c FolderRules-1.2.1-arm64.dmg.sha256
```

Look for **OK**. If the check fails, discard the download. A match confirms that the file agrees with the published checksum. It cannot establish developer identity or Apple notarization.

## Build from source

With Xcode 16 or later, Swift 6 and a selected macOS SDK, open Terminal in a trusted checkout of this repository and run one command.

```sh
./run.sh
```

The script creates **Folder Rules.app** in the repository, signs it locally, verifies it and opens it. Once you have the source and toolchain, the build needs no downloads, account, API key or environment file.

Double-click the app on subsequent launches. Keep it in a stable location when using launch at login. Quit before rebuilding a changed binary. A rebuild can cause macOS to ask again for Keychain or folder access. Use a local checkout outside a synced directory if you want to keep the source and builds off your file provider.

To update a source build, quit the app and run `./run.sh` in the updated checkout. To package without launching, use `./run.sh --dmg` or `./run.sh --package` for a ZIP. Both write to `.build/`. See [Build and publish](#build-and-publish) for publishing a new Homebrew version.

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

After publishing, download the public DMG and verify it against the staged copy. Update the direct download links, release details and signing guidance in the [README](README.md#installation) and [user guide](GUIDE.md#installation). Update the checksum example here. The links target a specific release because the asset name includes the version.

For an identified-developer release, arrange a Developer ID Application certificate and Apple notarization credentials. Follow Apple's [packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) workflows. Sign the hardened app and disk image, notarize and staple the final image, and then generate checksums and the cask from those final bytes. The current scripts produce personal ad-hoc builds only.
