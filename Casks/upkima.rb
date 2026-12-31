cask "upkima" do
  version "2.5.0"
  sha256 "253befda46f460b3530d76ce84f3dcfd2ca0dc8366bf1b1c1dd468b05c705c67"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
