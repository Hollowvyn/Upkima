cask "upkima" do
  version "2.8.1"
  sha256 "bfd9cb4b5447d9954d7faddfc69abbbb62bca145bc33319a8f9e7f584bdc8066"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
