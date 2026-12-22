cask "folder-rules" do
  version "2.1.0"
  sha256 "64e25d43f8078f256fbb55f24c1fa2d7d649cc7ea8b05dd82d531038cc989890"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
