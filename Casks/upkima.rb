cask "upkima" do
  version "2.4.0"
  sha256 "bc080f9628d133e09882890e211efe35dfa3119d6c059aea846f7642f1138476"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
