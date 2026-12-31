#!/bin/bash
# Build a local debug app by default, or package a release without launching it.
set -euo pipefail
cd "$(dirname "$0")"
usage() {
    echo "Usage: ./run.sh [--debug | --build | --package | --dmg | --stage-release]" >&2
    exit 2
}
[[ $# -le 1 ]] || usage
mode="${1:-}"
case "$mode" in
    ''|--debug|--build) configuration=debug ;;
    --package|--dmg|--stage-release) configuration=release ;;
    *) usage ;;
esac

if [[ "$configuration" == debug ]]; then
    info_template=Packaging/Debug-Info.plist
    identifier="$(plutil -extract CFBundleIdentifier raw "$info_template")"
    swift build -c debug --jobs 2 --product Upkima
else
    info_template=Packaging/Info.plist
    swift build -c release --jobs 2
fi
name="$(plutil -extract CFBundleName raw "$info_template")"
executable="$(plutil -extract CFBundleExecutable raw "$info_template")"
icon="$(plutil -extract CFBundleIconFile raw "$info_template")"
app="$PWD/.build/$name.app"
bin="$(swift build -c "$configuration" --show-bin-path)"
# File providers can attach Finder metadata to any .app under Documents.
# Sign and strictly verify a clean bundle before moving it there.
staging="$(mktemp -d "${TMPDIR:-/tmp}/Upkima.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
bundle="$staging/$name.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp -X "$bin/Upkima" "$bundle/Contents/MacOS/$executable"
cp -X "Packaging/$icon" LICENSE "$bundle/Contents/Resources/"
info="$bundle/Contents/Info.plist"
cp -X "$info_template" "$info"
signing_args=()
if [[ "$configuration" == debug ]]; then
    signing_args=(--entitlements Packaging/Debug.entitlements)
else
    mkdir -p "$bundle/Contents/Helpers"
    cp -X "$bin/UpkimaUpdater" "$bundle/Contents/Helpers/UpkimaUpdater"
    cp -X "$bin/upkima-cli" "$bundle/Contents/Helpers/upkima-cli"
    # Strip the linker’s local object paths from the packaged copies before signing.
    xcrun strip -S "$bundle/Contents/MacOS/$executable" "$bundle/Contents/Helpers/UpkimaUpdater" "$bundle/Contents/Helpers/upkima-cli"
fi
# Strip signing-incompatible metadata only on this newly assembled copy.
xattr -dr com.apple.FinderInfo "$bundle" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$bundle" 2>/dev/null || true
if [[ "$configuration" == release ]]; then
    codesign --force --sign - "$bundle/Contents/Helpers/UpkimaUpdater"
    codesign --force --sign - "$bundle/Contents/Helpers/upkima-cli"
fi
codesign --force --sign - ${signing_args[@]+"${signing_args[@]}"} "$bundle"
codesign --verify --strict --deep "$bundle"

# Package an update without interrupting a running watcher or accessing its database.
if [[ "$mode" == --dmg || "$mode" == --stage-release ]]; then
    Packaging/make-dmg.sh "$bundle" "$mode"
    exit 0
fi

if [[ "$mode" == --package ]]; then
    mkdir -p .build
    ditto -c -k --keepParent "$bundle" "$staging/Upkima.zip"
    mv "$staging/Upkima.zip" ".build/Upkima.zip"
    echo "Packaged .build/Upkima.zip"
    exit 0
fi

if [[ -e "$app" || -L "$app" ]]; then
    if [[ -L "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != "$identifier" ]]; then
        echo "The output location contains a different application. Move it before building." >&2
        exit 1
    fi
    if cmp -s "$app/Contents/MacOS/$executable" "$bundle/Contents/MacOS/$executable" &&
       cmp -s "$app/Contents/Info.plist" "$info" &&
       cmp -s "$app/Contents/Resources/$icon" "$bundle/Contents/Resources/$icon" &&
       cmp -s "$app/Contents/Resources/LICENSE" "$bundle/Contents/Resources/LICENSE" &&
       codesign --verify --strict "$app"; then
        echo "Built $app"
        if [[ "$mode" != --build ]]; then open "$app"; fi
        exit 0
    fi
    if ps -Aww -o comm= | grep -Fx -- "$app/Contents/MacOS/$executable" >/dev/null; then
        echo "Quit $name from the menu bar before replacing this build, then rerun ./run.sh." >&2
        exit 1
    fi
    mv "$app" "$staging/previous.app"
fi
if ! mv "$bundle" "$app"; then
    if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$app"; fi
    exit 1
fi
codesign --verify --strict "$app"
echo "Built $app"
if [[ "$mode" != --build ]]; then open "$app"; fi
