import AIDockCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Panel root: group tabs plus the selected group's apps and widgets.
struct RootPanelView: View {
    let model: PanelModel
    let store: UsageStore
    let widgets: WidgetStore
    let actions: PanelActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                if model.isRenaming {
                    RenameField(model: model, onCommit: actions.commitRename)
                } else if model.showsTabs {
                    ForEach(model.groups) { group in
                        GroupTab(group: group, isSelected: group.id == model.selectedGroup?.id) {
                            actions.selectGroup(group.id)
                        }
                    }
                } else if let group = model.selectedGroup {
                    Label(group.name, systemImage: group.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
                Spacer(minLength: 12)
                if let group = model.selectedGroup, !model.tiles.isEmpty {
                    LayoutSwitcher(current: group.effectiveLayout, onSelect: actions.setLayout)
                }
                Button(action: actions.showMenu) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Group menu"))
                .accessibilityLabel(L("Group menu"))
            }

            if let group = model.selectedGroup {
                Group {
                if group.items.isEmpty {
                    emptyState(L("This group is empty. Drag an app here or add one."), button: L("Add Apps…"), action: actions.addApps)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        if !model.tiles.isEmpty {
                            AppGrid(model: model, store: store, actions: actions)
                        }
                        if !group.widgets.isEmpty {
                            WidgetCards(kinds: group.widgets, store: widgets)
                        }
                    }
                }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .overlay(Text(L("Drop to add to group")).font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(.regularMaterial)), alignment: .bottom)
                        .opacity(model.isDropTarget && model.dropTargetID == nil ? 1 : 0)
                        .allowsHitTesting(false)
                )
                .onDrop(of: [.fileURL], isTargeted: Binding(get: { model.isDropTarget }, set: { model.isDropTarget = $0 })) { providers in
                    PanelDrag.loadFileURLs(providers) { urls in
                        let apps = urls.filter(PanelDrag.isApp)
                        if !apps.isEmpty { actions.dropApps(apps, nil) }
                    }
                    return true
                }
            } else if !model.showsTabs {
                emptyState(L("This item's group has been deleted."), button: L("Settings…"), action: actions.settings)
            } else {
                emptyState(L("No groups yet. Create a group and add apps to it."),
                           button: L("Create Group"), action: actions.newGroup)
            }
        }
        .padding(10)
        .frame(minWidth: 280, alignment: .leading)
        .fixedSize()
        .scaleEffect(model.isShown ? 1 : 0.96)
        .opacity(model.isShown ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: PanelController.animationDuration), value: model.isShown)
    }

    private func emptyState(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
                .controlSize(.small)
        }
        .frame(width: 280)
        .padding(.vertical, 16)
    }
}

private struct GroupTab: View {
    let group: DockGroup
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: group.symbol).font(.system(size: 11, weight: .semibold))
                Text(group.name).font(.system(size: 12, weight: isSelected ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .background(Capsule().fill(Color.primary.opacity(isSelected ? 0.12 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Actions sent from the panel to the controller.
struct PanelActions {
    var open: (AppTile) -> Void = { _ in }
    var openDetail: (AppTile, TileDetail) -> Void = { _, _ in }
    var removeFromGroup: (AppTile) -> Void = { _ in }
    var selectGroup: (UUID) -> Void = { _ in }
    var reveal: (AppTile) -> Void = { _ in }
    var quit: (AppTile) -> Void = { _ in }
    var settings: () -> Void = {}
    var showMenu: () -> Void = {}
    var setLayout: (PanelLayout) -> Void = { _ in }
    var addApps: () -> Void = {}
    var newGroup: () -> Void = {}
    var commitRename: (String?) -> Void = { _ in }
    /// Apps dropped from outside; second value: the app to insert them before.
    var dropApps: ([URL], String?) -> Void = { _, _ in }
    /// Non-app files dropped onto an app: open them with it.
    var openFiles: ([URL], AppTile) -> Void = { _, _ in }
    /// Reordering by dragging inside the panel.
    var moveApp: (String, String) -> Void = { _, _ in }
    /// A drag started inside the panel (the panel gets pinned).
    var beginDrag: () -> Void = {}
}

/// Text carried by an in-panel drag: "aidock-app:<bundle ID>".
@MainActor
enum PanelDrag {
    nonisolated static let prefix = "aidock-app:"

    static func provider(for tile: AppTile) -> NSItemProvider {
        NSItemProvider(object: (prefix + tile.bundleID) as NSString)
    }

    /// Returns the file URLs from the providers on the main thread.
    static func loadFileURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let collector = URLCollector()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    collector.add(url)
                } else if let url = item as? URL {
                    collector.add(url)
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = collector.urls
            MainActor.assumeIsolated { completion(urls) }
        }
    }

    static func loadInternalID(_ providers: [NSItemProvider], completion: @escaping @MainActor (String?) -> Void) {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            completion(nil); return
        }
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            let text = (object as? NSString).map(String.init)
            let p = PanelDrag.prefix
            let id = text.flatMap { $0.hasPrefix(p) ? String($0.dropFirst(p.count)) : nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(id) } }
        }
    }

    nonisolated static func isApp(_ url: URL) -> Bool { url.pathExtension == "app" }
}

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []
    func add(_ url: URL) { lock.lock(); storage.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return storage }
}

