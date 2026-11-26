import Foundation
import PilothouseKit

/// Shifts every date in a JSON tree by a whole number of days, preserving each value's exact format
/// (ISO-8601 strings keep their precision and time zone suffix; Unix timestamps stay integers).
public struct DateShifter: Sendable {
    public let days: Int

    /// qBittorrent reports Unix timestamps under these keys.
    static let epochKeys: Set<String> = [
        "added_on", "completion_on", "last_activity", "seen_complete", "creation_date", "addition_date",
        "completion_date", "last_seen", "timestamp"
    ]

    public init(days: Int) { self.days = days }

    /// Days between two instants, rounded toward zero.
    public static func days(from: Date, to: Date) -> Int { Int((to.timeIntervalSince(from) / 86_400).rounded(.towardZero)) }

    public func shift(_ v: JSONValue, key: String? = nil) -> JSONValue {
        guard days != 0 else { return v }
        switch v {
        case .object(let o):
            var out = [String: JSONValue]()
            out.reserveCapacity(o.count)
            for (k, x) in o { out[k] = shift(x, key: k) }
            return .object(out)
        case .array(let a): return .array(a.map { shift($0, key: key) })
        case .string(let s): return .string(shiftString(s))
        case .number(let n):
            if let key, Self.epochKeys.contains(key), n > 946_684_800, n < 4_102_444_800 {
                return .number(n + Double(days * 86_400))
            }
            return v
        default: return v
        }
    }

    /// Shifts a string that is entirely an ISO date (`2026-11-24`, `2026-11-24T17:57:01.000Z`…); other strings pass through.
    public func shiftString(_ s: String) -> String {
        let u = Array(s.utf8)
        guard u.count >= 10, u.count <= 40,
              Self.digits(u, 0..<4), u[4] == 45, Self.digits(u, 5..<7), u[7] == 45, Self.digits(u, 8..<10),
              u.count == 10 || u[10] == 84 || u[10] == 32
        else { return s }
        guard let y = Int(String(decoding: u[0..<4], as: UTF8.self)),
              let m = Int(String(decoding: u[5..<7], as: UTF8.self)),
              let d = Int(String(decoding: u[8..<10], as: UTF8.self)),
              y > 1800, (1...12).contains(m), (1...31).contains(d) else { return s }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)),
              let shifted = cal.date(byAdding: .day, value: days, to: date) else { return s }
        let c = cal.dateComponents([.year, .month, .day], from: shifted)
        let head = String(format: "%04d-%02d-%02d", c.year ?? y, c.month ?? m, c.day ?? d)
        return head + String(decoding: u[10...], as: UTF8.self)
    }

    private static func digits(_ u: [UInt8], _ r: Range<Int>) -> Bool { r.allSatisfy { u[$0] >= 48 && u[$0] <= 57 } }

    public static func parseAnchor(_ s: String?) -> Date? {
        guard let s else { return nil }
        return JSONCoding.parseDate(s)
    }
}
