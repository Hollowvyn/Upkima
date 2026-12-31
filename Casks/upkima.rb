cask "upkima" do
  version "2.9.0"
  sha256 "45935c9d289ad24df02f4d51e5ff7c1f99cbccb84e5d3435df616f0c216d81fd"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
  binary "#{appdir}/Upkima.app/Contents/Helpers/upkima-cli"
end
