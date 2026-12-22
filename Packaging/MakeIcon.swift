import AppKit
import SwiftUI

/// Rebuild the committed icons using the same vector artwork as the window.
@main
struct MakeIcon {
    @MainActor static func main() throws {
        let target = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        #if DEBUG
        let background = Color(red: 0.92, green: 0.87, blue: 0.98)
        #else
        let background = Color(red: 0.86, green: 0.94, blue: 0.93)
        #endif
        let artwork = ZStack {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .fill(LinearGradient(colors: [.white, background], startPoint: .top, endPoint: .bottom))
                .frame(width: 104, height: 104)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 3)
            FolderArt(size: 85).shadow(color: .black.opacity(0.12), radius: 2, y: 2)
        }.frame(width: 128, height: 128)
        let renderer = ImageRenderer(content: artwork)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                renderer.scale = CGFloat(size * scale) / 128
                guard let image = renderer.cgImage,
                      let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                let name = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
                try bytes.write(to: target.appendingPathComponent(name))
            }
        }
    }
}
