import Foundation
import Testing
@testable import AIDockCore

@Suite struct LossyStorageTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "test.\(UUID().uuidString)")! }

    @Test func badGroupDoesNotDropOthersAndIsBackedUp() {
        let d = defaults()
        let good = DockGroup(name: "Good")
        var json = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode([good]))) as! [Any]
        json.append(["id": "broken", "name": 5])
        d.set(try! JSONSerialization.data(withJSONObject: json), forKey: GroupStorage.key)

        let loaded = GroupStorage.load(from: d)
        #expect(loaded.map(\.name) == ["Good"])
        #expect(d.data(forKey: GroupStorage.key + ".backup") != nil)
    }

    @Test func garbageDataIsUnreadableNotEmpty() {
        let d = defaults()
        d.set(Data("{\"x\":1}".utf8), forKey: TileStorage.key)
        #expect(TileStorage.load(from: d).isEmpty)
        #expect(TileStorage.isUnreadable(in: d))
    }

    @Test func missingDataIsNotUnreadable() {
        #expect(!TileStorage.isUnreadable(in: defaults()))
    }
}
