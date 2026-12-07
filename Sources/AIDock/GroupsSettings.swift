import AIDockCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State of the Groups page. Every change is saved immediately; the panel picks it up the next time it opens.
@MainActor
@Observable
final class GroupsModel {
    enum AddMode: String, CaseIterable, Identifiable {
        case apps = "Apps", widgets = "Widgets"
        var id: String { rawValue }
    }

    var groups: [DockGroup]
    var selectedID: UUID?
    var addMode: AddMode = .apps
    var search = ""
    /// Filters the app grid by automatic suggestion; nil = all.
    var suggestion: AppCategory?
    var installed: [AppDescriptor] = []
    var suggestions: [GroupSuggestion] = []
    /// Used to redraw buttons after adding to the Dock.
    var dockRevision = 0
    /// The item the dragged item is hovering over (reorder highlight).
    var dropTarget: GroupItem?
    /// The shelf box the dragged item is hovering over.
    var shelfTarget: UUID?
    /// Whether the appearance/main icon editor is open.
    var showAppearance = false
    /// The main AIDock item is selected (instead of a group).
    var mainSelected = false
    var editorTab: EditorTab = .content
    /// App paths in the real Dock (for the preview, in order).
    var dockPaths: [String] = []

    enum EditorTab: String, CaseIterable, Identifiable {
        case content = "Content", appearance = "Appearance"
        var id: String { rawValue }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var suggestionCache: [String: AppCategory] = [:]
    @ObservationIgnored private var iconCache: [String: NSImage] = [:]

