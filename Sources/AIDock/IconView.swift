import AIDockCore
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// The data shown by a live icon.
enum LiveIconContent: Equatable {
    case clock(time: String, day: String)
    case weather(temperature: String, symbol: String)
    case system(cpu: String, fraction: Double)
    case market(label: String, price: String, up: Bool)
    case agenda(title: String, time: String)
    case placeholder(symbol: String)
}

/// Dock icon: a 104 pt rounded square on a 128 pt canvas (macOS icon grid).
struct IconView: View {
    let style: IconStyle
    var appIcons: [NSImage] = []
    var live: LiveIconContent?
    var usage: TileState = .empty
    /// In a stack, (shown, total) widgets; dots below the icon.
    var stackDots: (Int, Int)?
    /// Symbol to show in a stack for non-live icon kinds.
    var stackSymbol: String?

    private var glyph: Color { Color(hex: style.glyphColor) ?? .white }

    var body: some View {
        if style.kind == .usageRing {
            DockTileView(state: usage)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 104 * style.cornerRadius, style: .continuous).fill(background)
                RoundedRectangle(cornerRadius: 104 * style.cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                content
                if let dots = stackDots {
                    VStack {
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(0..<dots.1, id: \.self) { i in
                                Circle().fill(glyph.opacity(i == dots.0 ? 0.95 : 0.35)).frame(width: 6, height: 6)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
            .frame(width: 104, height: 104)
            .padding(12)
            .frame(width: DockTileView.canvas, height: DockTileView.canvas)
        }
    }

    private var background: AnyShapeStyle {
        let top = Color(hex: style.topColor) ?? .gray
        guard style.gradient else { return AnyShapeStyle(top) }
        let bottom = Color(hex: style.bottomColor) ?? top
        return AnyShapeStyle(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private var content: some View {
        switch style.kind {
        case .symbol, .usageRing:
            Image(systemName: style.symbol)
                .font(.system(size: 48, weight: .semibold))
                .foregroundStyle(glyph)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
        case .text:
            Text(style.text.isEmpty ? "?" : style.text)
                .font(.system(size: 52, weight: .bold, design: .rounded))
                .foregroundStyle(glyph)
                .minimumScaleFactor(0.3)
                .lineLimit(1)
                .padding(10)
        case .appGrid:
            if appIcons.isEmpty {
                Image(systemName: "square.grid.2x2").font(.system(size: 44)).foregroundStyle(glyph.opacity(0.7))
            } else {
                let icons = Array(appIcons.prefix(4))
                LazyVGrid(columns: [GridItem(.fixed(38), spacing: 6), GridItem(.fixed(38), spacing: 6)], spacing: 6) {
                    ForEach(icons.indices, id: \.self) { i in
                        Image(nsImage: icons[i]).resizable().interpolation(.high).frame(width: 38, height: 38)
                    }
                }
                .frame(width: 84, height: 84)
            }
        case .live:
            liveContent
        }
    }

    @ViewBuilder private var liveContent: some View {
        switch live ?? .placeholder(symbol: style.symbol) {
        case .clock(let time, let day):
            VStack(spacing: 0) {
                Text(day).font(.system(size: 14, weight: .semibold)).opacity(0.75)
                Text(time).font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.5).lineLimit(1)
            }
            .foregroundStyle(glyph)
        case .weather(let temperature, let symbol):
            VStack(spacing: 2) {
                Image(systemName: symbol).symbolRenderingMode(.multicolor).font(.system(size: 34))
                Text(temperature).font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(glyph)
            }
        case .system(let cpu, let fraction):
            ZStack {
                Circle().stroke(glyph.opacity(0.2), lineWidth: 8).padding(16)
                Circle().trim(from: 0, to: max(0.01, min(1, fraction)))
                    .stroke(fraction > 0.8 ? Color.red : fraction > 0.5 ? Color.orange : Color.green,
                            style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(16)
                VStack(spacing: -2) {
                    Text("CPU").font(.system(size: 11, weight: .semibold)).opacity(0.7) // l10n-ignore: brand/unit/AX title, same in every language
                    Text(cpu).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                }
                .foregroundStyle(glyph)
            }
        case .market(let label, let price, let up):
            VStack(spacing: 2) {
                Text(label).font(.system(size: 14, weight: .semibold)).opacity(0.8).lineLimit(1)
                Text(price).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                    .minimumScaleFactor(0.4).lineLimit(1)
                Image(systemName: up ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                    .font(.system(size: 12)).foregroundStyle(up ? .green : .red)
            }
            .foregroundStyle(glyph)
            .padding(.horizontal, 8)
        case .agenda(let title, let time):
            VStack(spacing: 2) {
                Text(time).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(2).multilineTextAlignment(.center)
                    .opacity(0.8)
            }
            .foregroundStyle(glyph)
            .padding(.horizontal, 10)
        case .placeholder(let symbol):
            Image(systemName: symbol).font(.system(size: 48, weight: .semibold)).foregroundStyle(glyph)
        }
    }
}

@MainActor
enum IconRenderer {
    static func image(_ view: IconView, scale: CGFloat = 2) -> NSImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        return renderer.nsImage
    }

    static func cgImage(_ view: IconView, pixels: Int) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = CGFloat(pixels) / DockTileView.canvas
        return renderer.cgImage
    }

    /// Returns whether the file was written (`false` if the same content is already on disk; the file is left untouched).
    @discardableResult
    static func writePNG(_ view: IconView, to url: URL, pixels: Int = 256) throws -> Bool {
        guard let cg = cgImage(view, pixels: pixels),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        if let existing = try? Data(contentsOf: url), existing == png { return false }
        try png.write(to: url, options: .atomic)
        return true
    }

    /// Writes a multi-size .icns with ImageIO (no iconutil needed).
    static func writeICNS(_ view: IconView, to url: URL) throws {
        let sizes = [16, 32, 64, 128, 256, 512, 1024]
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.icns.identifier as CFString,
                                                                sizes.count, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        for pixels in sizes {
            guard let cg = cgImage(view, pixels: pixels) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, cg, nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

extension Color {
    /// "RRGGBB" (sRGB).
    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "FFFFFF" }
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}
