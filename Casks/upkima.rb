cask "upkima" do
  version "2.1.2"
  sha256 "38c76ca0ac3c8982b0b970662f50997b016530bfee0b9ecccc34ac61bb7e050d"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
