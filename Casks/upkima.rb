cask "upkima" do
  version "2.7.0"
  sha256 "22e2f95e80e05059760291e78c6b832f4466c9ba8ec681b31e5c84cc2d46e465"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
