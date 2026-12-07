import AIDockCore
import AppKit
import SwiftUI

/// Renders the SwiftUI view to a bitmap (shared by the Dock icon and .icns generation).
@MainActor
enum TileImage {
    static func render(_ state: TileState, showsText: Bool = true, scale: CGFloat = 2) -> NSImage? {
        let renderer = ImageRenderer(content: DockTileView(state: state, showsText: showsText))
        renderer.scale = scale
        return renderer.nsImage
    }
}

/// Draws the Dock icon live: on every update the ring is regenerated and `display()` is called.
@MainActor
final class DockTileRenderer {
    private let dockTile: NSDockTile
    private let imageView = NSImageView()
    private var lastKey: String?

    init(dockTile: NSDockTile) {
        self.dockTile = dockTile
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = NSRect(origin: .zero, size: dockTile.size)
        dockTile.contentView = imageView
        update(.empty)
    }

    /// If `style` is not the usage ring, the user's designed icon is drawn.
    func update(_ state: TileState, style: IconStyle = .mainDefault) {
        let key = "\(state)|\(style)"
        guard key != lastKey else { return }
        lastKey = key
        imageView.image = style.kind == .usageRing
            ? TileImage.render(state)
            : IconRenderer.image(IconView(style: style, usage: state))
        dockTile.display()
    }
}

/// Generates the .iconset for the icon shown in the Dock while the app is not running.
@MainActor
enum IconExporter {
    enum ExportError: Error { case renderFailed(Int) }

    static func writeIconset(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // No data while not running: a static ring, three quarters full, without text.
        let state = TileState(providerID: nil, usedFraction: 0.25, level: .normal)
        let entries: [(name: String, pixels: Int)] = [
            ("icon_16x16", 16), ("icon_16x16@2x", 32),
            ("icon_32x32", 32), ("icon_32x32@2x", 64),
            ("icon_128x128", 128), ("icon_128x128@2x", 256),
            ("icon_256x256", 256), ("icon_256x256@2x", 512),
            ("icon_512x512", 512), ("icon_512x512@2x", 1024),
        ]
        for entry in entries {
            let renderer = ImageRenderer(content: DockTileView(state: state, showsText: false))
            renderer.scale = CGFloat(entry.pixels) / DockTileView.canvas
            guard let cgImage = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            else { throw ExportError.renderFailed(entry.pixels) }
            try png.write(to: directory.appendingPathComponent("\(entry.name).png"))
        }
    }
}