    @ObservationIgnored private var defaultsToken: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        groups = GroupStorage.load(from: defaults)
        selectedID = groups.first?.id
        // The panel also changes groups (adding apps, reordering, renaming). If the stale in-memory list were
        // saved while Settings is open, those changes would be lost: watch the list on disk.
        defaultsToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFromDisk() }
        }
    }

    /// If the group list on disk differs from the one in memory, take it (selection is kept).
    private func syncFromDisk() {
        let stored = GroupStorage.load(from: defaults)
        guard stored != groups else { return }
        groups = stored
        if selectedID == nil || !groups.contains(where: { $0.id == selectedID }) { selectedID = groups.first?.id }
        refreshSuggestions()
    }

    /// Current installed apps and saved groups, each time Settings opens.
    func reload() {
        groups = GroupStorage.load(from: defaults)
        if selectedID == nil || !groups.contains(where: { $0.id == selectedID }) { selectedID = groups.first?.id }
        AppCatalog.shared.reload()
        installed = AppCatalog.shared.selectableApps()
        suggestionCache = Dictionary(installed.map { ($0.bundleID, Categorizer.category(for: $0)) },
                                     uniquingKeysWith: { a, _ in a })
        refreshSuggestions()
        dockPaths = TileManager.DockEditor().paths
    }

    // MARK: - Dock

    var tiles: [DockTileItem] {
        _ = dockRevision
        return TileStorage.load(from: defaults)
    }

    func tile(for group: DockGroup) -> DockTileItem? {
        TileStorage.tile(for: .group(group.id), in: tiles)
    }

    /// Show/remove the group as a separate Dock icon (the Dock refreshes briefly).
    func setInDock(_ on: Bool) {
        guard let group = selected else { return }
        if on {
            DockCoordinator.shared?.addShowingErrors(.group(group.id))
        } else if let tile = tile(for: group) {
            DockCoordinator.shared?.remove(tile.id)
        }
        dockRevision += 1
        dockPaths = TileManager.DockEditor().paths
    }

    /// Change the selected group's Dock icon.
    func updateTile(_ change: (inout DockTileItem) -> Void) {
        guard let group = selected, var tile = tile(for: group) else { return }
        change(&tile)
        DockCoordinator.shared?.update(tile)
        dockRevision += 1
    }

    func moveInDock(by offset: Int) {
        guard let group = selected, let tile = tile(for: group) else { return }
        DockCoordinator.shared?.move(tile.id, by: offset)
        dockRevision += 1
        dockPaths = TileManager.DockEditor().paths
    }

    var showMain: Bool {
        _ = dockRevision
        return TileStorage.showMain(in: defaults)
    }

    func setShowMain(_ on: Bool) {
        DockCoordinator.shared?.setShowMain(on)
        dockRevision += 1
        dockPaths = TileManager.DockEditor().paths
    }

    var mainIcon: IconStyle {
        _ = dockRevision
        return TileStorage.mainIcon(in: defaults)
    }

    func updateMainIcon(_ change: (inout IconStyle) -> Void) {
        var style = mainIcon
        change(&style)
        if let coordinator = DockCoordinator.shared { coordinator.setMainIcon(style) } else { TileStorage.setMainIcon(style, in: defaults) }
        dockRevision += 1
    }

    func selectMain() {
        mainSelected = true
    }

    func select(_ group: DockGroup) {
        mainSelected = false
        selectedID = group.id
    }

    /// Which item a Dock path in the preview belongs to (main icon or a group).
    func owner(ofDockPath path: String) -> (main: Bool, group: DockGroup?)? {
        if path == Bundle.main.bundleURL.path.precomposedStringWithCanonicalMapping { return (true, nil) }
        for tile in tiles {
            guard case .group(let id) = tile.target,
                  let url = TileManager.existingBundle(for: tile),
                  url.path.precomposedStringWithCanonicalMapping == path else { continue }
            return (false, groups.first { $0.id == id })
        }
        return nil
    }

    var widgetStore: WidgetStore { DockCoordinator.shared?.widgets ?? WidgetStore() }

    private func refreshSuggestions() {
        suggestions = GroupSuggestions.make(apps: installed, groups: groups)
    }

    var selectedIndex: Int? { groups.firstIndex { $0.id == selectedID } }
    var selected: DockGroup? { selectedIndex.map { groups[$0] } }

    func suggestedCategory(_ app: AppDescriptor) -> AppCategory {
        suggestionCache[app.bundleID] ?? Categorizer.category(for: app)
    }

    var filteredApps: [AppDescriptor] {
        installed.filter { app in
            (search.isEmpty || app.name.localizedCaseInsensitiveContains(search))
                && (suggestion == nil || suggestedCategory(app) == suggestion)
        }
    }

    func app(for bundleID: String) -> AppDescriptor? {
        installed.first { $0.bundleID == bundleID }
    }

    func icon(for bundleID: String) -> NSImage? {
        if let cached = iconCache[bundleID] { return cached }
        guard let path = app(for: bundleID)?.path
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path else { return nil }
        let image = NSWorkspace.shared.icon(forFile: path)
        iconCache[bundleID] = image
        return image
    }

    func icons(for group: DockGroup, limit: Int = 4) -> [NSImage] {
        group.appBundleIDs.prefix(limit).compactMap { icon(for: $0) }
    }

    // MARK: - Editing

    private func save() {
        GroupStorage.save(groups, to: defaults)
        refreshSuggestions()
    }

    private func mutateSelected(_ change: (inout DockGroup) -> Void) {
        guard let id = selectedID else { return }
        mutate(id, change)
    }

    private func mutate(_ id: UUID, _ change: (inout DockGroup) -> Void) {
        syncFromDisk()
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        change(&groups[index])
        save()
        syncDockTile(groups[index])
    }

    /// If the group is a separate Dock icon, the icon follows the group (apps, theme colors).
    private func syncDockTile(_ group: DockGroup) {
        guard let tile = TileStorage.tile(for: .group(group.id), in: TileStorage.load(from: defaults)) else { return }
        var updated = tile
        updated.icon = updated.icon.matching(group.effectiveAppearance.theme)
        DockCoordinator.shared?.update(updated)
    }

    /// Placeholder ID of the "New group" box (drop target).
    static let newBoxID = UUID(uuidString: "00000000-0000-0000-0000-00000000B0B0")!

    /// Item dropped on a shelf box: "app:<bundle>" adds, "group:<uuid>" reorders. An app dropped on the new box creates a new group.
    func handleShelfDrop(_ payload: String, onto groupID: UUID) {
        syncFromDisk()
        if payload.hasPrefix("app:") {
            let item = GroupItem.app(bundleID: String(payload.dropFirst(4)))
            if groupID == Self.newBoxID {
                var group = DockGroup(name: L("New Group %ld", groups.count + 1))
                group.add(item)
                groups.append(group)
                save()
                select(group)
            } else if let group = groups.first(where: { $0.id == groupID }) {
                mutate(groupID) { $0.add(item) }
                select(group)
            }
        } else if payload.hasPrefix("group:"), let from = UUID(uuidString: String(payload.dropFirst(6))),
                  from != groupID,
                  let fromIndex = groups.firstIndex(where: { $0.id == from }),
                  let toIndex = groups.firstIndex(where: { $0.id == groupID }) {
            let moved = groups.remove(at: fromIndex)
            groups.insert(moved, at: toIndex)
            save()
        }
    }

    /// Usage of the AI apps in the group: "Claude 32% · 42%" (session · weekly). nil if there is no data.
    func usageLine(for group: DockGroup) -> String? {
        for id in group.appBundleIDs {
            guard let provider = PanelController.providerID(for: id),
                  let snapshot = DockCoordinator.shared?.usageSnapshot(for: provider),
                  !snapshot.windows.isEmpty else { continue }
            let name = app(for: id)?.name ?? provider.capitalized
            return name + " " + snapshot.windows.map { L("%ld%%", UsageText.percent($0.usedFraction)) }.joined(separator: " · ")
        }
        return nil
    }

    /// How many groups an app is in (for the badge in the pool).
    func groupCount(containing bundleID: String) -> Int {
        groups.filter { $0.items.contains(.app(bundleID: bundleID)) }.count
    }

    func addGroup() {
        syncFromDisk()
        let group = DockGroup(name: L("New Group %ld", groups.count + 1))
        groups.append(group)
        selectedID = group.id
        save()
    }

    func create(from suggestion: GroupSuggestion) {
        syncFromDisk()
        let group = suggestion.makeGroup()
        groups.append(group)
        selectedID = group.id
        save()
    }

    /// Permanent deletion: asks for confirmation. If the group is a separate Dock icon, that is removed too.
    func deleteSelected() {
        guard let index = selectedIndex else { return }
        let group = groups[index]
        let alert = NSAlert()
        alert.messageText = L("Delete the group \"%@\"?", group.name)
        alert.informativeText = L("The group's %ld items and its settings will be deleted; the apps themselves are not touched. This cannot be undone.", group.items.count)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("Delete"))
        alert.addButton(withTitle: L("Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let tile = TileStorage.tile(for: .group(group.id), in: TileStorage.load(from: defaults)) {
            DockCoordinator.shared?.remove(tile.id)
        }
        // The list may have changed while the confirmation was open: find it by ID in the current list.
        syncFromDisk()
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups.remove(at: index)
        selectedID = groups.isEmpty ? nil : groups[min(index, groups.count - 1)].id
        save()
    }

    func moveSelected(by offset: Int) {
        syncFromDisk()
        guard let index = selectedIndex, groups.indices.contains(index + offset) else { return }
        groups.swapAt(index, index + offset)
        save()
    }

    func rename(_ name: String) { mutateSelected { $0.name = name } }
    func setSymbol(_ symbol: String) { mutateSelected { $0.symbol = symbol } }
    func add(_ item: GroupItem) { mutateSelected { $0.add(item) } }
    func remove(_ item: GroupItem) { mutateSelected { $0.remove(item) } }
    func moveItem(_ item: GroupItem, to target: GroupItem) { mutateSelected { $0.moveItem(item, to: target) } }
    func setLayout(_ layout: PanelLayout) { mutateSelected { $0.layout = layout } }

    func setTheme(_ id: String) {
        mutateSelected { group in
            var appearance = group.effectiveAppearance
            appearance.themeID = id
            group.appearance = appearance
        }
    }

    func setGlass(_ value: Double) {
        mutateSelected { group in
            var appearance = group.effectiveAppearance
            appearance.glass = value
            group.appearance = appearance
        }
    }

    func toggle(_ item: GroupItem) {
        if contains(item) { remove(item) } else { add(item) }
    }

    func contains(_ item: GroupItem) -> Bool { selected?.items.contains(item) ?? false }

    /// Adds all filtered apps to the group.
    func addAllFiltered() {
        mutateSelected { group in
            for app in filteredApps { group.add(.app(bundleID: app.bundleID)) }
        }
    }
}

