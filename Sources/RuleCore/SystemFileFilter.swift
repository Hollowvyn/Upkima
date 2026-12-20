// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.
// Modified for Folder Rules on 2026-12-19. Skip every hidden entry and remove
// exclusions specific to actions absent from this build.

/// Shared by the watcher and manual previews. Ignore Finder metadata, Office
/// lock files and common incomplete downloads before looking at file metadata.
enum SystemFileFilter {
    private static let incompleteDownloadSuffixes = [
        ".crdownload", ".download", ".part", ".opdownload", ".aria2",
    ]

    private static let systemMetadataNames: Set<String> = [
        "icon\r", "network trash folder", "temporary items", "thumbs.db", "desktop.ini",
    ]

    static func isExcluded(_ filename: String) -> Bool {
        let lowercased = filename.lowercased()
        return filename.utf8.first == UInt8(ascii: ".") // Dotfiles, AppleDouble, cloud placeholders
            || filename.hasPrefix("~$")
            || systemMetadataNames.contains(lowercased)
            || incompleteDownloadSuffixes.contains { lowercased.hasSuffix($0) }
    }
}
