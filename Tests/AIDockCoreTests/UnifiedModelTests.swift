import Foundation
import Testing
@testable import AIDockCore

@Suite struct UnifiedModelTests {
    @Test func widgetAndStackTilesBecomeGroups() {
        let group = DockGroup(name: "AI")
        let tiles = [
            DockTileItem(target: .group(group.id), name: "AI", icon: .defaultFor(group: group)),
            DockTileItem(target: .widget(.clock), name: "Clock", icon: .defaultFor(widget: .clock)),
            DockTileItem(target: .stack([.weather, .market]), name: "Stack", icon: .defaultFor(widget: .weather)),
        ]
        let result = TileMigration.migrate(tiles: tiles, groups: [group])
        #expect(result.changed)
        #expect(result.groups.count == 3)
        #expect(result.tiles.allSatisfy { if case .group = $0.target { true } else { false } })
        #expect(result.groups.first { $0.name == "Stack" }?.widgets == [.weather, .market])
        #expect(result.tiles[2].icon.kind == .live)
        // Running it again changes nothing.
        #expect(!TileMigration.migrate(tiles: result.tiles, groups: result.groups).changed)
    }

    @Test func liveWidgetRotatesThroughGroupWidgets() {
        let group = DockGroup(name: "H", items: [.app(bundleID: "a"), .widget(.clock), .widget(.weather)])
        let tile = DockTileItem(target: .group(group.id), name: "H", icon: .defaultFor(group: group), stackInterval: 10)
        let at = Date(timeIntervalSince1970: 1000) // 100 % 2 = 0
        #expect(tile.liveWidget(in: group, at: at)?.kind == .clock)
        #expect(tile.liveWidget(in: group, at: at.addingTimeInterval(10))?.kind == .weather)
        #expect(tile.liveWidget(in: DockGroup(name: "empty"), at: at) == nil)
    }

    @Test func oldUsageRingMainIconFallsBack() {
        let defaults = UserDefaults(suiteName: "test.\(UUID().uuidString)")!
        var ring = IconStyle.mainDefault
        ring.kind = .usageRing
        TileStorage.setMainIcon(ring, in: defaults)
        #expect(TileStorage.mainIcon(in: defaults) == .mainDefault)
    }
}
