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

print("\(total - failed)/\(total) lulus")
exit(failed == 0 ? 0 : 1)
