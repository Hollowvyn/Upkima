cask "folder-rules" do
  version "2.0.0"
  sha256 "28920bb1a4b41f224db6bdc91b987c22bf29efe1c9d18e173864173b613eafc3"

  url "file://#{__dir__}/../Releases/FolderRules-#{version}-arm64.dmg"
  name "Folder Rules"
  desc "Preview, automate and undo local file organization"
  homepage "https://github.com/tobiolutimehin/FolderRules"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Folder Rules.app"
end
