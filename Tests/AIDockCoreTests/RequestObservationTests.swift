import Foundation
import Testing
@testable import AIDockCore

@Suite struct RequestObservationTests {
    private func json(_ text: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
    }

    @Test func urlLosesIdentifiersAndQueryValues() {
        #expect(RequestObservation.sanitizeURL(
            "https://example.com/api/orgs/0A1b2C3d-1111-2222-3333-444455556666/usage?since=2026-01-01&user=someone#frag")
            == "https://example.com/api/orgs/{uuid}/usage?since={v}&user={v}")
        #expect(RequestObservation.sanitizeURL("https://example.com/api/plain") == "https://example.com/api/plain")
    }

    @Test func shapeKeepsStructureWithoutValues() throws {
        let value = try json("""
        {"name": "Person Name", "count": 3, "ratio": 41.5, "active": true, "missing": null,
         "at": "2026-11-15T21:00:00.123456+00:00", "items": [{"id": "x", "n": 1}, {"id": "y"}], "empty": []}
        """)
        let shape = try #require(RequestObservation.shape(of: value) as? [String: Any])
        #expect(shape["name"] as? String == "string")
        #expect(shape["count"] as? String == "number")
        #expect(shape["ratio"] as? String == "number")
        #expect(shape["active"] as? String == "bool")
        #expect(shape["missing"] as? String == "null")
        #expect(shape["at"] as? String == "date")
        let items = try #require(shape["items"] as? [[String: String]])
        #expect(items == [["id": "string", "n": "number"]])
        #expect((shape["empty"] as? [Any])?.isEmpty == true)
    }

    @Test func sanitizedBodyKeepsNumbersAndDatesOnly() throws {
        let value = try json("""
        {"email": "someone@example.com", "used": 62.0, "ok": false, "resets_at": "2026-11-15T23:00:00Z",
         "nested": {"label": "secret", "n": null}, "list": [1, "a", 2]}
        """)
        let body = try #require(RequestObservation.sanitizedBody(value) as? [String: Any])
        #expect(body["email"] as? String == "<string>")
        #expect(body["used"] as? Double == 62.0)
        #expect(body["ok"] as? Bool == false)
        #expect(body["resets_at"] as? String == "2026-11-15T23:00:00Z")
        let nested = try #require(body["nested"] as? [String: Any])
        #expect(nested["label"] as? String == "<string>")
        #expect(nested["n"] is NSNull)
        let list = try #require(body["list"] as? [Any])
        #expect(list.count == 3)
        #expect(list[1] as? String == "<string>")

        // No original text remains anywhere.
        let data = try JSONSerialization.data(withJSONObject: body)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("example.com"))
        #expect(!text.contains("secret"))
    }

    @Test func identifyingKeysAreReplaced() throws {
        let value = try json("""
        {"someone@example.com": 1, "0a1b2c3d-1111-2222-3333-444455556666": {"x": 2}, "normal_key": 3}
        """)
        let shape = try #require(RequestObservation.shape(of: value) as? [String: Any])
        #expect(Set(shape.keys) == ["{email}", "{uuid}", "normal_key"])
        let body = try #require(RequestObservation.sanitizedBody(value) as? [String: Any])
        #expect(Set(body.keys) == ["{email}", "{uuid}", "normal_key"])
    }

    @Test func arraysAreCapped() throws {
        let value = try json("[" + (0..<50).map(String.init).joined(separator: ",") + "]")
        #expect((RequestObservation.sanitizedBody(value, arrayLimit: 5) as? [Any])?.count == 5)
    }

    @Test func dateDetection() {
        #expect(RequestObservation.isDate("2026-11-15T23:00:00Z"))
        #expect(RequestObservation.isDate("2026-11-15T23:00:00.123456+00:00"))
        #expect(!RequestObservation.isDate("2026-11-15"))
        #expect(!RequestObservation.isDate("hello world, this is not a date"))
        #expect(RequestObservation.parseDate("2026-11-15T23:00:00Z") == Date(timeIntervalSince1970: 1_794_783_600))
    }
}
