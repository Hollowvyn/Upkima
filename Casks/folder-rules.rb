cask "folder-rules" do
  version "1.3.0"
  sha256 "d86773d5c1127e7540f69d8e2755499b9731bdc447660cb7dc434f6d3075bd96"

  url "file://#{__dir__}/../Releases/FolderRules-#{version}-arm64.dmg"
  name "Folder Rules"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/FolderRules"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
