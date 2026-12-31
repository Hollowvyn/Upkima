cask "upkima" do
  version "2.8.0"
  sha256 "3890878c37d49fc1f9ccfd13336fdfe3190eba338c88335f9e7a9f14deb9bf9c"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
