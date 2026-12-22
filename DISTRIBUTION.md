# Install and update Upkima

Use [Homebrew](#homebrew) for installation and updates, or [install with Finder](GUIDE.md#install-without-homebrew). Both methods provide the same Apple silicon app for macOS 14 or later. Use one method per Mac.

**First launch.** Version 2.1.1 is ad-hoc signed and lacks Apple notarization. macOS may block the first launch or prompt after an update. See [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445). Developers can also [build from source](#build-from-source).

## Homebrew

Upkima has its own [Homebrew tap](https://docs.brew.sh/Taps) in this public repository. You don’t need a GitHub account. If you already have a copy in Applications, [check how to switch](#switch-to-homebrew) first.

```sh
brew tap hollowvyn/upkima https://github.com/Hollowvyn/Upkima.git
brew install --cask hollowvyn/upkima/folder-rules
```

Open **Folder Rules.app** in Applications. Its window and menu bar show **Upkima**. New installations use the Hollowvyn tap and the existing cask token. The full cask name [limits trust to this cask](https://docs.brew.sh/Tap-Trust). The [cask](Casks/folder-rules.rb) checks the SHA-256 of the DMG in the tap’s `Releases/` directory before installing it.

### Switch to Homebrew

If Homebrew already manages your copy, [back up first](#before-you-update) and [update it in place](#update-with-homebrew).

1. If **Launch at login** is on, turn it off in the old app. Follow the [backup and quit steps](#before-you-update).
2. Move the old `Folder Rules.app` out of Applications. Leave the Application Support folder and Keychain item in place.
3. Follow the [Homebrew installation steps](#homebrew). Open Upkima from Applications, check your rules and re-enable **Launch at login** if needed.

## Before you update

1. Choose **Settings → Export Configuration**. Save the export outside watched folders.
2. In the menu bar, click the folder with a gear and choose **Quit Upkima**. Closing the window leaves the app running. Follow the [backup instructions](GUIDE.md#backup-and-restore) to preserve the entire Application Support folder and the matching login Keychain.
3. Update using the same method you used to install. Run only one copy at a time.

### Upgrading to Upkima

Upkima 2.1.0 was the first release under the new name. Existing Homebrew installs can use **Update & Restart** or [switch to the Hollowvyn tap](#switch-to-the-hollowvyn-tap). Both methods keep the original bundle identifier, app and helper filenames, Application Support directory and Keychain item so the old updater can reopen the app and Upkima can read existing rules and history.

For a manual install, quit the app and replace `Folder Rules.app` in Applications.

If you are upgrading from 1.x, the first launch migrates the 1.x database to encrypted SwiftData. To return to 1.x, quit Upkima and restore the pre-upgrade Application Support backup with its original Keychain key before opening the earlier app. A JSON export restores rules through import. Use the full backup to recover Activity and watch state.

[Update checks](GUIDE.md#update-checks) are optional. They tell you about releases and leave installation to you.

### Switch to the Hollowvyn tap

If Homebrew installed Upkima from the previous tap, follow the [backup and quit steps](#before-you-update), then run:

```sh
brew tap hollowvyn/upkima https://github.com/Hollowvyn/Upkima.git
brew reinstall --cask hollowvyn/upkima/folder-rules
```

The reinstall replaces the app bundle and records the Hollowvyn tap. Reopen Upkima from Applications and check your rules and Activity.

## Update with Homebrew

From version 1.3.0 onward, open **Settings → Check Now**. When a new release is available, click **Update & Restart**. Leave the app open while it checks Homebrew. It will quit and reopen for you.

Upkima first refreshes Homebrew and its taps. It checks that Homebrew manages this copy and offers the same version shown in Settings. If the check fails, the app stays open. It won’t interrupt a file move. A bundled helper waits for Upkima to quit, upgrades this cask, checks the installed version and asks macOS to reopen the app. If the upgrade fails and the previous copy is intact, the helper offers an explanation and reopens it.

If the button is missing, open the copy Homebrew installed. A manual copy, a missing tap or a nonstandard Homebrew location can prevent detection. If the release is still reaching the tap, try again later. If macOS blocks the restart, [review the warning](GUIDE.md#if-your-mac-blocks-upkima).

### Upgrading from 1.2.1 or earlier

Versions 1.2.1 and earlier need one Terminal upgrade to get **Update & Restart**. If you installed from the previous tap, follow the [steps to switch to Hollowvyn](#switch-to-the-hollowvyn-tap). To update manually from Hollowvyn, [back up and quit the app](#before-you-update), run both commands, then reopen Upkima from Applications.

```sh
brew update
brew upgrade --cask hollowvyn/upkima/folder-rules
```

`brew update` refreshes Homebrew and its taps. The second command upgrades Upkima.

To check for an available update after refreshing the tap, run `brew outdated --cask hollowvyn/upkima/folder-rules`. To check the installed version, run `brew list --cask --versions folder-rules`.

### Does Homebrew install updates automatically?

By default, Homebrew refreshes package information during certain commands. [Unattended upgrades need a separate schedule](https://docs.brew.sh/Homebrew-Fleet-Management#schedule-updates-and-staged-rollouts). Upkima doesn’t set one up. If you automate upgrades, wait until the app has quit so you don’t interrupt file moves. macOS may still prompt when you open an updated build.

## Remove the Homebrew installation

To remove the Homebrew app and this tap, quit first, then run the following. Configuration and history remain available. The [uninstall guide](GUIDE.md#uninstall) covers deleting them.

```sh
brew uninstall --cask hollowvyn/upkima/folder-rules
brew untap hollowvyn/upkima
```

## Drag-and-drop DMG

On the [latest release page](https://github.com/Hollowvyn/Upkima/releases/latest), download the file ending in `.dmg`. Open it, drag **Folder Rules.app** to **Applications** and eject the disk image. To update a manual installation, replace the previous app when Finder asks. Open the copy in Applications. If you installed with Homebrew, use the [Homebrew upgrade instructions](#update-with-homebrew).

### Verify the download

To check the DMG before opening it, download the matching `.dmg.sha256` file from the same release. In Terminal, go to the folder containing both files. For version 2.1.1, run

```sh
shasum -a 256 -c Upkima-2.1.1-arm64.dmg.sha256
```

Look for **OK**. If the check fails, discard the download. A match confirms that the file agrees with the published checksum. It cannot establish developer identity or Apple notarization.

## Build from source

With Xcode 16 or later, open `Upkima.xcodeproj`, select **UpkimaDebug → My Mac**, and press **Run** (⌘R). To run the Debug build from Terminal, use

```sh
./run.sh
```

The script builds and signs `.build/UpkimaDebug.app` with the purple icon and opens it. Use `./run.sh --build` to assemble the bundle without opening it. Xcode and Terminal use the same debug bundle ID, data directory, and Keychain item.

Debug runs alongside the installed release with separate rules, activity, and Keychain storage. App Updates uses sample apps and simulates Homebrew upgrades. Quit any Terminal-launched debug copy before switching to Xcode Run.

To build release packages, use `./run.sh --dmg` or `./run.sh --package` for a ZIP. Both write to `.build/`. See [Build and publish](#build-and-publish) for publishing a new Homebrew version.

## Build and publish

`./run.sh --dmg` creates a native-architecture DMG and matching checksum in `.build/`. It validates the image, mounts it read-only, verifies the app and updater signatures, compares both binaries and the property list, checks the Applications link, then ejects the image. This does not launch the app or change the active watcher.

Release validation uses the local Tart guest for the keyboard suite. [Guest setup](README.md#keyboard-ui-tests)

For the next release, build on Apple silicon and increment **both** version values in [Info.plist](Packaging/Info.plist). Commit the intended application changes before staging. Then run

```sh
swift test
./test-ui.sh
./run.sh --stage-release
version="$(plutil -extract CFBundleShortVersionString raw Packaging/Info.plist)"
image="Upkima-$version-arm64.dmg"
(cd Releases && shasum -a 256 -c "$image.sha256")
git add -- Packaging/Info.plist Casks/folder-rules.rb "Releases/$image" "Releases/$image.sha256"
git diff --cached --stat
```

Staging builds the DMG once, pins that exact file in the cask and refuses to replace an existing version. Keep the previous installer in its original release tag. Once that copy is verified, the current branch only needs the installer and checksum referenced by its cask. Disk image metadata can change between builds. Publish the staged pair from **Releases/** so direct downloads match Homebrew.

After reviewing the staged diff and confirming that all staged files are safe to publish publicly, publish from the default branch. Pushing the cask to main makes the version available to Homebrew. Creating the [GitHub release](https://cli.github.com/manual/gh_release_create) also makes the files downloadable through the Releases page.

```sh
git commit -m "Package Upkima $version"
git tag -a "v$version" -m "Upkima $version"
git push --atomic origin main "refs/tags/v$version"
gh release create "v$version" --verify-tag --title "Upkima $version" --generate-notes \
  "Releases/$image" "Releases/$image.sha256"
```

After publishing, download the public DMG and verify it against the staged copy. Update the direct download links, release details and signing guidance in the [README](README.md#installation), [user guide](GUIDE.md#installation) and [download page](docs/index.html). Update the checksum example here. The links target a specific release because the asset name includes the version.

GitHub Pages serves [the download page](https://hollowvyn.github.io/Upkima/) from `main` under `/docs`. In `docs/index.html`, update the `download-for-mac` link, version link and file size. Test **Download for Mac** against the published checksum and compare **Copy commands** with the two commands above.

For an identified-developer release, arrange a Developer ID Application certificate and Apple notarization credentials. Follow Apple's [packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) workflows. Sign the hardened app and disk image, notarize and staple the final image, and then generate checksums and the cask from those final bytes. The current scripts produce personal ad-hoc builds only.
