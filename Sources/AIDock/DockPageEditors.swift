import AIDockCore
import AppKit
import SwiftUI

// Editors of the Dock page. They use the Groups page components (content grid, pickers, preview)
// from `GroupsSettings.swift`; those components are `internal`, not `fileprivate`, within the same module.

/// The main AIDock item at the top of the list (the panel showing all groups as tabs).
struct MainItemCard: View {
    let model: GroupsModel

    var body: some View {
        let selected = model.mainSelected
        Button { model.selectMain() } label: {
            HStack(spacing: 10) {
                if let image = IconRenderer.image(IconView(style: model.mainIcon), scale: 1) {
                    Image(nsImage: image).resizable().frame(width: 34, height: 34)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("AIDock").font(.system(size: 12.5, weight: .semibold)) // l10n-ignore: brand/unit/AX title, same in every language
                    Text(model.showMain ? L("All groups · in the Dock") : L("All groups · in the menu bar"))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("AIDock, all groups"))
    }
}

/// The group's Dock icon: kind (apps, live widget, symbol, emoji) and preview.
struct DockIconSection: View {
    let model: GroupsModel
    let group: DockGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Dock icon")).font(.caption).foregroundStyle(.secondary)
            if let tile = model.tile(for: group) {
                HStack(alignment: .top, spacing: 14) {
                    if let image = IconRenderer.image(TileIcons.view(for: tile, groups: model.groups, widgets: model.widgetStore), scale: 2) {
                        Image(nsImage: image).resizable().frame(width: 96, height: 96)
                            .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: Binding(get: { tile.icon.kind }, set: { kind in
                            model.updateTile { t in
                                t.icon.kind = kind
                                if kind == .text, t.icon.text.isEmpty { t.icon.text = String(group.name.prefix(2)) }
                            }
                        })) {
                            Text(L("Apps")).tag(IconKind.appGrid)
                            Text(L("Live widget")).tag(IconKind.live)
                            Text(L("Symbol")).tag(IconKind.symbol)
                            Text(L("Emoji")).tag(IconKind.text)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        kindDetails(tile)
                    }
                }
                Text(L("Colors follow the group's theme.")).font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(L("The group is currently only in the AIDock panel. Choose Show in Dock to give it its own icon; the icon can show the apps, a live widget, a symbol or an emoji."))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(4)
                Button(L("Show in Dock")) { model.setInDock(true) }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private func kindDetails(_ tile: DockTileItem) -> some View {
        switch tile.icon.kind {
        case .live:
            if group.widgets.isEmpty {
                Text(L("The group has no widgets. Add a widget from the Content tab."))
                    .font(.caption).foregroundStyle(.orange).lineLimit(2)
            } else if group.widgets.count > 1 {
                Picker(L("Rotation interval"), selection: Binding(get: { tile.effectiveStackInterval }, set: { v in
                    model.updateTile { $0.stackInterval = v }
                })) {
                    ForEach(StackRotation.intervals, id: \.self) { Text(L("%ld s", Int($0))).tag($0) }
                }
                .frame(width: 200)
                Text(L("The icon rotates through the group's %ld widgets.", group.widgets.count)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L("Live data from the %@ widget.", group.widgets[0].title)).font(.caption).foregroundStyle(.secondary)
            }
        case .symbol:
            SymbolGrid(selected: tile.icon.symbol) { symbol in model.updateTile { $0.icon.symbol = symbol } }
        case .text:
            TextField(L("Emoji or short text"), text: Binding(get: { tile.icon.text }, set: { t in
                model.updateTile { $0.icon.text = String(t.prefix(4)) }
            }))
            .frame(width: 200)
            Text(L("Up to 4 characters. ⌃⌘Space for emoji.")).font(.caption2).foregroundStyle(.secondary)
        case .appGrid, .usageRing:
            Text(L("The first four apps in the group.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The main AIDock icon: in the Dock or the menu bar, and how it looks.
struct MainItemEditor: View {
    let model: GroupsModel

    var body: some View {
        let style = model.mainIcon
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("AIDock").font(.system(size: 15, weight: .semibold)) // l10n-ignore: brand/unit/AX title, same in every language
                Spacer()
                Toggle(L("Show in Dock"), isOn: Binding(get: { model.showMain }, set: { model.setShowMain($0) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            Text(L("The panel showing all groups as tabs. If it is not in the Dock, it sits in the menu bar."))
                .font(.caption).foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 16) {
                if let image = IconRenderer.image(IconView(style: style), scale: 2) {
                    Image(nsImage: image).resizable().frame(width: 96, height: 96)
                        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Picker("", selection: Binding(get: { style.kind == .text ? IconKind.text : IconKind.symbol },
                                                  set: { kind in model.updateMainIcon { $0.kind = kind; if kind == .text, $0.text.isEmpty { $0.text = "AI" } } })) {
                        Text(L("Symbol")).tag(IconKind.symbol)
                        Text(L("Emoji")).tag(IconKind.text)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 200)

                    HStack(spacing: 5) {
                        ForEach(IconStyle.palettes.indices, id: \.self) { i in
                            let p = IconStyle.palettes[i]
                            Button { model.updateMainIcon { $0.topColor = p.0; $0.bottomColor = p.1; $0.gradient = true } } label: {
                                Circle()
                                    .fill(LinearGradient(colors: [Color(hex: p.0) ?? .gray, Color(hex: p.1) ?? .gray],
                                                         startPoint: .top, endPoint: .bottom))
                                    .frame(width: 20, height: 20)
                                    .overlay(Circle().strokeBorder(style.topColor == p.0 ? Color.accentColor : Color.primary.opacity(0.15),
                                                                   lineWidth: style.topColor == p.0 ? 2 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if style.kind == .text {
                        TextField(L("Emoji or short text"), text: Binding(get: { style.text }, set: { t in
                            model.updateMainIcon { $0.text = String(t.prefix(4)) }
                        }))
                        .frame(width: 200)
                    } else {
                        SymbolGrid(selected: style.symbol) { symbol in model.updateMainIcon { $0.symbol = symbol } }
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Symbol picker grid.
struct SymbolGrid: View {
    let selected: String
    let onSelect: (String) -> Void

    static let symbols = [
        "square.grid.2x2.fill", "sparkles", "brain.head.profile", "bubble.left.and.bubble.right.fill", "globe",
        "safari.fill", "doc.text.fill", "folder.fill", "chart.line.uptrend.xyaxis", "bitcoinsign.circle.fill",
        "play.rectangle.fill", "music.note", "hammer.fill", "terminal.fill", "wrench.and.screwdriver.fill",
        "gearshape.fill", "star.fill", "heart.fill", "bolt.fill", "flame.fill", "briefcase.fill",
        "gamecontroller.fill", "paintbrush.fill", "camera.fill", "clock.fill", "cloud.sun.fill", "cpu",
        "calendar", "house.fill", "cart.fill", "book.fill", "leaf.fill",
    ]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), alignment: .leading, spacing: 4) {
            ForEach(Self.symbols, id: \.self) { symbol in
                Button { onSelect(symbol) } label: {
                    Image(systemName: symbol)
                        .frame(width: 28, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(selected == symbol ? 0.35 : 0.06)))
                }
                .buttonStyle(.plain)
                .help(symbol)
            }
        }
    }
}
