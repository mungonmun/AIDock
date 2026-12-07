import AIDockCore
import AppKit
import EventKit
import IOKit.ps
import Observation

struct SystemStats: Equatable {
    var cpu: Double = 0
    var memoryUsed: Double = 0
    var memoryTotal: Double = 0
    var batteryPercent: Int?
    var isCharging = false
    var diskFree: Double?
}

struct CalendarItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let date: Date?
    let isAllDay: Bool
    let colorHex: String?
}

struct WeatherInfo: Equatable, Sendable {
    let city: String
    let temperature: Double
    let code: Int
    let high: Double
    let low: Double
    var humidity: Double? = nil
    var wind: Double? = nil
}

struct Quote: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let price: Double
    let changePercent: Double?
    let currency: String
}

/// Widget data. System values refresh every 2 s while the panel is open; network data every 5 minutes.
@MainActor
@Observable
final class WidgetStore {
    var system = SystemStats()
    var events: [CalendarItem] = []
    var reminders: [CalendarItem] = []
    var calendarStatus: String?
    var weather: WeatherInfo?
    var weatherError: String?
    var quotes: [Quote] = []
    var marketError: String?
    var now = Date()

    @ObservationIgnored private var previousTicks: (busy: UInt64, total: UInt64)?
    @ObservationIgnored private let eventStore = EKEventStore()
    /// Network data is tracked per kind: refreshing one does not make the other wait 5 min.
    /// Successful data counts as fresh for 5 min; a failed request is retried after 1 min.
    @ObservationIgnored private var networkSuccess: [WidgetKind: Date] = [:]
    @ObservationIgnored private var networkAttempt: [WidgetKind: Date] = [:]
    private static let networkFreshness: TimeInterval = 300
    private static let networkRetry: TimeInterval = 60
    @ObservationIgnored private let shared = AppSettings.shared

    /// Refreshes data only for the given widgets (no needless calendar permission prompts or network requests).
    func refresh(_ kinds: Set<WidgetKind>, force: Bool = false) async {
        now = Date()
        if kinds.contains(.system) { refreshSystem() }
        if kinds.contains(.agenda) { await refreshCalendar() }
        if kinds.contains(.weather), needsNetwork(.weather, force: force) {
            await track(.weather) { await self.refreshWeather() }
        }
        if kinds.contains(.market), needsNetwork(.market, force: force) {
            await track(.market) { await self.refreshMarkets() }
        }
    }

    private func needsNetwork(_ kind: WidgetKind, force: Bool) -> Bool {
        if force { return true }
        let now = Date()
        if let attempt = networkAttempt[kind], now.timeIntervalSince(attempt) < Self.networkRetry { return false }
        guard let success = networkSuccess[kind] else { return true }
        return now.timeIntervalSince(success) > Self.networkFreshness
    }

    /// Performs the request; returning `true` counts as success.
    private func track(_ kind: WidgetKind, _ fetch: () async -> Bool) async {
        networkAttempt[kind] = Date()
        if await fetch() { networkSuccess[kind] = Date() }
    }

    // MARK: - System

