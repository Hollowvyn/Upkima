#!/bin/bash
# Build and open a local menu-bar application without developer credentials.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--package" && "$1" != "--dmg" && "$1" != "--stage-release" ) ]]; then
    echo "Usage: ./run.sh [--package | --dmg | --stage-release]" >&2
    exit 2
fi

swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="$PWD/Folder Rules.app"
# File providers can attach Finder metadata to any .app under Documents.
# Sign and strictly verify a clean bundle before moving it there.
staging="$(mktemp -d "${TMPDIR:-/tmp}/Upkima.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Folder Rules.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources,Helpers}
# Keep the installed filenames used by the updater in published releases.
cp -X "$bin/Upkima" "$bundle/Contents/MacOS/FolderRules"
cp -X "$bin/UpkimaUpdater" "$bundle/Contents/Helpers/FolderRulesUpdater"
# Strip the linker’s local object paths from the packaged copies before signing.
xcrun strip -S "$bundle/Contents/MacOS/FolderRules" "$bundle/Contents/Helpers/FolderRulesUpdater"
cp -X Packaging/Upkima.icns LICENSE "$bundle/Contents/Resources/"
cp -X Packaging/Info.plist "$bundle/Contents/"
# Strip signing-incompatible metadata only on this newly assembled copy.
xattr -dr com.apple.FinderInfo "$bundle" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$bundle" 2>/dev/null || true
codesign --force --sign - "$bundle/Contents/Helpers/FolderRulesUpdater"
codesign --force --sign - "$bundle"
codesign --verify --strict --deep "$bundle"

# Package an update without interrupting a running watcher or accessing its database.
if [[ "${1:-}" == "--dmg" || "${1:-}" == "--stage-release" ]]; then
    Packaging/make-dmg.sh "$bundle" "$1"
    exit 0
fi

if [[ "${1:-}" == "--package" ]]; then
    mkdir -p .build
    ditto -c -k --keepParent "$bundle" "$staging/Upkima.zip"
    mv "$staging/Upkima.zip" ".build/Upkima.zip"
    echo "Packaged .build/Upkima.zip"
    exit 0
fi

if [[ -e "$app" ]]; then
    if [[ -L "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != local.FolderRules.app ]]; then
        echo "The output location contains a different application. Move it before building." >&2
        exit 1
    fi
    if cmp -s "$app/Contents/MacOS/FolderRules" "$bundle/Contents/MacOS/FolderRules" &&
       cmp -s "$app/Contents/Helpers/FolderRulesUpdater" "$bundle/Contents/Helpers/FolderRulesUpdater" &&
       cmp -s "$app/Contents/Info.plist" "$bundle/Contents/Info.plist" &&
       cmp -s "$app/Contents/Resources/Upkima.icns" "$bundle/Contents/Resources/Upkima.icns" &&
       codesign --verify "$app"; then
        open "$app"
        exit 0
    fi
    if pgrep -x FolderRules >/dev/null; then
        echo "Quit Upkima from the menu bar before replacing this build, then rerun ./run.sh." >&2
        exit 1
    fi
    mv "$app" "$staging/previous.app"
fi
if ! mv "$bundle" "$app"; then
    if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$app"; fi
    exit 1
fi
codesign --verify "$app"
open "$app"
