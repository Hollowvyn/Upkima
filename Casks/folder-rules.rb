cask "folder-rules" do
  version "2.1.0"
  sha256 "05a08e2758eb33a1446ac705a21ef779bb14d0ae447bf14028fdf75ebb1965ae"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