    func refreshSystem() {
        now = Date()
        system.cpu = cpuUsage()
        let (used, total) = memoryUsage()
        system.memoryUsed = used
        system.memoryTotal = total
        let battery = batteryState()
        system.batteryPercent = battery.percent
        system.isCharging = battery.charging
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            system.diskFree = Double(free)
        }
    }

    /// `mach_host_self()` returns a new port right on every call (leaks unless released): fetch it once.
    private static let hostPort = mach_host_self()

    private func cpuUsage() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(Self.hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return system.cpu }
        let user = UInt64(info.cpu_ticks.0), sys = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + sys + nice, total = busy + idle
        defer { previousTicks = (busy, total) }
        guard let previous = previousTicks, total > previous.total else { return system.cpu }
        return Double(busy - previous.busy) / Double(total - previous.total)
    }

    private func memoryUsage() -> (Double, Double) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(Self.hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        guard result == KERN_SUCCESS else { return (0, total) }
        let page = Double(sysconf(_SC_PAGESIZE))
        let used = Double(UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        return (used, total)
    }

    private func batteryState() -> (percent: Int?, charging: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return (nil, false) }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = desc["Current Capacity"] as? Int,
                  let max = desc["Max Capacity"] as? Int, max > 0
            else { continue }
            return (Int((Double(current) / Double(max) * 100).rounded()), desc["Is Charging"] as? Bool ?? false)
        }
        return (nil, false)
    }

    // MARK: - Calendar and reminders

    private func refreshCalendar() async {
        let eventStatus = EKEventStore.authorizationStatus(for: .event)
        let reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
        var eventsGranted = eventStatus == .fullAccess
        var remindersGranted = reminderStatus == .fullAccess
        if eventStatus == .notDetermined {
            eventsGranted = (try? await eventStore.requestFullAccessToEvents()) ?? false
        }
        if reminderStatus == .notDetermined {
            remindersGranted = (try? await eventStore.requestFullAccessToReminders()) ?? false
        }
        calendarStatus = (!eventsGranted && !remindersGranted) ? L("No Calendar and Reminders permission") : nil

        let calendar = Calendar.current
        let start = Date()
        let end = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: start)) ?? start
        if eventsGranted {
            let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
            events = eventStore.events(matching: predicate)
                .sorted { $0.startDate < $1.startDate }
                .prefix(4)
                .map { CalendarItem(id: $0.eventIdentifier ?? UUID().uuidString, title: $0.title ?? L("Event"),
                                    date: $0.startDate, isAllDay: $0.isAllDay, colorHex: $0.calendar?.cgColor.flatMap(Self.hex)) }
        }
        if remindersGranted {
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))
            let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dayEnd, calendars: nil)
            reminders = await withCheckedContinuation { continuation in
                eventStore.fetchReminders(matching: predicate) { items in
                    // `DateComponents.date` returns nil unless a calendar is set: compute the date via the calendar.
                    // A reminder without a time counts as all-day. Dated ones first, sorted by date.
                    let calendar = Calendar.current
                    let mapped = (items ?? []).map { reminder -> CalendarItem in
                        let components = reminder.dueDateComponents
                        return CalendarItem(id: reminder.calendarItemIdentifier, title: reminder.title ?? L("Reminder"),
                                            date: components.flatMap { calendar.date(from: $0) },
                                            isAllDay: components != nil && components?.hour == nil, colorHex: nil)
                    }
                    .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
                    .prefix(5)
                    continuation.resume(returning: Array(mapped))
                }
            }
        }
    }

    private static func hex(_ color: CGColor) -> String? {
        guard let c = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    // MARK: - Weather (Open-Meteo, no API key)

    @discardableResult
    func refreshWeather() async -> Bool {
        let lat = shared.double(forKey: AppSettings.SharedKey.weatherLatitude)
        let lon = shared.double(forKey: AppSettings.SharedKey.weatherLongitude)
        let city = shared.string(forKey: AppSettings.SharedKey.weatherCity) ?? ""
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code,relative_humidity_2m,wind_speed_10m&daily=temperature_2m_max,temperature_2m_min&timezone=auto&forecast_days=1")!
        do {
            let json = try await Self.fetchJSON(url)
            guard let current = json["current"] as? [String: Any],
                  let temp = current["temperature_2m"] as? Double,
                  let daily = json["daily"] as? [String: Any]
            else { throw URLError(.cannotParseResponse) }
            weather = WeatherInfo(
                city: city, temperature: temp, code: current["weather_code"] as? Int ?? 0,
                high: (daily["temperature_2m_max"] as? [Double])?.first ?? temp,
                low: (daily["temperature_2m_min"] as? [Double])?.first ?? temp,
                humidity: current["relative_humidity_2m"] as? Double,
                wind: current["wind_speed_10m"] as? Double
            )
            weatherError = nil
            return true
        } catch {
            weatherError = L("Couldn't load weather")
            return false
        }
    }

    /// Finds coordinates for a city name and saves them. On success returns the name that was found.
    static func geocode(_ name: String) async -> (name: String, lat: Double, lon: Double)? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [.init(name: "name", value: name), .init(name: "count", value: "1"), .init(name: "language", value: Locale.current.language.languageCode?.identifier ?? "en")]
        guard let url = components.url,
              let json = try? await fetchJSON(url),
              let first = (json["results"] as? [[String: Any]])?.first,
              let lat = first["latitude"] as? Double, let lon = first["longitude"] as? Double
        else { return nil }
        return (first["name"] as? String ?? name, lat, lon)
    }

    // MARK: - Markets (CoinGecko + Yahoo Finance)

    @discardableResult
    func refreshMarkets() async -> Bool {
        var result: [Quote] = []
        var failed: [String] = []
        let coins = AppSettings.list(shared.string(forKey: AppSettings.SharedKey.cryptoIDs))
        if !coins.isEmpty {
            let ids = coins.joined(separator: ",")
            if let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=\(ids)&vs_currencies=usd&include_24hr_change=true"),
               let json = try? await Self.fetchJSON(url) {
                for id in coins {
                    guard let entry = json[id] as? [String: Any], let price = entry["usd"] as? Double else { continue }
                    result.append(Quote(id: "c-\(id)", label: id.prefix(1).uppercased() + id.dropFirst(), price: price,
                                        changePercent: entry["usd_24h_change"] as? Double, currency: "$"))
                }
            } else { failed.append(L("crypto")) }
        }
        for symbol in AppSettings.list(shared.string(forKey: AppSettings.SharedKey.stockSymbols)) {
            let escaped = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? symbol
            guard let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(escaped)?range=1d&interval=1d"),
                  let json = try? await Self.fetchJSON(url),
                  let meta = ((json["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first?["meta"] as? [String: Any],
                  let price = meta["regularMarketPrice"] as? Double
            else { failed.append(symbol); continue }
            let previous = meta["chartPreviousClose"] as? Double ?? meta["previousClose"] as? Double
            let change = previous.map { $0 > 0 ? (price - $0) / $0 * 100 : 0 }
            let currency = meta["currency"] as? String ?? ""
            result.append(Quote(id: "s-\(symbol)", label: symbol.replacingOccurrences(of: "=X", with: "")
                .replacingOccurrences(of: ".IS", with: ""), price: price, changePercent: change,
                                currency: currency == "USD" ? "$" : currency == "TRY" ? "₺" : currency))
        }
        // Partial failure: symbols that could not be fetched are listed under the card (Yahoo is an unofficial endpoint and may break).
        if result.isEmpty, !failed.isEmpty {
            // On a network error the old prices stay; the error text appears only when there is no data at all.
            marketError = L("Couldn't load market data")
            return false
        }
        quotes = result
        marketError = failed.isEmpty ? nil : L("Unavailable: %@", failed.joined(separator: ", "))
        return failed.isEmpty
    }

    private static func fetchJSON(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw URLError(.badServerResponse) }
        return json
    }
}

enum WeatherCode {
    static func symbol(_ code: Int) -> String {
        switch code {
        case 0: "sun.max.fill"
        case 1, 2: "cloud.sun.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51...57: "cloud.drizzle.fill"
        case 61...67, 80...82: "cloud.rain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 95...99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }

    static func text(_ code: Int) -> String {
        switch code {
        case 0: L("Clear")
        case 1, 2: L("Partly cloudy")
        case 3: L("Cloudy")
        case 45, 48: L("Foggy")
        case 51...57: L("Drizzle")
        case 61...67, 80...82: L("Rainy")
        case 71...77, 85, 86: L("Snowy")
        case 95...99: L("Thunderstorm")
        default: "—"
        }
    }
}
