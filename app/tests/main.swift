import Foundation

var failed = 0, total = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) {
    total += 1
    if !c { failed += 1; print("GAGAL (baris \(line)): \(msg)") }
}
let jkt = TimeZone(identifier: "Asia/Jakarta")!

// --- parseAPI
let api = """
{"limits":[
 {"kind":"session","percent":33,"resets_at":"2026-12-04T03:29:59.947890+00:00"},
 {"kind":"weekly_all","percent":20,"resets_at":"2026-12-10T07:59:59.947915+00:00"},
 {"kind":"weekly_scoped","percent":0,"resets_at":"2026-12-10T08:00:00+00:00","scope":{"model":{"display_name":"Fable"}}},
 {"kind":"lain","percent":5},
 {"kind":"session","percent":250}]}
""".data(using: .utf8)!
let r = Core.parseAPI(api, tz: jkt)
check(r.map { $0.name } == ["Current session", "Current week (all models)", "Current week (Fable)", "Current session"], "nama kartu: \(r.map { $0.name })")
check(r[0].used == 33 && r[0].left == 67, "session 33/67")
check(r[0].resets == "Dec 4 at 10:30 (WIB)", "reset session: \(r[0].resets)")
check(r[1].resets == "Dec 10 at 15:00 (WIB)", "reset week: \(r[1].resets)")
check(r[2].resets == "Dec 10 at 15:00 (WIB)", "reset Fable: \(r[2].resets)")
check(r[3].used == 100, "persen > 100 di-clamp")
check(Core.parseAPI(Data("{}".utf8)).isEmpty, "respons kosong")
check(Core.parseAPI(Data("bukan json".utf8)).isEmpty, "bukan JSON")

// --- calibrationJSON (API resmi -> isi file statusline)
let calNow = Date(timeIntervalSince1970: 1796352400)
if let cj = Core.calibrationJSON(api, account: "acct-1", now: calNow),
   let o = try? JSONSerialization.jsonObject(with: cj) as? [String: Any],
   let rl = o["rate_limits"] as? [String: Any],
   let fh = rl["five_hour"] as? [String: Any], let sd = rl["seven_day"] as? [String: Any] {
    check((fh["used_percentage"] as? Int) == 33, "kalibrasi five_hour persen")
    check((fh["resets_at"] as? Int) == 1796355000, "kalibrasi five_hour resets_at dibulatkan ke detik: \(String(describing: fh["resets_at"]))")
    check((sd["used_percentage"] as? Int) == 20, "kalibrasi seven_day persen")
    check((sd["resets_at"] as? Int) == 1796889600, "kalibrasi seven_day resets_at: \(String(describing: sd["resets_at"]))")
    check((o["account"] as? String) == "acct-1" && (o["ts"] as? Int) == 1796352400, "kalibrasi account + ts")
    check(Core.parseStatusline(cj)?.limits.map { $0.used } == [33, 20], "hasil kalibrasi terbaca parseStatusline")
} else { check(false, "calibrationJSON mengembalikan nil untuk respons valid") }
check(Core.calibrationJSON(api, account: nil, now: calNow).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["account"] == nil, "tanpa akun: tidak ada field account")
check(Core.calibrationJSON(Data("{}".utf8), account: "a", now: calNow) == nil, "kalibrasi respons kosong = nil")

// --- parseCLI
let cli = """
You are currently using your subscription

Current session: 30% used · resets Dec 4 at 10:30am (Asia/Jakarta)
Current week (all models): 19% used · resets Dec 10 at 3pm (Asia/Jakarta)
Current week (Fable): 0% used · resets Dec 10 at 3pm (Asia/Jakarta)

Last 24h · 2777 requests · 14 sessions
  80%  Start fresh when you switch tasks · run /clear
"""
let c = Core.parseCLI(cli)
check(c.count == 3, "3 limit dari CLI, dapat \(c.count)")
check(c[0].resets == "Dec 4 at 10:30 (Asia/Jakarta)", "CLI 10:30am -> 24 jam: \(c[0].resets)")
check(c[1].resets == "Dec 10 at 15:00 (Asia/Jakarta)", "CLI 3pm -> 15:00: \(c[1].resets)")
check(Core.parseCLI("Not logged in").isEmpty, "output aneh")
check(Core.parseCLI("Current session: 5% used")[0].resets == "", "tanpa reset")

