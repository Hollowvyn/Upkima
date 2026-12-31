cask "upkima" do
  version "2.3.0"
  sha256 "eedc27bb68ea58f29435b3cab6bc883ebfe8fcc4ae7659c5b4a3a6f3f826769f"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
