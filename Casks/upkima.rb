cask "upkima" do
  version "2.8.2"
  sha256 "5d946a8945b0f741c5e52f2efdf670fedb980a24b3529015e03ca2eacef9fa93"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