// MARK: - Page

/// Groups page: a Dock-like group shelf on top, the selected group's content in the middle, a wide app area below.
/// The shelf is independent of the real Dock; you drag apps from below onto the shelf to group them, then add the group to the Dock.
struct GroupsSettingsTab: View {
    let model: GroupsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupShelf(model: model)
            SelectedBar(model: model)
            AppPool(model: model)
        }
    }
}

// MARK: Top: Dock-like group shelf

private struct GroupShelf: View {
    let model: GroupsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Dock preview · drop the apps below onto the boxes, drag the boxes to reorder"))
                .font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 14) {
                    ShelfMainBox(model: model)
                    Divider().frame(height: 60)
                    ForEach(model.groups) { group in
                        ShelfBox(model: model, group: group)
                    }
                    ShelfNewBox(model: model)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .frame(minWidth: 520)
            }
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.18)))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            )
        }
    }
}

private struct ShelfMainBox: View {
    let model: GroupsModel

    var body: some View {
        let selected = model.mainSelected
        VStack(spacing: 3) {
            if let image = IconRenderer.image(IconView(style: model.mainIcon), scale: 2) {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 56, height: 56)
            }
            Text("AIDock").font(.system(size: 10)).lineLimit(1) // l10n-ignore: brand/unit/AX title, same in every language
            Circle().fill(selected ? Color.accentColor : .clear).frame(width: 5, height: 5)
            Color.clear.frame(height: 18)
        }
        .frame(width: 72)
        .contentShape(Rectangle())
        .onTapGesture { model.selectMain() }
        .help(L("AIDock — the main panel showing all groups"))
    }
}

