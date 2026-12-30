import Foundation
import CoreGraphics

// Logika murni (tanpa AppKit) supaya bisa dites: parsing, format jam, jeda polling, token.

struct Limit: Equatable {
    var name: String
    var used: Int
    var resets: String
    var resetsAt: Date? = nil        // waktu reset asli (untuk marker "sudah berapa lama window berjalan")
    var window: TimeInterval = 0     // panjang window: 5 jam (session) / 7 hari (weekly); 0 = tidak diketahui
    var left: Int { 100 - used }
}

/// Posisi pemakaian terhadap garis waktu, untuk indicator di ikon Dock.
enum PaceLevel: String { case ok, near, over }

/// Limit mana yang diberi indicator pace di ikon Dock (pilihan user).
enum PaceTarget: String, CaseIterable {
    case session, week, both
    var label: String {
        switch self {
        case .session: return "5 jam saja"
        case .week: return "Weekly saja"
        case .both: return "5 jam dan weekly"
        }
    }
    var includesSession: Bool { self != .week }
    var includesWeek: Bool { self != .session }
}

enum FetchKind { case api, cli, rate }

enum Core {
    // Endpoint usage di-rate-limit Anthropic per akun (Retry-After selalu 0), jadi jangan terlalu rapat.
    static let interval: TimeInterval = 180     // auto refresh jalur API, saat angka tidak berubah
    static let activeInterval: TimeInterval = 120 // saat angka baru berubah (sedang dipakai)
    static let cliInterval: TimeInterval = 300  // kalau terpaksa lewat `claude -p /usage` (lambat)
    static let maxBackoff: TimeInterval = 900   // batas backoff saat 429
    static let minGap: TimeInterval = 10        // jarak minimum antar panggilan manual
    static let calibInterval: TimeInterval = 600   // tiap 10 menit angka statusline dicocokkan ke API resmi (1 panggilan)
    static let statuslineFreshness: TimeInterval = 600 // data statusline dianggap segar selama 10 menit
    static let sessionWindow: TimeInterval = 5 * 3600
    static let weekWindow: TimeInterval = 7 * 86400

    // Angka ikon Dock digambar sendiri dari balok (gaya 7-segmen) supaya sudutnya benar-benar siku, bukan dari font.
    static let blockSegments: [Character: String] = [
        "0": "abcdef", "1": "bc", "2": "abged", "3": "abgcd", "4": "fgbc",
        "5": "afgcd", "6": "afgedc", "7": "abc", "8": "abcdefg", "9": "abcdfg", "-": "g"]
    static let blockW: CGFloat = 0.62, blockT: CGFloat = 0.16, blockGap: CGFloat = 0.16

    /// Balok pembentuk teks angka dalam ruang satuan (tinggi 1, kiri-bawah di 0,0) + lebar totalnya. Karakter tak dikenal dilewati.
    static func blockGlyphRects(_ text: String) -> (rects: [CGRect], width: CGFloat) {
        let w = blockW, t = blockT, h: CGFloat = 1
        var rects: [CGRect] = []
        var x: CGFloat = 0
        for ch in text {
            guard let segs = blockSegments[ch] else { continue }
            for sg in segs {
                switch sg {
                case "a": rects.append(CGRect(x: x, y: h - t, width: w, height: t))
                case "d": rects.append(CGRect(x: x, y: 0, width: w, height: t))
                case "g": rects.append(CGRect(x: x, y: (h - t) / 2, width: w, height: t))
                case "f": rects.append(CGRect(x: x, y: (h - t) / 2, width: t, height: (h + t) / 2))
                case "e": rects.append(CGRect(x: x, y: 0, width: t, height: (h + t) / 2))
                case "b": rects.append(CGRect(x: x + w - t, y: (h - t) / 2, width: t, height: (h + t) / 2))
                case "c": rects.append(CGRect(x: x + w - t, y: 0, width: t, height: (h + t) / 2))
                default: break
                }
            }
            x += w + blockGap
        }
        return (rects, max(x - blockGap, 0))
    }

    /// Posisi marker di bar: berapa bagian window yang sudah berjalan (0...1). nil kalau waktu reset/panjang window tidak ada.
    static func elapsedFraction(resetsAt: Date?, window: TimeInterval, now: Date) -> Double? {
        guard let r = resetsAt, window > 0 else { return nil }
        return min(max(1 - r.timeIntervalSince(now) / window, 0), 1)
    }

    /// Jam (WIB dst) untuk teks pace: hari yang sama dengan `now` -> "jam 12:30", hari lain -> "Dec 18 at 03:00". Dibulatkan ke menit.
    static func clockText(_ d0: Date, now: Date, tz: TimeZone) -> String {
        let d = Date(timeIntervalSince1970: (d0.timeIntervalSince1970 / 60).rounded() * 60)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
        f.dateFormat = cal.isDate(d, inSameDayAs: now) ? "'jam' HH:mm" : "MMM d 'at' HH:mm"
        return f.string(from: d)
    }

    /// Pemakaian `used`% itu setara jam berapa di dalam window (awal window + used% x panjang window).
    /// over = pemakaian lebih cepat dari waktu (garis "sekarang" ada di kiri ujung fill) -> harus istirahat sampai jam itu.
    static func paceInfo(used: Int, resetsAt: Date?, window: TimeInterval, now: Date, tz: TimeZone) -> (text: String, over: Bool)? {
        guard let r = resetsAt, window > 0 else { return nil }
        let at = r.addingTimeInterval(-window + window * Double(min(max(used, 0), 100)) / 100)
        let clock = clockText(at, now: now, tz: tz)
        let gap = at.timeIntervalSince(now)
        if gap > 60 {
            return ("Jatah terpakai setara \(clock) · istirahat \(remainingText(at, now: now)) biar garis normal", true)
        }
        return ("Aman · pemakaian masih di kiri garis, selisih \(remainingText(now.addingTimeInterval(-gap), now: now))", false)
    }

