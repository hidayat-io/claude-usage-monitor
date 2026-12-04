import Foundation

// Logika murni (tanpa AppKit) supaya bisa dites: parsing, format jam, jeda polling, token.

struct Limit: Equatable {
    var name: String
    var used: Int
    var resets: String
    var left: Int { 100 - used }
}

enum FetchKind { case api, cli, rate }

enum Core {
    static let interval: TimeInterval = 60      // auto refresh jalur API
    static let cliInterval: TimeInterval = 300  // kalau terpaksa lewat `claude -p /usage` (lambat)
    static let maxBackoff: TimeInterval = 900   // batas backoff saat 429
    static let minGap: TimeInterval = 10        // jarak minimum antar panggilan manual

    static func nextDelay(_ kind: FetchKind, fails: Int, retryAfter: TimeInterval = 0) -> TimeInterval {
        switch kind {
        case .api: return interval
        case .cli: return cliInterval
        case .rate: return min(maxBackoff, max(retryAfter, 120 * pow(2, Double(max(fails - 1, 0)))))
        }
    }

    /// '3pm' / '10:30am' -> '15:00' / '10:30' (output CLI /usage memakai am/pm).
    static func to24h(_ text: String) -> String {
        let re = try! NSRegularExpression(pattern: #"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#, options: .caseInsensitive)
        let ns = text as NSString
        var out = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let h = Int(ns.substring(with: m.range(at: 1)))! % 12
            let mi = m.range(at: 2).location == NSNotFound ? "00" : ns.substring(with: m.range(at: 2))
            let pm = ns.substring(with: m.range(at: 3)).lowercased() == "pm"
            out = out.replacingCharacters(in: m.range, with: String(format: "%02d:%@", h + (pm ? 12 : 0), mi)) as NSString
        }
        return out as String
    }

    static func formatReset(_ iso: String, tz: TimeZone) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d0 = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return "" }
        let d = Date(timeIntervalSince1970: (d0.timeIntervalSince1970 / 60).rounded() * 60) // menit terdekat
        let a = DateFormatter(); a.locale = Locale(identifier: "en_US_POSIX"); a.timeZone = tz
        a.dateFormat = "MMM d 'at' HH:mm"
        let z = DateFormatter(); z.locale = Locale(identifier: "id_ID"); z.timeZone = tz
        z.dateFormat = "zzz"
        return "\(a.string(from: d)) (\(z.string(from: d)))"
    }

    /// Respons /api/oauth/usage -> kartu limit.
    static func parseAPI(_ data: Data, tz: TimeZone = .current) -> [Limit] {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = j["limits"] as? [[String: Any]] else { return [] }
        var out: [Limit] = []
        for l in arr {
            guard let kind = l["kind"] as? String, let pct = (l["percent"] as? NSNumber)?.intValue else { continue }
            let name: String
            switch kind {
            case "session": name = "Current session"
            case "weekly_all": name = "Current week (all models)"
            case "weekly_scoped":
                let model = ((l["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                name = "Current week (\(model ?? "scoped"))"
            default: continue
            }
            let resets = (l["resets_at"] as? String).map { formatReset($0, tz: tz) } ?? ""
            out.append(Limit(name: name, used: min(max(pct, 0), 100), resets: resets))
        }
        return out
    }

    /// Output `claude -p /usage` -> kartu limit (jalur cadangan).
    static func parseCLI(_ text: String) -> [Limit] {
        let re = try! NSRegularExpression(pattern: #"^(Current [^:]+):\s*(\d+)% used(?:\s*·\s*resets (.+))?$"#)
        var out: [Limit] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let resets = m.range(at: 3).location == NSNotFound
                ? "" : ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
            let used = min(Int(ns.substring(with: m.range(at: 2)))!, 100)
            out.append(Limit(name: ns.substring(with: m.range(at: 1)), used: used, resets: to24h(resets)))
        }
        return out
    }

    /// JSON dari keychain "Claude Code-credentials" -> (accessToken, kedaluwarsa).
    static func parseToken(_ raw: String) -> (token: String, expiresAt: Date?)? {
        guard let d = raw.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let o = j["claudeAiOauth"] as? [String: Any],
              let t = o["accessToken"] as? String, !t.isEmpty else { return nil }
        let exp = (o["expiresAt"] as? NSNumber).map { n -> Date in
            let v = n.doubleValue
            return Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v)   // ms atau detik
        }
        return (t, exp)
    }
}
