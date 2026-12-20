#!/bin/bash
# Build and open a local menu-bar application without developer credentials.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--package" && "$1" != "--dmg" && "$1" != "--stage-release" ) ]]; then
    echo "Usage: ./run.sh [--package | --dmg | --stage-release]" >&2
    exit 2
fi

# Never source .env as shell code or include it in the bundle.
repo=""
if [[ -f .env ]]; then
    repo="$(sed -n 's/^PUBLIC_RELEASE_REPO=//p' .env)"
fi
if [[ -n "$repo" && ! "$repo" =~ ^[A-Za-z0-9_-]+/[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]; then
    echo "Use owner/repository for PUBLIC_RELEASE_REPO in .env or leave it empty." >&2
    exit 1
fi
if [[ "${1:-}" == "--stage-release" && -n "$repo" ]]; then
    echo "Clear PUBLIC_RELEASE_REPO before staging a private Homebrew release." >&2
    exit 1
fi

swift build -c release --product FolderRules
bin="$(swift build -c release --show-bin-path)"
app="$PWD/Folder Rules.app"
# File providers can attach Finder metadata to any .app under Documents.
# Sign and strictly verify a clean bundle before moving it there.
staging="$(mktemp -d "${TMPDIR:-/tmp}/FolderRules.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/Folder Rules.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp -X "$bin/FolderRules" "$bundle/Contents/MacOS/"
cp -X Packaging/FolderRules.icns LICENSE "$bundle/Contents/Resources/"
cp -X Packaging/Info.plist "$bundle/Contents/"
plutil -replace PublicReleaseRepository -string "$repo" "$bundle/Contents/Info.plist"
# Strip signing-incompatible metadata only on this newly assembled copy.
xattr -dr com.apple.FinderInfo "$bundle" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$bundle" 2>/dev/null || true
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"

# Package an update without interrupting a running watcher or accessing its database.
if [[ "${1:-}" == "--dmg" || "${1:-}" == "--stage-release" ]]; then
    Packaging/make-dmg.sh "$bundle" "$1"
    exit 0
fi

if [[ "${1:-}" == "--package" ]]; then
    mkdir -p .build
    ditto -c -k --keepParent "$bundle" "$staging/Folder Rules.zip"
    mv "$staging/Folder Rules.zip" ".build/Folder Rules.zip"
    echo "Packaged .build/Folder Rules.zip"
    exit 0
fi

if [[ -e "$app" ]]; then
    if [[ -L "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != local.FolderRules.app ]]; then
        echo "The output location contains a different application. Move it before building." >&2
        exit 1
    fi
    if cmp -s "$app/Contents/MacOS/FolderRules" "$bundle/Contents/MacOS/FolderRules" &&
       cmp -s "$app/Contents/Info.plist" "$bundle/Contents/Info.plist" &&
       cmp -s "$app/Contents/Resources/FolderRules.icns" "$bundle/Contents/Resources/FolderRules.icns" &&
       codesign --verify "$app"; then
        open "$app"
        exit 0
    fi
    if pgrep -x FolderRules >/dev/null; then
        echo "Quit Folder Rules from the menu bar before replacing this build, then rerun ./run.sh." >&2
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