// --- to24h
for (a, b) in [("12am", "00:00"), ("12pm", "12:00"), ("3pm", "15:00"), ("10:30am", "10:30"), ("11:05pm", "23:05")] {
    check(Core.to24h(a) == b, "to24h(\(a)) = \(Core.to24h(a))")
}

// --- jeda polling
check(Core.nextDelay(.api, fails: 0) == 180, "interval normal 180 dtk")
check(Core.nextDelay(.api, fails: 0, active: true) == 120, "interval aktif 120 dtk")
check(Core.nextDelay(.api, fails: 0, active: true) < Core.nextDelay(.api, fails: 0), "aktif lebih rapat dari normal")
check([1, 2, 3, 4].map { Core.nextDelay(.rate, fails: $0) } == [120, 240, 480, 900], "backoff eksponensial")
check(Core.nextDelay(.rate, fails: 50) == 900, "batas backoff")
check(Core.nextDelay(.rate, fails: 1, retryAfter: 600) == 600, "Retry-After dihormati")
check(Core.nextDelay(.cli, fails: 0) > Core.nextDelay(.api, fails: 0), "CLI lebih jarang")
check(Core.nextDelay(.api, fails: 0, base: 600) == 600, "pilihan 10 menit dihormati")
check(Core.nextDelay(.api, fails: 0, active: true, base: 600) == 120, "aktif mempercepat pilihan yang jarang")
check(Core.nextDelay(.api, fails: 0, active: true, base: 60) == 60, "aktif tidak lebih rapat dari pilihan user")
check(Core.intervalChoices.map { $0.seconds } == [60, 120, 180, 300, 600, 0], "daftar pilihan interval")

