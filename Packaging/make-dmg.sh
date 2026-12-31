#!/bin/bash
# Called by run.sh with its clean, signed app. Never launch the app or read its database.
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="$1"
mode="$2"
info="$bundle/Contents/Info.plist"
if [[ "${bundle##*/}" != "Upkima.app" ||
      "$(plutil -extract CFBundleIdentifier raw "$info")" != local.FolderRules.app ]]; then
    echo "An Upkima release bundle is required." >&2
    exit 1
fi
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
arch="$(lipo -archs "$bundle/Contents/MacOS/Upkima")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$arch" =~ ^(arm64|x86_64)$ ]] || {
    echo "Expected a three-part version and a single native architecture." >&2
    exit 1
}
name="Upkima-$version-$arch.dmg"
if [[ "$mode" == --stage-release ]]; then
    if [[ "$arch" != arm64 || "$(plutil -extract LSMinimumSystemVersion raw "$info")" != 14.0 ]]; then
        echo "This tap targets Apple silicon and macOS 14 or later. Review the cask before changing platforms." >&2
        exit 1
    fi
    if [[ -e "Releases/$name" || -e "Releases/$name.sha256" ]]; then
        echo "$name is already staged. Bump the app version and build number before the next release." >&2
        exit 1
    fi
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/UpkimaImage.XXXXXX")"
payload="$scratch/payload"
mount="$scratch/verify"
mounted=false
eject_image() {
    if [[ "$modern" == true ]]; then
        diskutil eject "$mount" >/dev/null
    else
        hdiutil detach -quiet "$mount"
    fi
}
cleanup() {
    if [[ "$mounted" == true ]]; then eject_image || return 1; fi
    rm -rf "$scratch"
}
trap cleanup EXIT
mkdir "$payload"
ditto --norsrc --noextattr "$bundle" "$payload/Upkima.app"
ln -s /Applications "$payload/Applications"
cp -X Packaging/Upkima.icns "$payload/.VolumeIcon.icns"
SetFile -a C "$payload"

image="$scratch/$name"
modern=false
if diskutil image create from --help >/dev/null 2>&1; then
    modern=true
    diskutil image create from --format UDZO --volumeName "Upkima" "$payload" "$image"
else
    hdiutil create -quiet -format UDZO -fs HFS+ -volname "Upkima" -srcfolder "$payload" "$image"
fi
hdiutil verify -quiet "$image"
if [[ "$modern" == true ]]; then
    diskutil image attach --readOnly --nobrowse --mountPoint "$mount" "$image" >/dev/null
else
    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$image"
fi
mounted=true
app="$mount/Upkima.app"
codesign --verify --strict --deep "$app"
[[ "$(readlink "$mount/Applications")" == /Applications ]]
cmp "$info" "$app/Contents/Info.plist"
cmp "$bundle/Contents/MacOS/Upkima" "$app/Contents/MacOS/Upkima"
test -x "$app/Contents/Helpers/UpkimaUpdater"
cmp "$bundle/Contents/Helpers/UpkimaUpdater" "$app/Contents/Helpers/UpkimaUpdater"
test -x "$app/Contents/Helpers/upkima-cli"
cmp "$bundle/Contents/Helpers/upkima-cli" "$app/Contents/Helpers/upkima-cli"
eject_image
mounted=false

(cd "$scratch" && shasum -a 256 "$name" > "$name.sha256")
mkdir -p .build
mv "$image" "$image.sha256" .build/
echo "Verified .build/$name"
if [[ "$mode" != --stage-release ]]; then exit 0; fi

# The tap's Git clone supplies the payload. No API token or separate download login.
digest="$(cut -d' ' -f1 ".build/$name.sha256")"
cat > "$scratch/upkima.rb" <<RUBY
cask "upkima" do
  version "$version"
  sha256 "$digest"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
  binary "#{appdir}/Upkima.app/Contents/Helpers/upkima-cli"
end
RUBY
mkdir -p Releases Casks
cp -X ".build/$name" ".build/$name.sha256" Releases/
mv "$scratch/upkima.rb" Casks/
echo "Prepared Casks/upkima.rb and Releases/$name with its checksum. Nothing was published."
