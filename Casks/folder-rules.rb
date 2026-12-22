cask "folder-rules" do
  version "2.1.0"
  sha256 "997c7e5cde0fb30fc34508d682060d6755eca33739ba71545dc34c0ad6384fe8"

  url "file://#{__dir__}/../Releases/Upkima-#{version}-arm64.dmg"
  name "Upkima"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/Upkima"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
