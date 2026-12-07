import Foundation
import Testing
@testable import AIDockCore

@Suite struct DockAppListTests {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    private func list(_ paths: [String]) -> DockAppList {
        DockAppList(entries: paths.map { DockAppList.entry(for: url($0)) })
    }

    @Test func addIgnoresDuplicatesAndTrailingSlash() {
        var l = list(["/Applications/Safari.app"])
        l.add(url("/Applications/Safari.app/"))
        #expect(!l.changed)
        l.add(url("/Applications/Notes.app"))
        #expect(l.changed)
        #expect(l.paths == ["/Applications/Safari.app", "/Applications/Notes.app"])
    }

    @Test func matchesNFDAgainstNFC() {
        // The Dock may store paths with Turkish characters in NFD.
        let nfd = "/Users/x/Uygulamalar/Gu\u{0308}nes\u{0327}.app" // l10n-ignore
        var l = DockAppList(entries: [[
            "tile-data": ["file-data": ["_CFURLString": "file://" + nfd + "/", "_CFURLStringType": 15]],
            "tile-type": "file-tile",
        ]])
        let nfc = nfd.precomposedStringWithCanonicalMapping
        #expect(l.contains(url(nfc)))
        l.remove(url(nfc))
        #expect(l.changed)
        #expect(l.paths.isEmpty)
    }

    @Test func removeMissingIsNoChange() {
        var l = list(["/a.app"])
        l.remove(url("/b.app"))
        #expect(!l.changed)
    }

    @Test func replaceKeepsPositionOrAppends() {
        var l = list(["/a.app", "/old.app", "/c.app"])
        l.replace(url("/old.app"), with: url("/new.app"))
        #expect(l.paths == ["/a.app", "/new.app", "/c.app"])
        var m = list(["/a.app"])
        m.replace(url("/missing.app"), with: url("/new.app"))
        #expect(m.paths == ["/a.app", "/new.app"])
    }

    @Test func reorderOnlyMovesGivenEntries() {
        var l = list(["/x.app", "/t1.app", "/main.app", "/t2.app", "/y.app"])
        l.reorder([url("/t2.app"), url("/t1.app")])
        #expect(l.changed)
        // Our items go in the new order at the first one's position; the others keep their relative order.
        #expect(l.paths == ["/x.app", "/t2.app", "/t1.app", "/main.app", "/y.app"])
    }

    @Test func reorderAlreadyOrderedIsNoChange() {
        var l = list(["/x.app", "/t1.app", "/t2.app"])
        l.reorder([url("/t1.app"), url("/t2.app")])
        #expect(!l.changed)
    }

    @Test func ignoresNonFileEntries() {
        let l = DockAppList(entries: [["tile-type": "spacer-tile"], DockAppList.entry(for: url("/a.app"))])
        #expect(l.paths == ["/a.app"])
    }
}
