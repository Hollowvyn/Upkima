cask "folder-rules" do
  version "2.1.1"
  sha256 "f3b7305c62433d3d330577ae845618abfc18e39797bd2ac5ea20af5519c0e65c"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