private struct ShelfBox: View {
    let model: GroupsModel
    let group: DockGroup

    private var dockIcon: NSImage? {
        if let tile = model.tile(for: group) {
            return IconRenderer.image(TileIcons.view(for: tile, groups: model.groups, widgets: model.widgetStore), scale: 2)
        }
        var style = IconStyle.defaultFor(group: group)
        style.kind = .appGrid
        style = style.matching(group.effectiveAppearance.theme)
        return IconRenderer.image(IconView(style: style, appIcons: TileIcons.appIcons(for: group)), scale: 2)
    }

    var body: some View {
        let selected = !model.mainSelected && group.id == model.selectedID
        let targeted = model.shelfTarget == group.id
        let inDock = model.tile(for: group) != nil
        VStack(spacing: 3) {
            Group {
                if let image = dockIcon {
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: 56, height: 56)
                } else {
                    GroupGlyph(group: group, icons: [], size: 56)
                }
            }
            .scaleEffect(targeted ? 1.18 : 1)
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: targeted ? 2.5 : 0))
            .opacity(inDock ? 1 : 0.8)
            Text(group.name).font(.system(size: 10)).lineLimit(1)
            if let usage = model.usageLine(for: group) {
                Text(usage).font(.system(size: 9, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Circle().fill(selected ? Color.accentColor : .clear).frame(width: 5, height: 5)
            Button {
                model.select(group)
                model.setInDock(!inDock)
            } label: {
                Text(inDock ? L("In Dock ✓") : L("Add to Dock"))
                    .font(.system(size: 9, weight: .medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(inDock ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .help(inDock ? L("Remove from Dock") : L("Adds this group to the Dock as a separate icon (the Dock refreshes briefly)"))
        }
        .frame(width: 84)
        .animation(.easeOut(duration: 0.12), value: targeted)
        .contentShape(Rectangle())
        .onTapGesture { model.select(group) }
        .onDrag { NSItemProvider(object: "group:\(group.id.uuidString)" as NSString) }
        .onDrop(of: [.plainText], delegate: ShelfDropDelegate(model: model, groupID: group.id))
        .contextMenu {
            Button(L("Move Left")) { model.select(group); model.moveSelected(by: -1) }
            Button(L("Move Right")) { model.select(group); model.moveSelected(by: 1) }
            Divider()
            Button(L("Delete…")) { model.select(group); model.deleteSelected() }
        }
        .help(L("%@ · Apps: %ld", group.name, group.appBundleIDs.count))
        .accessibilityLabel(L("%@, apps: %ld", group.name, group.appBundleIDs.count))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// New group box: click for an empty group; drop an app on it for a group with that app.
private struct ShelfNewBox: View {
    let model: GroupsModel

    var body: some View {
        let targeted = model.shelfTarget == GroupsModel.newBoxID
        VStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.6),
                              style: StrokeStyle(lineWidth: targeted ? 2.5 : 1.2, dash: [4, 3]))
                .frame(width: 56, height: 56)
                .overlay(Image(systemName: "plus").font(.system(size: 20)).foregroundStyle(.secondary))
            Text(L("New group")).font(.system(size: 10)).foregroundStyle(.secondary)
            Circle().fill(.clear).frame(width: 5, height: 5)
            Color.clear.frame(height: 18)
        }
        .frame(width: 72)
        .contentShape(Rectangle())
        .onTapGesture { model.addGroup() }
        .onDrop(of: [.plainText], delegate: ShelfDropDelegate(model: model, groupID: GroupsModel.newBoxID))
    }
}

private struct ShelfDropDelegate: DropDelegate {
    let model: GroupsModel
    let groupID: UUID

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.plainText]) }
    func dropEntered(info: DropInfo) { model.shelfTarget = groupID }
    func dropExited(info: DropInfo) { if model.shelfTarget == groupID { model.shelfTarget = nil } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        model.shelfTarget = nil
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let model = model
        let groupID = groupID
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            let payload = (object as? NSString).map(String.init)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let payload { model.handleShelfDrop(payload, onto: groupID) }
                }
            }
        }
        return true
    }
}