    static let nearPaceRatio = 0.8   // pemakaian >= 80% dari posisi garis = "mendekati"

    /// over = fill melewati garis (toleransi 1 menit, sama dengan paceInfo), near = sudah >= 80% posisi garis.
    /// Data tanpa waktu reset, window yang sudah reset, atau pemakaian 0 -> ok (tanpa indicator).
    static func paceLevel(used: Int, resetsAt: Date?, window: TimeInterval, now: Date) -> PaceLevel {
        guard let r = resetsAt, window > 0, used > 0, r > now else { return .ok }
        let elapsed = window - r.timeIntervalSince(now)
        let usedTime = window * Double(min(used, 100)) / 100
        if usedTime - elapsed > 60 { return .over }
        return usedTime >= elapsed * nearPaceRatio ? .near : .ok
    }

    /// Level indicator ikon untuk kedua limit sesuai pilihan user; limit yang tidak dipilih selalu ok.
    static func iconPace(session: Limit?, week: Limit?, target: PaceTarget, now: Date) -> (session: PaceLevel, week: PaceLevel) {
        func level(_ l: Limit?) -> PaceLevel {
            l.map { paceLevel(used: $0.used, resetsAt: $0.resetsAt, window: $0.window, now: now) } ?? .ok
        }
        return (target.includesSession ? level(session) : .ok, target.includesWeek ? level(week) : .ok)
    }

    /// Sisa waktu sampai reset: "2h 37m", "1d 4h", "<1m".
    static func remainingText(_ resetsAt: Date, now: Date) -> String {
        let s = Int(resetsAt.timeIntervalSince(now))
        if s < 60 { return "<1m" }
        let d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
        return d > 0 ? "\(d)d \(h)h" : h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    /// Pilihan auto refresh di window (detik). 0 = manual saja.
    static let intervalChoices: [(label: String, seconds: TimeInterval)] = [
        ("1 menit (rawan 429)", 60), ("2 menit", 120), ("3 menit", 180),
        ("5 menit", 300), ("10 menit", 600), ("Manual saja", 0)]

    /// `base` = pilihan user. Saat angka baru berubah (sedang dipakai) dipercepat, tapi tidak lebih rapat dari pilihan user.
    static func nextDelay(_ kind: FetchKind, fails: Int, retryAfter: TimeInterval = 0, active: Bool = false,
                          base: TimeInterval = interval) -> TimeInterval {
        switch kind {
        case .api: return active ? min(base, activeInterval) : base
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

    static func parseISO(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }

    static func formatReset(_ iso: String, tz: TimeZone) -> String {
        guard let d0 = parseISO(iso) else { return "" }
        return formatReset(d0, tz: tz)
    }

    static func formatReset(_ d0: Date, tz: TimeZone) -> String {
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
            let iso = l["resets_at"] as? String
            let resets = iso.map { formatReset($0, tz: tz) } ?? ""
            out.append(Limit(name: name, used: min(max(pct, 0), 100), resets: resets,
                             resetsAt: iso.flatMap { parseISO($0) }, window: kind == "session" ? sessionWindow : weekWindow))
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

    /// ~/.claude/usage-latest.json (ditulis script statusLine Claude Code) -> kartu limit + waktu data.
    /// nil kalau rate_limits tidak ada (mis. plan yang tidak dikirimi field itu).
    static func parseStatusline(_ data: Data, tz: TimeZone = .current) -> (limits: [Limit], ts: Date, account: String?)? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ts = (j["ts"] as? NSNumber)?.doubleValue,
              let rl = j["rate_limits"] as? [String: Any] else { return nil }
        var out: [Limit] = []
        for (key, name, win) in [("five_hour", "Current session", sessionWindow), ("seven_day", "Current week (all models)", weekWindow)] {
            guard let w = rl[key] as? [String: Any], let pct = (w["used_percentage"] as? NSNumber)?.doubleValue else { continue }
            let at = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            out.append(Limit(name: name, used: min(max(Int(pct.rounded()), 0), 100),
                             resets: at.map { formatReset($0, tz: tz) } ?? "", resetsAt: at, window: win))
        }
        let acct = (j["account"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return out.isEmpty ? nil : (out, Date(timeIntervalSince1970: ts), acct)
    }

    /// Respons API -> isi file statusline (format `rate_limits` milik Claude Code), dipakai sebagai "kebenaran" resmi
    /// untuk menimpa angka yang tercemar sesi lama. resets_at dibulatkan ke detik supaya sama dengan yang dikirim statusLine.
    static func calibrationJSON(_ data: Data, account: String?, now: Date) -> Data? {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = j["limits"] as? [[String: Any]] else { return nil }
        var rl: [String: Any] = [:]
        for l in arr {
            guard let kind = l["kind"] as? String, let pct = (l["percent"] as? NSNumber)?.doubleValue,
                  let iso = l["resets_at"] as? String else { continue }
            let key = kind == "session" ? "five_hour" : kind == "weekly_all" ? "seven_day" : nil
            guard let k = key, let d = parseISO(iso) else { continue }
            rl[k] = ["used_percentage": Int(pct.rounded()), "resets_at": Int(d.timeIntervalSince1970.rounded())]
        }
        if rl.isEmpty { return nil }
        var out: [String: Any] = ["ts": Int(now.timeIntervalSince1970), "rate_limits": rl]
        if let a = account { out["account"] = a }
        return try? JSONSerialization.data(withJSONObject: out)
    }
}