// --- token
let tk = Core.parseToken(#"{"claudeAiOauth":{"accessToken":"abc","expiresAt":1796367261331}}"#)
check(tk?.token == "abc", "token terbaca")
check(abs((tk?.expiresAt?.timeIntervalSince1970 ?? 0) - 1796367261.331) < 0.01, "expiresAt ms -> detik")
check(Core.parseToken("{}") == nil && Core.parseToken("x") == nil, "token tidak ada")

// --- statusline (rate_limits dari Claude Code)
let sl = Core.parseStatusline(Data(#"{"ts":1796352374,"rate_limits":{"five_hour":{"used_percentage":40,"resets_at":1796355000},"seven_day":{"used_percentage":23.5,"resets_at":1796889600}}}"#.utf8), tz: jkt)
check(sl?.limits.map { $0.name } == ["Current session", "Current week (all models)"], "nama kartu statusline")
check(sl?.limits[0].used == 40 && sl?.limits[1].used == 24, "persen statusline dibulatkan: \(String(describing: sl?.limits.map { $0.used }))")
check(sl?.limits[0].resets == "Dec 4 at 10:30 (WIB)", "reset five_hour dari epoch: \(sl?.limits[0].resets ?? "nil")")
check(sl?.limits[1].resets == "Dec 10 at 15:00 (WIB)", "reset seven_day dari epoch: \(sl?.limits[1].resets ?? "nil")")
check(sl?.ts == Date(timeIntervalSince1970: 1796352374), "ts data")
check(sl?.account == nil, "tanpa penanda akun -> nil")
let sa = Core.parseStatusline(Data(#"{"ts":5,"account":"aee2","rate_limits":{"seven_day":{"used_percentage":1}}}"#.utf8))
check(sa?.account == "aee2", "penanda akun terbaca")
let se = Core.parseStatusline(Data(#"{"ts":5,"account":"","rate_limits":{"seven_day":{"used_percentage":1}}}"#.utf8))
check(se?.account == nil, "penanda akun kosong -> nil")
check(Core.parseStatusline(Data(#"{"ts":1,"rate_limits":null}"#.utf8)) == nil, "rate_limits null -> nil")
check(Core.parseStatusline(Data("bukan json".utf8)) == nil, "bukan JSON -> nil")
let part = Core.parseStatusline(Data(#"{"ts":5,"rate_limits":{"seven_day":{"used_percentage":150}}}"#.utf8))
check(part?.limits.count == 1 && part?.limits[0].used == 100 && part?.limits[0].resets == "", "satu window saja, clamp 100")

// --- marker waktu di bar (elapsedFraction, remainingText, resetsAt/window terisi)
let t0 = Date(timeIntervalSince1970: 1_000_000)
func ef(_ remain: TimeInterval, _ win: TimeInterval) -> Double? {
    Core.elapsedFraction(resetsAt: t0.addingTimeInterval(remain), window: win, now: t0)
}
check(abs((ef(9000, 18000) ?? -1) - 0.5) < 1e-9, "sisa 2,5 jam dari 5 jam = 50%: \(String(describing: ef(9000, 18000)))")
check(abs((ef(86400, 604800) ?? -1) - 6.0 / 7) < 1e-9, "sisa 1 hari dari 7 = 6/7")
check(ef(-60, 18000) == 1, "lewat reset di-clamp 1")
check(ef(99999, 18000) == 0, "sisa > window di-clamp 0")
check(ef(100, 0) == nil, "window 0 -> nil")
check(Core.elapsedFraction(resetsAt: nil, window: 18000, now: t0) == nil, "tanpa resetsAt -> nil")
check(Core.remainingText(t0.addingTimeInterval(2 * 3600 + 37 * 60 + 10), now: t0) == "2h 37m", "sisa 2h 37m")
check(Core.remainingText(t0.addingTimeInterval(86400 + 4 * 3600 + 120), now: t0) == "1d 4h", "sisa 1d 4h")
check(Core.remainingText(t0.addingTimeInterval(14 * 60), now: t0) == "14m", "sisa 14m")
check(Core.remainingText(t0.addingTimeInterval(20), now: t0) == "<1m", "sisa <1m")
check(r[0].window == 18000 && r[1].window == 604800 && r[2].window == 604800, "window API: session 5h, weekly 7d")
check(r[0].resetsAt == Core.parseISO("2026-12-04T03:29:59.947890+00:00") && r[0].resetsAt != nil, "resetsAt API terisi")
check(sl?.limits[0].window == 18000 && sl?.limits[1].window == 604800, "window statusline")
check(sl?.limits[0].resetsAt == Date(timeIntervalSince1970: 1796355000), "resetsAt statusline dari epoch")
check(part?.limits[0].resetsAt == nil, "tanpa resets_at -> resetsAt nil")

// --- angka ikon Dock dari balok (blockGlyphRects)
func segCount(_ t: String) -> Int { Core.blockGlyphRects(t).rects.count }
check(segCount("8") == 7 && segCount("1") == 2 && segCount("-") == 1 && segCount("0") == 6, "jumlah balok per angka")
check(segCount("100") == 2 + 6 + 6 && segCount("--") == 2 && segCount("x") == 0, "teks multi-digit / tak dikenal")
let g54 = Core.blockGlyphRects("54")
check(abs(g54.width - (2 * Core.blockW + Core.blockGap)) < 1e-9, "lebar dua digit: \(g54.width)")
check(g54.rects.allSatisfy { $0.minX >= 0 && $0.minY >= 0 && $0.maxX <= g54.width + 1e-9 && $0.maxY <= 1 + 1e-9 }, "semua balok di dalam kotak satuan")
check(Core.blockGlyphRects("7").rects.contains { $0.maxY == 1 && $0.width == Core.blockW }, "angka 7 punya batang atas penuh")
check(Core.blockGlyphRects("3").rects.allSatisfy { $0.minX >= Core.blockW - Core.blockT - 1e-9 || $0.width == Core.blockW }, "angka 3 tanpa batang kiri")

// --- pace: pemakaian setara jam berapa (contoh owner: window 10:00-15:00, sekarang 12:00, terpakai 50% -> 12:30)
let pReset = Core.parseISO("2026-12-17T08:00:00+00:00")!   // 15:00 WIB
let pNow = Core.parseISO("2026-12-17T05:00:00+00:00")!     // 12:00 WIB
let p50 = Core.paceInfo(used: 50, resetsAt: pReset, window: Core.sessionWindow, now: pNow, tz: jkt)
check(p50?.over == true && p50?.text.contains("12:30") == true && p50?.text.contains("istirahat 30m") == true, "50% -> 12:30, istirahat 30m: \(p50?.text ?? "nil")")
let p20 = Core.paceInfo(used: 20, resetsAt: pReset, window: Core.sessionWindow, now: pNow, tz: jkt)
check(p20?.over == false && p20?.text.hasPrefix("Aman") == true && p20?.text.contains("selisih 1h 0m") == true, "20% -> 11:00 aman: \(p20?.text ?? "nil")")
let p40 = Core.paceInfo(used: 40, resetsAt: pReset, window: Core.sessionWindow, now: pNow, tz: jkt)
check(p40?.over == false, "40% = pas waktu (12:00) -> tidak over: \(p40?.text ?? "nil")")
let pw = Core.paceInfo(used: 88, resetsAt: pReset, window: Core.weekWindow, now: pNow, tz: jkt)
check(pw?.text.hasPrefix("Aman") == true && pw?.over == false, "weekly aman, tanpa jam masa lalu: \(pw?.text ?? "nil")")
let pwOver = Core.paceInfo(used: 99, resetsAt: pReset, window: Core.weekWindow, now: Core.parseISO("2026-12-11T05:00:00+00:00")!, tz: jkt)
check(pwOver?.over == true && pwOver?.text.contains("Dec 1") == true, "weekly over beda hari pakai tanggal: \(pwOver?.text ?? "nil")")
check(Core.paceInfo(used: 50, resetsAt: pReset, window: 0, now: pNow, tz: jkt) == nil, "window 0 -> nil")
check(Core.paceInfo(used: 50, resetsAt: nil, window: 18000, now: pNow, tz: jkt) == nil, "tanpa resetsAt -> nil")
let pNext = Core.paceInfo(used: 100, resetsAt: pReset, window: Core.weekWindow, now: pNow, tz: jkt)
check(pNext?.over == true && pNext?.text.contains("15:00") == true, "100% weekly = jam reset: \(pNext?.text ?? "nil")")

// --- indicator pace di ikon (window 10:00-15:00, sekarang 12:00 -> garis di 40%)
func pl(_ used: Int, _ now: Date = pNow) -> PaceLevel {
    Core.paceLevel(used: used, resetsAt: pReset, window: Core.sessionWindow, now: now)
}
check(pl(31) == .ok, "31% di bawah 80% garis -> ok")
check(pl(32) == .near && pl(40) == .near, "32% s/d pas garis -> near")
check(pl(41) == .over && pl(100) == .over, "lewat garis -> over")
check(pl(41, pNow.addingTimeInterval(600)) == .near, "angka sama, 10 menit kemudian -> turun ke near")
check(pl(41, pNow.addingTimeInterval(3600)) == .ok, "angka sama, 1 jam kemudian -> ok")
check(pl(0, pReset.addingTimeInterval(-18000)) == .ok, "awal window, pemakaian 0 -> ok")
check(pl(90, pReset) == .ok, "window sudah reset -> ok")
check(Core.paceLevel(used: 90, resetsAt: nil, window: 18000, now: pNow) == .ok, "tanpa resetsAt -> ok")

// --- pilihan limit yang diberi indicator
let lS = Limit(name: "Current session", used: 90, resets: "", resetsAt: pReset, window: Core.sessionWindow)
let lW = Limit(name: "Current week (all models)", used: 85, resets: "", resetsAt: pReset, window: Core.weekWindow)
func ip(_ t: PaceTarget) -> [PaceLevel] {
    let p = Core.iconPace(session: lS, week: lW, target: t, now: pNow); return [p.session, p.week]
}
check(ip(.session) == [.over, .ok], "5 jam saja: \(ip(.session))")
check(ip(.week) == [.ok, .near], "weekly saja: \(ip(.week))")
check(ip(.both) == [.over, .near], "dua-duanya: \(ip(.both))")
let ipNil = Core.iconPace(session: nil, week: nil, target: .both, now: pNow)
check(ipNil.session == .ok && ipNil.week == .ok, "belum ada data -> ok")

print("\(total - failed)/\(total) lulus")
exit(failed == 0 ? 0 : 1)