// MARK: Middle: selected group

private struct SelectedBar: View {
    let model: GroupsModel

    var body: some View {
        if model.mainSelected {
            HStack {
                Text(L("AIDock main icon")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(L("Edit…")) { model.showAppearance = true }
                    .popover(isPresented: Binding(get: { model.showAppearance }, set: { model.showAppearance = $0 })) {
                        MainItemEditor(model: model).padding(16).frame(width: 520, height: 340)
                    }
            }
        } else if let group = model.selected {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(DockGroup.symbolChoices, id: \.self) { symbol in
                            Button { model.setSymbol(symbol) } label: { Label(symbol, systemImage: symbol) }
                        }
                    } label: { Image(systemName: group.symbol) }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L("Group symbol"))
                    TextField(L("Group name"), text: Binding(get: { group.name }, set: { model.rename($0) }))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: 260)
                    Spacer()
                    Menu {
                        ForEach(WidgetKind.allCases) { kind in
                            let item = GroupItem.widget(kind)
                            Button { model.toggle(item) } label: {
                                Label(kind.title, systemImage: model.contains(item) ? "checkmark" : kind.symbolName)
                            }
                        }
                    } label: { Label(L("Widget"), systemImage: "square.stack") }
                    .fixedSize()
                    Button { model.showAppearance = true } label: { Label(L("Appearance and icon"), systemImage: "paintpalette") }
                        .popover(isPresented: Binding(get: { model.showAppearance }, set: { model.showAppearance = $0 })) {
                            HStack(alignment: .top, spacing: 18) {
                                GroupPreviewColumn(model: model, group: group).frame(width: 224)
                                DockIconSection(model: model, group: group).frame(width: 300, alignment: .topLeading)
                            }
                            .padding(16)
                        }
                    Button { model.deleteSelected() } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help(L("Delete group"))
                }
                ItemsStrip(model: model, group: group)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
        } else {
            Text(L("Drag an app from below onto the shelf, or click the \"New group\" box."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60)
        }
    }
}

/// Items in the group, in one row; drag to reorder, right-click to remove.
private struct ItemsStrip: View {
    let model: GroupsModel
    let group: DockGroup

    var body: some View {
        if group.items.isEmpty {
            Text(L("The group is empty. Drag apps from below."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.tertiary))
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(group.items) { item in
                        ItemCell(model: model, item: item)
                            .onDrag { NSItemProvider(object: item.id as NSString) }
                            .onDrop(of: [.plainText], delegate: ItemDropDelegate(model: model, target: item, items: group.items))
                    }
                }
            }
        }
    }
}

