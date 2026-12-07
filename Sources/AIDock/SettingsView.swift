import AIDockCore
import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

/// Settings pages (sidebar).
enum SettingsPage: String, CaseIterable, Identifiable {
    case dock, data, general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dock: L("Dock")
        case .data: L("Data sources")
        case .general: L("General")
        }
    }

    var symbol: String {
        switch self {
        case .dock: "dock.rectangle"
        case .data: "antenna.radiowaves.left.and.right"
        case .general: "gearshape"
        }
    }

    var subtitle: String {
        switch self {
        case .dock: L("Your groups and their icons in the Dock. A group can sit in the Dock with its own icon if you like.")
        case .data: L("Widget data and appearance: city, symbols, clock format.")
        case .general: L("How the panel opens, launch at login, and permissions.")
        }
    }
}

@MainActor
@Observable
final class SettingsNavigation {
    var page: SettingsPage? = .dock
}

/// Settings: sidebar on the left, selected page on the right. Every change is saved immediately.
struct SettingsView: View {
    let store: UsageStore
    let groups: GroupsModel
    let navigation: SettingsNavigation
    var widgetSettings = WidgetSettingsModel()
    var onSignIn: (String) -> Void = { _ in }
    var onRefreshUsageRing: () -> Void = {}

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { navigation.page }, set: { navigation.page = $0 })) {
                ForEach(SettingsPage.allCases) { page in
                    Label(page.title, systemImage: page.symbol).tag(page)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 220)
            .safeAreaInset(edge: .bottom) {
                Label(L("Changes are saved automatically"), systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        } detail: {
            let page = navigation.page ?? .dock
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title).font(.title2.weight(.semibold))
                    Text(page.subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Divider()
                content(page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(20)
        }
        .frame(minWidth: 1080, minHeight: 680)
    }

    @ViewBuilder private func content(_ page: SettingsPage) -> some View {
        switch page {
        case .dock: GroupsSettingsTab(model: groups)
        case .data: WidgetSettingsTab(model: widgetSettings)
        case .general: GeneralSettingsTab(onSignIn: { onSignIn("claude") }, onRefreshUsageRing: onRefreshUsageRing)
        }
    }
}

private struct GeneralSettingsTab: View {
    @AppStorage(AppSettings.Key.openDelay) private var openDelay = AppSettings.Defaults.openDelay
    @AppStorage(AppSettings.Key.closeDelay) private var closeDelay = AppSettings.Defaults.closeDelay
    @AppStorage(AppSettings.Key.openOnHover) private var openOnHover = true
    @AppStorage(AppSettings.Key.claudeUsageRing) private var claudeUsageRing = false
    var onSignIn: () -> Void = {}
    var onRefreshUsageRing: () -> Void = {}
    private let ringStatus = UsageRingStatus.shared

    var body: some View {
        Form {
            Section(L("Dock icons")) {
                Toggle(L("Usage ring on the Claude icon"), isOn: $claudeUsageRing)
                Text(L("Shows the fullest usage window as a ring on top of Claude's own Dock icon. Data is read from the claude.ai session you signed in to in AIDock, at most once every 3 minutes. Requires Accessibility permission."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if claudeUsageRing {
                    HStack {
                        Text(ringStatus.text)
                            .font(.caption)
                            .foregroundStyle(ringStatus.isError ? .red : .secondary)
                            .lineLimit(2)
                        Spacer()
                        Button(L("Refresh Now"), action: onRefreshUsageRing).controlSize(.small)
                        Button(L("Sign In to Claude…"), action: onSignIn).controlSize(.small)
                    }
                    AccessibilityStatusRow()
                }
            }
            Section(L("Opening the panel")) {
                Picker(L("Panel"), selection: $openOnHover) {
                    Text(L("On hover")).tag(true)
                    Text(L("Only on click")).tag(false)
                }
                .pickerStyle(.segmented)
                Text(openOnHover
                     ? L("The panel opens when you hold the pointer over the Dock icon; clicking pins it.")
                     : L("The panel opens only when you click the Dock icon. Hovering over the icon while dragging an app still opens it."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if openOnHover { AccessibilityStatusRow() }
                Stepper(value: $openDelay, in: 0...1000, step: 50) {
                    Text(L("Open delay: %ld ms", Int(openDelay)))
                }
                .disabled(!openOnHover)
                Stepper(value: $closeDelay, in: 0...1000, step: 50) {
                    Text(L("Close delay: %ld ms", Int(closeDelay)))
                }
            }
            Section(L("Startup")) {
                LaunchAtLoginRow()
            }
            Section(L("Permissions")) {
                Text(L("The last iMessage and WhatsApp message needs Full Disk Access, the browser tab needs Automation, and the calendar widget needs Calendar permission. Unread badges are read with Accessibility permission."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("Full Disk Access")) {
                        NSWorkspace.shared.open(URL(string: DetailReaders.fullDiskAccessURL)!)
                    }
                    Button(L("Automation")) {
                        NSWorkspace.shared.open(URL(string: DetailReaders.automationURL)!)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Launch at login (SMAppService). The state is read from the system each time.
private struct LaunchAtLoginRow: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let enabled = SMAppService.mainApp.status == .enabled
            Toggle(L("Launch at login"), isOn: Binding(get: { enabled }, set: { on in
                do {
                    if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    NSSound.beep()
                }
            }))
            if SMAppService.mainApp.status == .requiresApproval {
                Text(L("Needs approval in System Settings → General → Login Items."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// AI: refresh, thresholds, and providers.
private struct AISettingsTab: View {
    let store: UsageStore
    let onSignIn: (String) -> Void
    @AppStorage(AppSettings.Key.refreshInterval) private var refreshInterval = AppSettings.Defaults.refreshInterval
    @AppStorage(AppSettings.Key.warningThreshold) private var warningThreshold = AppSettings.Defaults.warningThreshold
    @AppStorage(AppSettings.Key.criticalThreshold) private var criticalThreshold = AppSettings.Defaults.criticalThreshold

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section(L("Refresh")) {
                    Stepper(value: $refreshInterval, in: 5...600, step: 5) {
                        Text(L("Refresh interval: %ld s", Int(refreshInterval)))
                    }
                }
                Section(L("Warning thresholds")) {
                    Stepper(value: $warningThreshold, in: 0.5...0.9, step: 0.05) {
                        Text(L("Warning: %ld%%", Int((warningThreshold * 100).rounded())))
                    }
                    Stepper(value: $criticalThreshold, in: 0.9...1.0, step: 0.01) {
                        Text(L("Critical: %ld%%", Int((criticalThreshold * 100).rounded())))
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 230)
            Text(L("Providers")).font(.headline)
            ProvidersSettingsTab(store: store, onSignIn: onSignIn)
            Text(L("Usage data is sample data for now.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
@Observable
final class WidgetSettingsModel {
    private let shared = AppSettings.shared
    var city: String
    var cityStatus: String?
    var clocks: String
    var crypto: String
    var stocks: String
    var selected: WidgetKind = .weather
    var options: WidgetOptions
    /// Preview data: the running app's widget store (or a new one if absent).
    let store: WidgetStore

    init() {
        city = shared.string(forKey: AppSettings.SharedKey.weatherCity) ?? ""
        clocks = shared.string(forKey: AppSettings.SharedKey.worldClocks) ?? ""
        crypto = shared.string(forKey: AppSettings.SharedKey.cryptoIDs) ?? ""
        stocks = shared.string(forKey: AppSettings.SharedKey.stockSymbols) ?? ""
        options = WidgetOptions.load(from: .standard)
        store = DockCoordinator.shared?.widgets ?? WidgetStore()
    }

    func save() {
        shared.set(clocks, forKey: AppSettings.SharedKey.worldClocks)
        shared.set(crypto.lowercased(), forKey: AppSettings.SharedKey.cryptoIDs)
        shared.set(stocks.uppercased(), forKey: AppSettings.SharedKey.stockSymbols)
    }

    /// Option change: save; live icons in the Dock update on the next refresh.
    func update(_ change: (inout WidgetOptions) -> Void) {
        change(&options)
        options.save(to: .standard)
    }

    /// Fetch the selected widget's data for the preview (network for markets/weather).
    func refreshPreview(force: Bool = false) {
        let kind = selected
        Task { await store.refresh([kind], force: force) }
    }

    func lookUpCity() {
        cityStatus = L("Searching…")
        let query = city
        Task {
            if let result = await WidgetStore.geocode(query) {
                shared.set(result.name, forKey: AppSettings.SharedKey.weatherCity)
                shared.set(result.lat, forKey: AppSettings.SharedKey.weatherLatitude)
                shared.set(result.lon, forKey: AppSettings.SharedKey.weatherLongitude)
                city = result.name
                cityStatus = L("Found: %.2f, %.2f", result.lat, result.lon)
                await store.refreshWeather()
            } else {
                cityStatus = L("City not found")
            }
        }
    }
}

/// Widgets: list on the left, live preview in the middle (card + Dock icon), design and content on the right.
struct WidgetSettingsTab: View {
    let model: WidgetSettingsModel

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(WidgetKind.allCases) { kind in
                    Button { model.selected = kind; model.refreshPreview() } label: {
                        Label(kind.title, systemImage: kind.symbolName)
                            .font(.system(size: 12.5))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .fill(model.selected == kind ? Color.accentColor.opacity(0.16) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.selected == kind ? [.isButton, .isSelected] : .isButton)
                }
            }
            .frame(width: 170)

            VStack(spacing: 16) {
                Text(L("Preview")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                WidgetCards(kinds: [model.selected], store: model.store, options: model.options)
                    .fixedSize()
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.regularMaterial))
                HStack(spacing: 12) {
                    if let icon = IconRenderer.image(IconView(style: .defaultFor(widget: model.selected),
                                                              live: TileIcons.live(model.selected, widgets: model.store)), scale: 2) {
                        Image(nsImage: icon).resizable().frame(width: 64, height: 64)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Dock icon")).font(.system(size: 12, weight: .medium))
                        Text(L("This is how it looks with live data if you add it to the Dock. Set its color and type on the Dock page."))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            .frame(maxWidth: 260, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)

            Form {
                Section(L("Card")) { cardStylePicker }
                options(for: model.selected)
            }
            .formStyle(.grouped)
            .frame(width: 320)
            // Don't grow to the form's content height; fit the window and scroll inside.
            .frame(minHeight: 200, idealHeight: 420, maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { model.refreshPreview() }
    }

    private var cardStylePicker: some View {
        let kind = model.selected
        let current = model.options.cardStyle(for: kind)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                swatch(label: L("Auto"), selected: current == .automatic) { model.update { $0.setCardStyle(.automatic, for: kind) } } content: {
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                }
                swatch(label: L("None"), selected: current == .clear) { model.update { $0.setCardStyle(.clear, for: kind) } } content: {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
                ForEach(PanelTheme.presets.filter { !$0.isSystem }.prefix(6)) { theme in
                    swatch(label: nil, selected: current == .theme(theme.id)) { model.update { $0.setCardStyle(.theme(theme.id), for: kind) } } content: {
                        RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [Color(hex: theme.topColor!) ?? .gray, Color(hex: theme.bottomColor!) ?? .gray], startPoint: .top, endPoint: .bottom))
                    }
                    .help(theme.name)
                }
            }
            HStack(spacing: 5) {
                ForEach(PanelTheme.presets.filter { !$0.isSystem }.dropFirst(6)) { theme in
                    swatch(label: nil, selected: current == .theme(theme.id)) { model.update { $0.setCardStyle(.theme(theme.id), for: kind) } } content: {
                        RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [Color(hex: theme.topColor!) ?? .gray, Color(hex: theme.bottomColor!) ?? .gray], startPoint: .top, endPoint: .bottom))
                    }
                    .help(theme.name)
                }
            }
        }
    }

    private func swatch<C: View>(label: String?, selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> C) -> some View {
        Button(action: action) {
            content()
                .frame(width: 24, height: 24)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                .overlay(label.map { Text($0).font(.system(size: 8, weight: .semibold)) })
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ title: String, _ keyPath: WritableKeyPath<WidgetOptions, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { model.options[keyPath: keyPath] }, set: { v in model.update { $0[keyPath: keyPath] = v } }))
    }

    @ViewBuilder private func options(for kind: WidgetKind) -> some View {
        switch kind {
        case .weather:
            Section(L("Location")) {
                HStack {
                    TextField(L("City"), text: Binding(get: { model.city }, set: { model.city = $0 }))
                        .onSubmit { model.lookUpCity() }
                    Button(L("Find")) { model.lookUpCity() }
                }
                if let status = model.cityStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Section(L("Show")) {
                Picker(L("Unit"), selection: Binding(get: { model.options.weatherFahrenheit }, set: { v in model.update { $0.weatherFahrenheit = v } })) {
                    Text("°C").tag(false) // l10n-ignore: brand/unit/AX title, same in every language
                    Text("°F").tag(true) // l10n-ignore: brand/unit/AX title, same in every language
                }
                .pickerStyle(.segmented)
                toggle(L("Condition text"), \.weatherShowCondition)
                toggle(L("High / low"), \.weatherShowHighLow)
                toggle(L("Humidity and wind"), \.weatherShowDetails)
            }
        case .clock:
            Section(L("Format")) {
                Picker(L("Clock"), selection: Binding(get: { model.options.clock24h }, set: { v in model.update { $0.clock24h = v } })) {
                    Text(L("24-hour")).tag(true)
                    Text(L("12-hour")).tag(false)
                }
                .pickerStyle(.segmented)
                toggle(L("Seconds"), \.clockShowSeconds)
                toggle(L("Date"), \.clockShowDate)
            }
            Section(L("World clocks")) {
                toggle(L("Show"), \.clockShowWorld)
                TextField(L("Time zones"), text: Binding(get: { model.clocks }, set: { model.clocks = $0; model.save() }))
                Text(L("Separate with commas, e.g. Europe/London,America/New_York")).font(.caption).foregroundStyle(.secondary)
            }
        case .system:
            Section(L("Measurements")) {
                toggle("CPU", \.systemShowCPU)
                toggle(L("Memory"), \.systemShowMemory)
                toggle(L("Battery"), \.systemShowBattery)
                toggle(L("Free disk"), \.systemShowDisk)
            }
        case .market:
            Section(L("Symbols")) {
                TextField(L("Crypto (CoinGecko ID)"), text: Binding(get: { model.crypto }, set: { model.crypto = $0; model.save() }))
                    .onSubmit { model.refreshPreview(force: true) }
                TextField(L("Stock / currency (Yahoo symbol)"), text: Binding(get: { model.stocks }, set: { model.stocks = $0; model.save() }))
                    .onSubmit { model.refreshPreview(force: true) }
                Text(L("E.g. bitcoin,ethereum · XU100.IS,USDTRY=X,AAPL. Press Enter to refresh the preview."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Show")) {
                toggle(L("Change percentage"), \.marketShowChange)
                Stepper(L("Up to %ld rows", model.options.marketMaxRows), value: Binding(
                    get: { model.options.marketMaxRows }, set: { v in model.update { $0.marketMaxRows = v } }), in: 1...6)
            }
        case .agenda:
            Section(L("Show")) {
                Stepper(L("Up to %ld events", model.options.agendaEventCount), value: Binding(
                    get: { model.options.agendaEventCount }, set: { v in model.update { $0.agendaEventCount = v } }), in: 1...6)
                toggle(L("Today's reminders"), \.agendaShowReminders)
            }
        }
    }
}

private struct ProvidersSettingsTab: View {
    let store: UsageStore
    let onSignIn: (String) -> Void

    var body: some View {
        List(store.providerInfos) { info in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(info.displayName).font(.headline)
                    Spacer()
                    if info.id == "claude" {
                        Button(L("Sign In…")) { onSignIn(info.id) }
                            .controlSize(.small)
                    }
                    Text(store.snapshots[info.id]?.planName ?? L("No data"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let snapshot = store.snapshots[info.id] {
                    ForEach(snapshot.windows, id: \.self) { window in
                        ProgressView(value: min(1, max(0, window.usedFraction))) {
                            Text(L("%@: %ld%% used", window.label, Int((window.usedFraction * 100).rounded())))
                                .font(.caption)
                        }
                    }
                }
                if let error = store.errors[info.id] {
                    Text(L("Error: %@", error)).font(.caption).foregroundStyle(.red)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// Accessibility permission status and why it is needed. Updates within 2 seconds if permission is granted later.
private struct AccessibilityStatusRow: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let trusted = AXIsProcessTrusted()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(trusted ? .green : .orange)
                    Text(trusted ? L("Accessibility permission granted") : L("No Accessibility permission"))
                    Spacer()
                    if !trusted {
                        Button(L("Open System Settings")) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                if !trusted {
                    Text(L("This permission is only used to read the icon's position in the Dock. Without it the panel does not open on hover; it opens when you click the Dock icon."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
