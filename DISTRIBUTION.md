# Install and update Folder Rules

The [releases](https://github.com/tobiolutimehin/FolderRules/releases) and [Homebrew cask](Casks/folder-rules.rb) distribute the same **Apple silicon** build for macOS 14 or later. Use one installation method for the copy in Applications. Before switching or upgrading, export the configuration and **quit from the menu bar**. Closing the window leaves the watcher running. See [backup and restore](README.md#backup-and-restore) before opening a newer database format.

**Signing limitation.** The builds are ad-hoc signed. Gatekeeper rejected the quarantined Homebrew copy of 1.2.0 in testing despite a valid signature and matching checksum. Apple normally expects [Developer ID signing and notarization](https://support.apple.com/en-us/102445) for downloads. If macOS blocks the download, leave security protections enabled and use `./run.sh` in a trusted source checkout to build locally. A local build is independent of the Homebrew-managed copy. Run only one copy at a time.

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

To remove the Homebrew app and this tap, quit first, then run the following. Configuration and history remain available. The [uninstall guide](README.md#uninstall) covers deleting them.

```sh
brew uninstall --cask tobiolutimehin/folderrules/folder-rules
brew untap tobiolutimehin/folderrules
```

## Drag-and-drop DMG

Download the DMG and its matching `.sha256` file from the same release. In their directory, check the checksum before opening the disk image. For version 1.2.1, run

```sh
shasum -a 256 -c FolderRules-1.2.1-arm64.dmg.sha256
```

After a successful check, open the DMG, drag **Folder Rules.app** onto **Applications**, eject the image and open the copy in Applications. Use the same steps to replace it with a newer release. Do not drag a manual update over a Homebrew-managed copy.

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

For an identified-developer release, arrange a Developer ID Application certificate and Apple notarization credentials. Follow Apple's [packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) workflows. Sign the hardened app and disk image, notarize and staple the final image, and then generate checksums and the cask from those final bytes. The current scripts produce personal ad-hoc builds only.