// MARK: Bottom: all apps (wide area)

private struct AppPool: View {
    let model: GroupsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(L("All apps")).font(.system(size: 12, weight: .semibold))
                Text("\(model.filteredApps.count)").font(.caption).foregroundStyle(.secondary)
                TextField(L("Search apps"), text: Binding(get: { model.search }, set: { model.search = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Picker("", selection: Binding(get: { model.suggestion }, set: { model.suggestion = $0 })) {
                    Text(L("All")).tag(AppCategory?.none)
                    ForEach(AppCategory.allCases) { Label($0.title, systemImage: $0.symbolName).tag(AppCategory?.some($0)) }
                }
                .labelsHidden()
                .frame(width: 150)
                Spacer()
                if !model.suggestions.isEmpty {
                    Menu {
                        ForEach(model.suggestions) { suggestion in
                            Button { model.create(from: suggestion) } label: {
                                Label("\(suggestion.name) (\(suggestion.bundleIDs.count))", systemImage: suggestion.symbol)
                            }
                        }
                    } label: { Label(L("Suggestions"), systemImage: "wand.and.stars") }
                    .fixedSize()
                    .help(L("Automatic group suggestions from installed apps"))
                }
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84, maximum: 96), spacing: 6)], spacing: 10) {
                    ForEach(model.filteredApps) { app in
                        AppPoolCell(model: model, app: app)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(10)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

private struct AppPoolCell: View {
    let model: GroupsModel
    let app: AppDescriptor

    var body: some View {
        let item = GroupItem.app(bundleID: app.bundleID)
        let added = model.contains(item)
        let count = model.groupCount(containing: app.bundleID)
        VStack(spacing: 3) {
            ZStack(alignment: .topTrailing) {
                if let icon = model.icon(for: app.bundleID) {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 44, height: 44)
                }
                if added {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, Color.accentColor)
                        .offset(x: 5, y: -4)
                } else if count > 0 {
                    Text("\(count)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 4).background(Capsule().fill(Color.secondary)).offset(x: 5, y: -4)
                }
            }
            Text(app.name).font(.system(size: 10.5)).lineLimit(1)
        }
        .frame(width: 84)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(added ? Color.accentColor.opacity(0.12) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { if !model.mainSelected { model.toggle(item) } }
        .onDrag { NSItemProvider(object: "app:\(app.bundleID)" as NSString) }
        .help(L("%@ — drag onto the shelf or click to add to the selected group (%@)", app.name, model.suggestedCategory(app).title))
        .accessibilityLabel(added ? L("%@, in group", app.name) : app.name)
    }
}

/// The group's small icon: the first four apps on a theme-colored background (or the group symbol if none).
private struct GroupGlyph: View {
    let group: DockGroup
    let icons: [NSImage]
    let size: CGFloat

    var body: some View {
        let theme = group.effectiveAppearance.theme
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(theme.isSystem
                      ? AnyShapeStyle(Color.primary.opacity(0.10))
                      : AnyShapeStyle(LinearGradient(colors: [Color(hex: theme.topColor ?? "808080") ?? .gray,
                                                              Color(hex: theme.bottomColor ?? "808080") ?? .gray],
                                                     startPoint: .top, endPoint: .bottom)))
            Image(systemName: group.symbol).font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(theme.isSystem ? Color.secondary : (Color(hex: theme.glyphColor) ?? .white))
        }
        .frame(width: size, height: size)
    }
}

// MARK: Middle: group content and adding

/// Group content: grid of items in the group and adding apps/widgets.
struct GroupContentEditor: View {
    let model: GroupsModel
    let group: DockGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("In this group · drag to reorder, right-click to remove"))
                    .font(.caption).foregroundStyle(.secondary)
                ItemsGrid(model: model, group: group)
            }

            Divider()

            Text(L("Add widget")).font(.caption).foregroundStyle(.secondary)
            WidgetPicker(model: model)
        }
    }
}

