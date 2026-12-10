import Cocoa

// Claude Usage (native, tanpa WebKit/Python): ambil limit dari endpoint resmi Anthropic,
// gambar angka di ikon Dock, dan tampilkan window detail yang dibuat hanya saat diklik.

enum APIResult { case ok([Limit]), rate(TimeInterval), unauthorized, fail(String) }

final class BarView: NSView {
    var used = 0 { didSet { needsDisplay = true } }
    var fill = NSColor.systemGreen
    override func draw(_ dirtyRect: NSRect) {
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        fill.setFill()
        var f = bounds
        f.size.width = bounds.width * CGFloat(min(max(used, 0), 100)) / 100
        NSBezierPath(roundedRect: f, xRadius: 5, yRadius: 5).fill()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let apiURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral   // tanpa cache/cookie di disk
        c.timeoutIntervalForRequest = 20
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    // State (hanya diubah di main thread)
    var limits: [Limit] = []
    var updatedAt: Date?
    var error: String?
    var loading = false
    var fails = 0
    var backoffUntil = Date.distantPast
    var lastCall = Date.distantPast
    var timer: Timer?
    var token: (token: String, expiresAt: Date?)?
    var tokenReadAt = Date.distantPast
    var lastIconKey = ""
    var account: String?   // accountUuid pemilik data yang sedang tampil (dari file statusline)
    // Pilihan auto refresh user (detik, 0 = manual saja), disimpan di UserDefaults.
    var baseInterval: TimeInterval = {
        let v = UserDefaults.standard.object(forKey: "refreshInterval") as? Double
        return v ?? Core.interval
    }()
    var intervalPopup = NSPopUpButton()

    // UI (dibuat saat window dibuka, dibuang saat ditutup)
    var window: NSWindow?
    var root = NSStackView()
    var statusLabel = NSTextField(labelWithString: "")
    var errorLabel = NSTextField(wrappingLabelWithString: "")
    var cardsStack = NSStackView()
    var refreshButton = NSButton()
    let timeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        // Script statusLine Claude Code memberi tahu lewat notifikasi Darwin tiap menulis data baru (tanpa polling).
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(), { _, observer, _, _, _ in
                guard let observer = observer else { return }
                let me = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { _ = me.loadStatusline() }
            }, "local.claude-usage.update" as CFString, nil, .deliverImmediately)
        updateIcon()
        refresh(manual: false)
        // Bangun dari tidur: tunggu jaringan naik sebentar lalu refresh.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self?.baseInterval != 0 { self?.refresh(manual: false) } }
        }
    }

    // MARK: polling

    func schedule(_ delay: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.tick() }
        t.tolerance = min(delay * 0.1, 10)       // izinkan macOS menggabung wakeup (hemat energi)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick() {
        // Kalau user lama tidak menyentuh Mac dan window tertutup, jarangkan polling.
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if idle > 600 && window == nil { schedule(Core.cliInterval); return }
        refresh(manual: false)
    }

    /// Sumber utama: data yang didorong Claude Code lewat statusLine (realtime, tanpa menyentuh endpoint yang kena rate limit).
    /// Return true kalau ada data segar (< 10 menit) dan sudah dipakai.
    @discardableResult
    func loadStatusline() -> Bool {
        let path = NSHomeDirectory() + "/.claude/usage-latest.json"
        guard let data = FileManager.default.contents(atPath: path), let r = Core.parseStatusline(data),
              Date().timeIntervalSince(r.ts) < Core.statuslineFreshness else { return false }
        if let a = r.account, a != account {
            // Akun berganti (login ulang): buang semua milik akun lama (kartu, token cache, backoff 429) supaya tidak tercampur.
            if account != nil { limits = []; token = nil; fails = 0; backoffUntil = .distantPast; lastCall = .distantPast }
            account = a
        }
        let names = Set(r.limits.map { $0.name })
        limits = r.limits + limits.filter { !names.contains($0.name) && $0.name != "Current session" && !$0.name.contains("all models") }
        updatedAt = r.ts
        error = nil
        updateIcon()
        render()
        return true
    }

    func refresh(manual: Bool) {
        if loading { return }
        if loadStatusline() {                      // data segar dari Claude Code: tidak perlu menyentuh API
            if baseInterval == 0 { timer?.invalidate(); timer = nil } else { schedule(baseInterval) }
            return
        }
        let now = Date()
        if now < backoffUntil {                   // masa backoff 429: jangan ketuk API
            schedule(backoffUntil.timeIntervalSince(now) + 1)
            return
        }
        if manual && now.timeIntervalSince(lastCall) < Core.minGap { return }
        loading = true
        lastCall = now
        render()
        fetchAPI { [weak self] res in DispatchQueue.main.async { self?.handle(res) } }
    }

    func handle(_ res: APIResult) {
        switch res {
        case .ok(let l):
            let changed = !limits.isEmpty && l.map { $0.used } != limits.map { $0.used }
            fails = 0; limits = l; updatedAt = Date(); error = nil
            finish(Core.nextDelay(.api, fails: 0, active: changed, base: baseInterval == 0 ? Core.interval : baseInterval))
        case .rate(let ra):
            fails += 1
            let d = Core.nextDelay(.rate, fails: fails, retryAfter: ra)
            backoffUntil = Date().addingTimeInterval(d)
            error = "Kena rate limit Anthropic (429), coba lagi otomatis dalam \(Int(d)) dtk"
            finish(d)
        case .unauthorized, .fail:
            if case .unauthorized = res { token = nil }   // baca ulang keychain; CLI akan menyegarkan token
            runCLI { [weak self] parsed, msg in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if !parsed.isEmpty { self.limits = parsed; self.updatedAt = Date(); self.error = nil }
                    else { self.error = msg }
                    self.finish(Core.nextDelay(.cli, fails: 0))
                }
            }
        }
    }

    func finish(_ delay: TimeInterval) {
        loading = false
        if baseInterval == 0 && Date() >= backoffUntil { timer?.invalidate(); timer = nil }   // manual saja
        else { schedule(delay) }
        updateIcon()
        render()
    }

    // MARK: sumber data

    func currentToken() -> String? {
        if let t = token, (t.expiresAt ?? .distantFuture) > Date().addingTimeInterval(60),
           Date().timeIntervalSince(tokenReadAt) < 300 { return t.token }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let raw = String(data: data, encoding: .utf8), let t = Core.parseToken(raw) else { return nil }
        token = t
        tokenReadAt = Date()
        return t.token
    }

    func fetchAPI(_ done: @escaping (APIResult) -> Void) {
        guard let tok = currentToken() else { return done(.fail("token Claude Code tidak ditemukan di keychain")) }
        var req = URLRequest(url: apiURL)
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-cli/usage-monitor", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: req) { data, resp, err in
            if let h = resp as? HTTPURLResponse {
                if h.statusCode == 429 {
                    return done(.rate(Double(h.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0))
                }
                if h.statusCode == 401 { return done(.unauthorized) }
                if h.statusCode != 200 { return done(.fail("API: HTTP \(h.statusCode)")) }
            }
            guard let data = data else { return done(.fail("API: \(err?.localizedDescription ?? "respons kosong")")) }
            let l = Core.parseAPI(data)
            done(l.isEmpty ? .fail("respons API tanpa data limit") : .ok(l))
        }.resume()
    }

    /// Cadangan (lambat ~50 dtk): `claude -p /usage`, hanya dipakai kalau API gagal.
    func runCLI(_ done: @escaping ([Limit], String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["claude", "-p", "/usage"]
            var env = ProcessInfo.processInfo.environment
            let extra = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin", "/bin"]
            env["PATH"] = (extra + [env["PATH"] ?? ""]).joined(separator: ":")
            p.environment = env
            p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return done([], "perintah `claude` tidak ditemukan") }
            let killer = DispatchWorkItem { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 180, execute: killer)
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            p.waitUntilExit()
            killer.cancel()
            let parsed = Core.parseCLI(out)
            done(parsed, parsed.isEmpty ? "API gagal dan /usage tidak mengembalikan data" : "")
        }
    }

    // MARK: ikon Dock

    static func tint(_ used: Int?) -> NSColor {
        guard let u = used else { return NSColor(white: 0.75, alpha: 1) }
        return u >= 90 ? NSColor(red: 1.00, green: 0.33, blue: 0.30, alpha: 1)
             : u >= 70 ? NSColor(red: 1.00, green: 0.78, blue: 0.10, alpha: 1)
             : NSColor(red: 0.30, green: 0.88, blue: 0.52, alpha: 1)
    }

    // Warna untuk window: mengikuti tema. Mode terang memakai nada lebih gelap supaya kontras di atas kartu abu-abu muda;
    // mode gelap memakai nada cerah yang sama dengan ikon.
    static func windowTint(_ used: Int) -> NSColor {
        let (light, dark): (NSColor, NSColor) =
            used >= 90 ? (NSColor(red: 0.78, green: 0.12, blue: 0.10, alpha: 1), NSColor(red: 1.00, green: 0.38, blue: 0.34, alpha: 1))
          : used >= 70 ? (NSColor(red: 0.66, green: 0.40, blue: 0.00, alpha: 1), NSColor(red: 1.00, green: 0.78, blue: 0.10, alpha: 1))
          : (NSColor(red: 0.05, green: 0.50, blue: 0.22, alpha: 1), NSColor(red: 0.30, green: 0.88, blue: 0.52, alpha: 1))
        return NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    func updateIcon() {
        let s = limits.first { $0.name == "Current session" }?.used
        let w = limits.first { $0.name.contains("all models") }?.used
        let key = "\(s ?? -1)/\(w ?? -1)"
        if key == lastIconKey { return }     // gambar ulang hanya kalau angka berubah
        lastIconKey = key
        NSApp.applicationIconImage = Self.makeIcon(session: s, week: w)
    }

    // Dua angka besar tanpa label/%/background: atas = limit 5 jam, bawah = weekly (persen terpakai).
    static let outlineWidth: CGFloat = 16

    static func makeIcon(session: Int?, week: Int?) -> NSImage {
        return NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
            let ctx = NSGraphicsContext.current!.cgContext
            func line(_ text: String, _ size: CGFloat) -> (CTLine, CGRect) {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: size, weight: .black),
                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
                let l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
                return (l, CTLineGetBoundsWithOptions(l, .useGlyphPathBounds))
            }
            func row(_ used: Int?, centerY: CGFloat) {
                let text = used.map { String($0) } ?? "--"
                let probe = line(text, 400).1
                let size = 400 * min(480 / probe.width, 232 / probe.height)
                let (l, b) = line(text, size)
                let pos = CGPoint(x: 256 - b.midX, y: centerY - b.midY)
                // Outline gelap + shadow tipis: angka tetap terbaca di atas background apa pun (terang, gelap, merah).
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: NSColor(white: 0, alpha: 0.6).cgColor)
                ctx.setTextDrawingMode(.stroke)
                ctx.setLineJoin(.round)
                ctx.setLineWidth(outlineWidth)
                ctx.setStrokeColor(NSColor(white: 0.04, alpha: 0.92).cgColor)
                ctx.textPosition = pos
                CTLineDraw(l, ctx)
                ctx.restoreGState()
                ctx.saveGState()
                ctx.setTextDrawingMode(.fill)
                ctx.setFillColor(tint(used).cgColor)
                ctx.textPosition = pos
                CTLineDraw(l, ctx)
                ctx.restoreGState()
            }
            row(session, centerY: 384)
            row(week, centerY: 128)
            return true
        }
    }

    // MARK: window detail (dibuat saat dibuka, dibuang saat ditutup)

    static func title(_ name: String) -> String {
        if name == "Current session" { return "Session (5 jam)" }
        if name == "Current week (all models)" { return "Weekly (all models)" }
        if name.hasPrefix("Current week (") { return "Weekly (" + name.dropFirst("Current week (".count) }
        return name.replacingOccurrences(of: "Current ", with: "").capitalized
    }

    func showWindow() {
        if window == nil { buildWindow() }
        render()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !loading, Date().timeIntervalSince(updatedAt ?? .distantPast) > 30 { refresh(manual: false) }
    }

    func buildWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Claude Usage"
        w.isReleasedWhenClosed = false
        w.delegate = self
        root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        statusLabel = NSTextField(labelWithString: "")
        statusLabel.textColor = .secondaryLabelColor
        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 368
        cardsStack = NSStackView()
        cardsStack.orientation = .vertical
        cardsStack.alignment = .leading
        cardsStack.spacing = 10
        refreshButton = NSButton(title: "Refresh sekarang", target: self, action: #selector(refreshTapped))
        refreshButton.bezelStyle = .rounded
        let optLabel = NSTextField(labelWithString: "Auto refresh:")
        optLabel.textColor = .secondaryLabelColor
        intervalPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        intervalPopup.addItems(withTitles: Core.intervalChoices.map { $0.label })
        let idx = Core.intervalChoices.firstIndex { $0.seconds == baseInterval } ?? 2
        intervalPopup.selectItem(at: idx)
        intervalPopup.target = self
        intervalPopup.action = #selector(intervalChanged)
        let optRow = NSStackView(views: [optLabel, intervalPopup])
        optRow.orientation = .horizontal
        optRow.spacing = 8
        [statusLabel, errorLabel, cardsStack, refreshButton, optRow].forEach { root.addArrangedSubview($0) }
        w.contentView = root
        w.center()
        window = w
    }

    func card(_ l: Limit) -> NSView {
        let tint = Self.windowTint(l.used)
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 6
        box.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.10).cgColor
        box.layer?.cornerRadius = 10
        let name = NSTextField(labelWithString: Self.title(l.name))
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        let val = NSTextField(labelWithString: "\(l.used)% terpakai · \(l.left)% sisa")
        val.font = .monospacedDigitSystemFont(ofSize: 17, weight: .bold)
        val.textColor = tint
        let bar = BarView()
        bar.used = l.used
        bar.fill = tint
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.heightAnchor.constraint(equalToConstant: 10).isActive = true
        bar.widthAnchor.constraint(equalToConstant: 344).isActive = true
        let rs = NSTextField(labelWithString: l.resets.isEmpty ? "" : "Reset \(l.resets)")
        rs.font = .systemFont(ofSize: 11.5)
        rs.textColor = .secondaryLabelColor
        [name, val, bar, rs].forEach { box.addArrangedSubview($0) }
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 368).isActive = true
        return box
    }

    func render() {
        guard let w = window else { return }
        if loading { statusLabel.stringValue = "Mengambil data…" }
        else if let u = updatedAt { statusLabel.stringValue = "Update terakhir: \(timeFmt.string(from: u))" }
        else { statusLabel.stringValue = "Belum ada data" }
        errorLabel.stringValue = error.map { "Gagal refresh: \($0)" + (updatedAt != nil ? " (angka di bawah stale)" : "") } ?? ""
        errorLabel.isHidden = error == nil
        cardsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        limits.forEach { cardsStack.addArrangedSubview(card($0)) }
        refreshButton.isEnabled = !loading
        w.contentView?.layoutSubtreeIfNeeded()
        w.setContentSize(NSSize(width: 400, height: root.fittingSize.height))
    }

    func windowWillClose(_ n: Notification) { window = nil }   // bebaskan semua view

    // MARK: menu & event

    @objc func refreshTapped() { refresh(manual: true) }

    @objc func intervalChanged() {
        let secs = Core.intervalChoices[intervalPopup.indexOfSelectedItem].seconds
        baseInterval = secs
        UserDefaults.standard.set(secs, forKey: "refreshInterval")
        if loading { return }                       // siklus yang sedang jalan akan menjadwalkan sendiri
        if secs == 0 { timer?.invalidate(); timer = nil }
        else if Date() >= backoffUntil { schedule(secs) }   // masa backoff 429 tidak dipotong
    }

    func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let m = NSMenu(); appItem.submenu = m
        m.addItem(withTitle: "Refresh sekarang", action: #selector(refreshTapped), keyEquivalent: "r").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Tutup window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        m.addItem(withTitle: "Keluar dari Claude Usage", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = main
    }

    // Klik ikon Dock -> buka window detail.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let w = window, w.isMiniaturized { w.deminiaturize(nil) }
        showWindow()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
