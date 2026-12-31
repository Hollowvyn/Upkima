cask "upkima" do
  version "2.7.1"
  sha256 "10d3040aee12b8590b61fce3656c957ef9c9eaa84661f17948fa728e01baed71"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