/// Items in the group as an icon grid; reorder with drag and drop.
private struct ItemsGrid: View {
    let model: GroupsModel
    let group: DockGroup

    var body: some View {
        if group.items.isEmpty {
            Text(L("The group is empty. Drag apps from the left or add widgets below."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 70)
                .background(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.tertiary))
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 70, maximum: 80), spacing: 6)], alignment: .leading, spacing: 8) {
                ForEach(group.items) { item in
                    ItemCell(model: model, item: item)
                        .onDrag { NSItemProvider(object: item.id as NSString) }
                        .onDrop(of: [.plainText], delegate: ItemDropDelegate(model: model, target: item, items: group.items))
                }
            }
        }
    }
}

private struct ItemCell: View {
    let model: GroupsModel
    let item: GroupItem

    var body: some View {
        VStack(spacing: 4) {
            switch item {
            case .app(let id):
                if let icon = model.icon(for: id) {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 40, height: 40)
                } else {
                    Image(systemName: "questionmark.app").font(.system(size: 28)).frame(width: 40, height: 40)
                }
                Text(model.app(for: id)?.name ?? L("Not installed")).font(.system(size: 10.5)).lineLimit(1)
            case .widget(let kind):
                Image(systemName: kind.symbolName)
                    .font(.system(size: 18))
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.08)))
                Text(kind.title).font(.system(size: 10.5)).lineLimit(1)
            }
        }
        .frame(width: 70)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(model.dropTarget == item ? Color.accentColor.opacity(0.18) : .clear))
        .contentShape(Rectangle())
        .contextMenu {
            Button(L("Remove from Group")) { model.remove(item) }
        }
    }
}

private struct ItemDropDelegate: DropDelegate {
    let model: GroupsModel
    let target: GroupItem
    let items: [GroupItem]

    func dropEntered(info: DropInfo) { model.dropTarget = target }
    func dropExited(info: DropInfo) { if model.dropTarget == target { model.dropTarget = nil } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        model.dropTarget = nil
        guard let provider = info.itemProviders(for: [.plainText]).first else { return false }
        let items = items
        let target = target
        let model = model
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            let id = (object as? NSString).map(String.init)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let id, let item = items.first(where: { $0.id == id }) { model.moveItem(item, to: target) }
                    else if let id, id.hasPrefix("app:") { model.add(.app(bundleID: String(id.dropFirst(4)))) }
                }
            }
        }
        return true
    }
}

private struct WidgetPicker: View {
    let model: GroupsModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(WidgetKind.allCases) { kind in
                let item = GroupItem.widget(kind)
                let added = model.contains(item)
                Button { model.toggle(item) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: kind.symbolName).frame(width: 22)
                        Text(kind.title).font(.system(size: 12)).lineLimit(1)
                        Spacer()
                        Image(systemName: added ? "checkmark.circle.fill" : "plus.circle")
                            .foregroundStyle(added ? Color.accentColor : .secondary)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9).fill(added ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: Right: preview, theme, layout

struct GroupPreviewColumn: View {
    let model: GroupsModel
    let group: DockGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Preview · how it looks in the panel")).font(.caption).foregroundStyle(.secondary)
            GroupPanelPreview(model: model, group: group)

            Text(L("Theme")).font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 6), count: 6), spacing: 6) {
                ForEach(PanelTheme.presets) { theme in
                    let selected = group.effectiveAppearance.themeID == theme.id
                    Button { model.setTheme(theme.id) } label: {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(theme.isSystem
                                  ? AnyShapeStyle(.regularMaterial)
                                  : AnyShapeStyle(LinearGradient(colors: [Color(hex: theme.topColor ?? "808080") ?? .gray,
                                                                          Color(hex: theme.bottomColor ?? "808080") ?? .gray],
                                                                 startPoint: .top, endPoint: .bottom)))
                            .frame(width: 30, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help(theme.name)
                    .accessibilityLabel(L("%@ theme", theme.name))
                }
            }
            HStack(spacing: 6) {
                Text(L("Glass")).font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(get: { group.effectiveAppearance.glass }, set: { model.setGlass($0) }), in: 0...1)
                    .controlSize(.small)
                    .disabled(group.effectiveAppearance.theme.isSystem)
            }
            Text(L("Layout")).font(.caption).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { group.effectiveLayout }, set: { model.setLayout($0) })) {
                ForEach(PanelLayout.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            Spacer(minLength: 0)
        }
    }
}

