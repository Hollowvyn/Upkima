cask "upkima" do
  version "2.2.0"
  sha256 "e08fdb5513db13d49807db8bbdba0795f0ad5461f178db52c64a575aab5db03f"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