/// Dropping onto a tile: in-panel reordering, adding apps, or opening files with that app.
private struct TileDropDelegate: DropDelegate {
    let tile: AppTile
    let model: PanelModel
    let actions: PanelActions

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL, .plainText])
    }

    func dropEntered(info: DropInfo) { model.dropTargetID = tile.id }

    func dropExited(info: DropInfo) {
        if model.dropTargetID == tile.id { model.dropTargetID = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: info.hasItemsConforming(to: [.fileURL]) ? .copy : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        model.dropTargetID = nil
        model.isDropTarget = false
        if info.hasItemsConforming(to: [.fileURL]) {
            let target = tile
            PanelDrag.loadFileURLs(info.itemProviders(for: [.fileURL])) { urls in
                let apps = urls.filter(PanelDrag.isApp)
                let files = urls.filter { !PanelDrag.isApp($0) }
                if !apps.isEmpty { actions.dropApps(apps, target.bundleID) }
                if !files.isEmpty { actions.openFiles(files, target) }
            }
            return true
        }
        let target = tile.bundleID
        PanelDrag.loadInternalID(info.itemProviders(for: [.plainText])) { id in
            if let id { actions.moveApp(id, target) }
        }
        return true
    }
}

/// The target tile's outline during a drop.
private struct DropHighlight: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content.overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(active ? 1 : 0)
        )
    }
}

/// In-place group rename in the panel. Return saves; leaving it empty cancels.
private struct RenameField: View {
    let model: PanelModel
    let onCommit: (String?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TextField(L("Group name"), text: Binding(get: { model.renameDraft }, set: { model.renameDraft = $0 }))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
            .frame(width: 180)
            .focused($focused)
            .onSubmit { onCommit(model.renameDraft) }
            .onAppear { focused = true }
    }
}

private struct LayoutSwitcher: View {
    let current: PanelLayout
    let onSelect: (PanelLayout) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(PanelLayout.allCases) { layout in
                Button { onSelect(layout) } label: {
                    Image(systemName: layout.symbolName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(layout == current ? Color.primary : Color.secondary)
                        .frame(width: 22, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(layout == current ? 0.12 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(layout.title)
                .accessibilityLabel(layout.title)
            }
        }
    }
}

private struct AppGrid: View {
    let model: PanelModel
    let store: UsageStore
    let actions: PanelActions

    private var layout: PanelLayout { model.selectedGroup?.effectiveLayout ?? .grid }

    var body: some View {
        let count = model.tiles.count
        let pages = layout.pageCount(for: count)
        let range = layout.range(page: model.page, count: count)
        VStack(spacing: 8) {
            content(Array(model.tiles[range]), columns: layout.columns(for: count))
            if pages > 1 {
                Pager(page: min(model.page, pages - 1), count: pages) { model.page = $0 }
            }
        }
    }

    @ViewBuilder private func content(_ tiles: [AppTile], columns: Int) -> some View {
        switch layout {
        case .list:
            VStack(spacing: 2) {
                ForEach(tiles) { tile in
                    AppRowView(tile: tile, snapshot: snapshot(tile), detail: model.details[tile.bundleID],
                               badge: model.badges[tile.bundleID], isHovered: model.hoveredTileID == tile.id,
                               onHover: hover(tile), actions: actions)
                        .modifier(draggable(tile))
                }
            }
            .frame(width: 320)
        case .grid, .large:
            let width: CGFloat = layout == .large ? 132 : 112
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 6, alignment: .top), count: columns),
                      alignment: .leading, spacing: 6) {
                ForEach(tiles) { tile in
                    AppTileView(
                        tile: tile,
                        width: width,
                        iconSize: layout == .large ? 76 : 52,
                        snapshot: snapshot(tile),
                        detail: model.details[tile.bundleID],
                        badge: model.badges[tile.bundleID],
                        now: model.now,
                        isHovered: model.hoveredTileID == tile.id,
                        onHover: hover(tile),
                        actions: actions
                    )
                    .modifier(draggable(tile))
                }
            }
        }
    }

    private func draggable(_ tile: AppTile) -> TileDragModifier {
        TileDragModifier(tile: tile, model: model, actions: actions)
    }

    private func snapshot(_ tile: AppTile) -> UsageSnapshot? {
        tile.providerID.flatMap { store.snapshots[$0] }
    }

    private func hover(_ tile: AppTile) -> (Bool) -> Void {
        { inside in
            if inside { model.hoveredTileID = tile.id }
            else if model.hoveredTileID == tile.id { model.hoveredTileID = nil }
        }
    }
}