/// A scaled-down, themed preview of the panel: header, apps by layout, widget strips.
private struct GroupPanelPreview: View {
    let model: GroupsModel
    let group: DockGroup

    private var appearance: GroupAppearance { group.effectiveAppearance }
    private var theme: PanelTheme { appearance.theme }
    private var textColor: Color {
        theme.isSystem ? .primary : (theme.isDark ? .white : (Color(hex: "1F2937") ?? .black))
    }

    var body: some View {
        let ids = group.appBundleIDs
        let layout = group.effectiveLayout
        let shown = Array(ids.prefix(layout == .grid ? 6 : 4))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: group.symbol).font(.system(size: 10, weight: .semibold))
                Text(group.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Spacer()
                Image(systemName: "ellipsis").font(.system(size: 10)).opacity(0.6)
            }
            .foregroundStyle(textColor.opacity(0.85))

            if shown.isEmpty && group.widgets.isEmpty {
                Text(L("Empty group")).font(.system(size: 10)).foregroundStyle(textColor.opacity(0.6))
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            switch layout {
            case .list:
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(shown, id: \.self) { id in
                        HStack(spacing: 6) {
                            appIcon(id, size: 18)
                            Text(model.app(for: id)?.name ?? id).font(.system(size: 10)).lineLimit(1)
                                .foregroundStyle(textColor)
                        }
                    }
                }
            case .grid, .large:
                let size: CGFloat = layout == .large ? 38 : 28
                let columns = layout == .large ? 2 : 3
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                    ForEach(shown, id: \.self) { id in
                        VStack(spacing: 2) {
                            appIcon(id, size: size)
                            Text(model.app(for: id)?.name ?? "").font(.system(size: 9)).lineLimit(1)
                                .foregroundStyle(textColor.opacity(0.85))
                        }
                    }
                }
            }
            if ids.count > shown.count {
                Text(L("+%ld more apps", ids.count - shown.count)).font(.system(size: 9)).foregroundStyle(textColor.opacity(0.6))
            }
            ForEach(group.widgets.prefix(3)) { kind in
                HStack(spacing: 6) {
                    Image(systemName: kind.symbolName).font(.system(size: 10))
                    Text(kind.title).font(.system(size: 10))
                    Spacer()
                }
                .foregroundStyle(textColor.opacity(0.9))
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 7).fill(textColor.opacity(0.08)))
            }
        }
        .padding(10)
        .frame(width: 224, alignment: .topLeading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)
                if let top = theme.topColor, let bottom = theme.bottomColor {
                    // The Settings window has no desktop behind it; at least 55% so the color stays readable.
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(LinearGradient(colors: [Color(hex: top) ?? .gray, Color(hex: bottom) ?? .gray],
                                             startPoint: .top, endPoint: .bottom))
                        .opacity(max(0.55, appearance.tintOpacity))
                }
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }

    @ViewBuilder private func appIcon(_ id: String, size: CGFloat) -> some View {
        if let icon = model.icon(for: id) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.22).fill(textColor.opacity(0.15)).frame(width: size, height: size)
        }
    }
}

/// "Add to Dock" / "In Dock" button: makes the group a separate Dock icon.
private struct DockButton: View {
    let target: TileTarget
    let model: GroupsModel

    var body: some View {
        let _ = model.dockRevision
        let inDock = TileStorage.tile(for: target, in: TileStorage.load(from: .standard)) != nil
        Button {
            guard !inDock else { return }
            DockCoordinator.shared?.addShowingErrors(target)
            model.dockRevision += 1
        } label: {
            Label(inDock ? L("In Dock") : L("Add to Dock"), systemImage: inDock ? "checkmark" : "dock.arrow.down.rectangle")
        }
        .controlSize(.small)
        .disabled(inDock)
        .help(inDock ? L("Design its icon on the Dock page") : L("Adds it to the Dock as a separate icon (the Dock refreshes briefly)"))
    }
}
