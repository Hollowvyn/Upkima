cask "folder-rules" do
  version "1.2.0"
  sha256 "f00b5d870037b200451dfd1a5e904e79fed44b46a786386bbefe1e873d3bb81e"

  url "file://#{__dir__}/../Releases/FolderRules-#{version}-arm64.dmg"
  name "Folder Rules"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/FolderRules"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