private struct TileDragModifier: ViewModifier {
    let tile: AppTile
    let model: PanelModel
    let actions: PanelActions

    func body(content: Content) -> some View {
        content
            .modifier(DropHighlight(active: model.dropTargetID == tile.id))
            .onDrag {
                actions.beginDrag()
                return PanelDrag.provider(for: tile)
            }
            .onDrop(of: [.fileURL, .plainText], delegate: TileDropDelegate(tile: tile, model: model, actions: actions))
    }
}

/// Page dots and arrows. Horizontal (trackpad) scrolling is handled in the controller.
private struct Pager: View {
    let page: Int
    let count: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button { onSelect(max(0, page - 1)) } label: { Image(systemName: "chevron.left") }
                .opacity(page > 0 ? 1 : 0.3)
            HStack(spacing: 5) {
                ForEach(0..<count, id: \.self) { i in
                    Circle()
                        .fill(i == page ? Color.primary : Color.primary.opacity(0.25))
                        .frame(width: 6, height: 6)
                        .onTapGesture { onSelect(i) }
                }
            }
            Button { onSelect(min(count - 1, page + 1)) } label: { Image(systemName: "chevron.right") }
                .opacity(page < count - 1 ? 1 : 0.3)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.secondary)
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("Page %ld of %ld", page + 1, count))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSelect(min(count - 1, page + 1))
            case .decrement: onSelect(max(0, page - 1))
            @unknown default: break
            }
        }
    }
}

/// A row in the list layout: icon, name, one-line detail, badge.
private struct AppRowView: View {
    let tile: AppTile
    let snapshot: UsageSnapshot?
    let detail: TileDetail?
    let badge: String?
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let actions: PanelActions

    private var subtitle: String? {
        if let window = snapshot?.windows.max(by: { $0.usedFraction < $1.usedFraction }) {
            return "\(L("%ld%%", UsageText.percent(window.usedFraction))) · \(window.label)"
        }
        switch detail {
        case .tab(let tab): return [tab.title, tab.tabCount.map { $0 == 1 ? L("1 tab") : L("%ld tabs", $0) }].compactMap { $0 }.joined(separator: " · ")
        case .message(let m): return "\(m.isFromMe ? L("You") : m.sender): \(m.text)"
        case .notice(let text, _): return text
        case nil: return nil
        }
    }

