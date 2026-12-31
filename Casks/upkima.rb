cask "upkima" do
  version "2.5.1"
  sha256 "d1a6d2f502be6e251359585ecfbd1e96b548442d0b6f37e777cdfa99e70c0d6a"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
