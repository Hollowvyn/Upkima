cask "folder-rules" do
  version "1.4.0"
  sha256 "b4bfb0c402dd8894eeeb6ac5ebe3cc0a59e323e91402ca957cf175807af7ccb0"

  url "file://#{__dir__}/../Releases/FolderRules-#{version}-arm64.dmg"
  name "Folder Rules"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/FolderRules"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
