import AIDockCore
import AppKit
import SwiftUI

/// Actions sent from the inspector to the panel.
struct InspectorActions {
    var setTheme: (String) -> Void = { _ in }
    var setGlass: (Double) -> Void = { _ in }
    var setLayout: (PanelLayout) -> Void = { _ in }
    var setIconKind: (IconKind) -> Void = { _ in }
    var addToDock: () -> Void = {}
    var close: () -> Void = {}
}

/// Appearance inspector that opens beside the panel (DockPops style). Changes show in the panel immediately.
@MainActor
final class InspectorWindow {
    let window: NSPanel
    private let hosting: NSHostingView<ThemeInspectorView>

    init(model: PanelModel, actions: InspectorActions) {
        window = InspectorPanel(contentRect: NSRect(x: 0, y: 0, width: 250, height: 400),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isFloatingPanel = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor

        hosting = NSHostingView(rootView: ThemeInspectorView(model: model, actions: actions))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: effect.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        window.contentView = effect
    }

    var isVisible: Bool { window.isVisible }
    var frame: CGRect { window.frame }

    func preferredSize() -> CGSize {
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }
}

private final class InspectorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct ThemeInspectorView: View {
    let model: PanelModel
    let actions: InspectorActions

    private var group: DockGroup? { model.selectedGroup }
    private var appearance: GroupAppearance { group?.effectiveAppearance ?? .default }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Appearance")).font(.system(size: 13, weight: .semibold))
                if let group { Text(group.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button(action: actions.close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Close"))
            }

            section(L("Theme")) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(68), spacing: 7), count: 3), spacing: 7) {
                    ForEach(PanelTheme.presets) { theme in
                        ThemeCard(theme: theme, selected: theme.id == appearance.themeID) { actions.setTheme(theme.id) }
                    }
                }
            }

            section(L("Glass effect")) {
                HStack(spacing: 8) {
                    Image(systemName: "paintbrush.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: Binding(get: { appearance.glass }, set: { actions.setGlass($0) }), in: 0...1)
                        .controlSize(.small)
                        .disabled(appearance.theme.isSystem)
                    Image(systemName: "drop").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if appearance.theme.isSystem {
                    Text(L("The system theme is always glass.")).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }

            section(L("Layout")) {
                Picker("", selection: Binding(get: { group?.effectiveLayout ?? .grid }, set: { actions.setLayout($0) })) {
                    ForEach(PanelLayout.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            section(L("Dock icon")) {
                if let tile = model.groupTile {
                    Picker("", selection: Binding(get: { tile.icon.kind }, set: { actions.setIconKind($0) })) {
                        Text(L("Grid")).tag(IconKind.appGrid)
                        Text(L("Live")).tag(IconKind.live)
                        Text(L("Symbol")).tag(IconKind.symbol)
                        Text(L("Text")).tag(IconKind.text)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    Text(L("Colors follow the theme. Detailed design: Settings → Dock."))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if group != nil, model.showsTabs || model.groupTile == nil {
                    Button(L("Add to Dock as a separate icon"), action: actions.addToDock)
                        .controlSize(.small)
                    Text(L("The group sits in the Dock with its own icon; the icon matches the theme colors."))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(width: 250)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
            content()
        }
    }
}

/// Theme card: a small panel preview (background + three icon dots) and the name.
private struct ThemeCard: View {
    let theme: PanelTheme
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(background)
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(dot)
                                .frame(width: 10, height: 10)
                        }
                    }
                }
                .frame(height: 40)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1)
                )
                Text(theme.name).font(.system(size: 9.5)).lineLimit(1)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("%@ theme", theme.name))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var background: AnyShapeStyle {
        guard let top = theme.topColor, let bottom = theme.bottomColor else {
            return AnyShapeStyle(.regularMaterial)
        }
        return AnyShapeStyle(LinearGradient(colors: [Color(hex: top) ?? .gray, Color(hex: bottom) ?? .gray],
                                            startPoint: .top, endPoint: .bottom))
    }

    private var dot: Color {
        theme.isSystem ? Color.primary.opacity(0.35) : (theme.isDark ? Color.white.opacity(0.75) : Color.black.opacity(0.45))
    }
}

extension NSColor {
    /// "RRGGBB" (sRGB); gray if invalid.
    convenience init(hex: String) {
        let value = Int(hex, radix: 16) ?? 0x808080
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
