import Foundation

/// Extracts plain text from the `NSAttributedString` (typedstream) in iMessage's `message.attributedBody` column.
/// On newer macOS versions `message.text` is usually empty; the text only lives in this blob.
///
/// Format: a few bytes after the "NSString" class name comes '+' (0x2B), then the length:
/// a single byte (< 0x80), 0x81 + 2 bytes LE, or 0x82 + 4 bytes LE. Then the UTF-8 text.
public enum TypedStreamText {
    public static func extract(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        let marker = Array("NSString".utf8)
        guard let start = find(marker, in: bytes) else { return nil }

        var index = start + marker.count
        let limit = min(bytes.count, index + 12)
        while index < limit, bytes[index] != 0x2B { index += 1 }
        guard index < limit else { return nil }
        index += 1
        guard index < bytes.count else { return nil }

        var length = 0
        switch bytes[index] {
        case 0x81:
            guard index + 2 < bytes.count else { return nil }
            length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8
            index += 3
        case 0x82:
            guard index + 4 < bytes.count else { return nil }
            length = Int(bytes[index + 1]) | Int(bytes[index + 2]) << 8
                | Int(bytes[index + 3]) << 16 | Int(bytes[index + 4]) << 24
            index += 5
        default:
            length = Int(bytes[index])
            index += 1
        }
        guard length > 0, index + length <= bytes.count else { return nil }
        return String(bytes: bytes[index..<(index + length)], encoding: .utf8)
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) where haystack[i] == needle[0] {
            if Array(haystack[i..<(i + needle.count)]) == needle { return i }
        }
        return nil
    }
}
