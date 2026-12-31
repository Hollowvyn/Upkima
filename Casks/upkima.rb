cask "upkima" do
  version "2.6.0"
  sha256 "77bedbcb13f934277205951ce67a6c58839c8d00fdd0231ea80270453ed4f6df"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Organize files and review app updates from the menu bar"
  homepage "https://github.com/Hollowvyn/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Upkima.app"
end