    var body: some View {
        Button { actions.open(tile) } label: {
            HStack(spacing: 10) {
                Image(nsImage: tile.icon).resizable().interpolation(.high).frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(tile.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        if tile.isRunning { Circle().fill(Color.primary.opacity(0.55)).frame(width: 4, height: 4) }
                    }
                    if let subtitle {
                        Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if let badge {
                    Text(badge).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).frame(minHeight: 18).background(Capsule().fill(Color.red))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(isHovered ? 0.10 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
        .contextMenu {
            Button(L("Open")) { actions.open(tile) }
            Button(L("Show in Finder")) { actions.reveal(tile) }
            if tile.isRunning { Button(L("Quit")) { actions.quit(tile) } }
            Divider()
            Button(L("Remove from Group")) { actions.removeFromGroup(tile) }
        }
        .accessibilityLabel([tile.name, subtitle].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct AppTileView: View {
    let tile: AppTile
    let width: CGFloat
    var iconSize: CGFloat = 52
    let snapshot: UsageSnapshot?
    let detail: TileDetail?
    let badge: String?
    let now: Date
    let isHovered: Bool
    let onHover: (Bool) -> Void
    let actions: PanelActions

    var body: some View {
        VStack(spacing: 5) {
            Button { actions.open(tile) } label: {
                VStack(spacing: 5) {
                    ZStack(alignment: .topTrailing) {
                        Image(nsImage: tile.icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: iconSize, height: iconSize)
                        if let badge {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 18, minHeight: 18)
                                .background(Capsule().fill(Color.red))
                                .offset(x: 6, y: -4)
                        }
                    }
                    HStack(spacing: 4) {
                        Text(tile.name)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if tile.isRunning {
                            Circle().fill(Color.primary.opacity(0.55)).frame(width: 4, height: 4)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            detailView
        }
        .frame(width: width - 8)
        .padding(.vertical, 8)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.10 : 0))
        )
        .onHover(perform: onHover)
        .contextMenu { contextMenu }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    /// Usage bars for apps with usage data; the tab or last message for browser/messaging apps.
    @ViewBuilder private var detailView: some View {
        if let snapshot {
            VStack(spacing: 5) {
                ForEach(snapshot.windows, id: \.self) { UsageBar(window: $0, now: now) }
            }
        } else if DetailReaders.supportsDetail(tile.bundleID) {
            detailLine.frame(height: 30, alignment: .top)
        }
    }

    @ViewBuilder private var detailLine: some View {
        switch detail {
        case .tab(let tab):
            Button { actions.openDetail(tile, .tab(tab)) } label: {
                VStack(spacing: 1) {
                    Text(tab.title).lineLimit(1)
                    Text([tab.host, tab.tabCount.map { $0 == 1 ? L("1 tab") : L("%ld tabs", $0) }].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 9.5))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .help(tab.url)
        case .message(let message):
            VStack(spacing: 1) {
                Text(message.isFromMe ? L("You → %@", message.sender) : message.sender)
                    .font(.system(size: 9.5, weight: .semibold)).lineLimit(1)
                Text(message.text).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .help("\(message.sender): \(message.text)\n\(message.date.formatted(date: .abbreviated, time: .shortened))")
        case .notice(let text, let url):
            Button { if url != nil { actions.openDetail(tile, .notice(text, settingsURL: url)) } } label: {
                Text(text).font(.system(size: 9.5)).foregroundStyle(.orange).lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .buttonStyle(.plain)
        case nil:
            if !tile.isRunning, DetailReaders.isBrowser(tile.bundleID), tile.bundleID != "org.mozilla.firefox" {
                note(L("Closed"))
            } else {
                Color.clear.frame(height: 1)
            }
        }
    }

    @ViewBuilder private var contextMenu: some View {
        Button(L("Open")) { actions.open(tile) }
        Button(L("Show in Finder")) { actions.reveal(tile) }
        if tile.isRunning { Button(L("Quit")) { actions.quit(tile) } }
        Divider()
        Button(L("Remove from Group")) { actions.removeFromGroup(tile) }
    }

    private var accessibilityText: String {
        var parts = [tile.name]
        if tile.isRunning { parts.append(L("running")) }
        if let badge { parts.append(L("%@ unread", badge)) }
        switch detail {
        case .tab(let tab): parts.append(L("active tab: %@", tab.title))
        case .message(let m): parts.append(L("last message, %@: %@", m.sender, m.text))
        case .notice(let text, _): parts.append(text)
        case nil: break
        }
        if let snapshot {
            parts.append(UsageText.accessibilityLabel(appName: "", windows: snapshot.windows, isRunning: false, isInstalled: true))
        }
        return parts.joined(separator: ", ")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 9.5)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
    }
}

struct UsageBar: View {
    let window: UsageWindow
    let now: Date

    private var fraction: Double { min(1, max(0, window.usedFraction)) }

    private var color: Color {
        if fraction >= AppSettings.Defaults.criticalThreshold { return Color(red: 1.00, green: 0.33, blue: 0.30) }
        if fraction >= AppSettings.Defaults.warningThreshold { return Color(red: 1.00, green: 0.70, blue: 0.15) }
        return Color(red: 0.25, green: 0.78, blue: 0.42)
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                Text(window.label).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 2)
                Text(L("%ld%%", UsageText.percent(fraction))).monospacedDigit()
            }
            .font(.system(size: 10))
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(color).frame(width: max(4, proxy.size.width * fraction))
                }
            }
            .frame(height: 4)
            if let resetsAt = window.resetsAt {
                Text(L("Resets in %@", UsageText.timeUntilReset(resetsAt, now: now)))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
            }
        }
    }
}
