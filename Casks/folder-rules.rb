cask "folder-rules" do
  version "1.2.1"
  sha256 "0abceb62eedfba989b74e893ac6680d6465f35c6639758de2c97499d7deec655"

  url "file://#{__dir__}/../Releases/FolderRules-#{version}-arm64.dmg"
  name "Folder Rules"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/FolderRules"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
