#!/usr/bin/env python3
"""Monitor limit Claude: panggil `claude -p "/usage"` tiap 5 menit + tombol refresh manual.

Jalankan:  python3 usage_monitor.py   lalu buka http://127.0.0.1:8765
Hanya stdlib, listen di 127.0.0.1 saja. Angka berasal dari /usage resmi (bukan estimasi log lokal).
"""
import json
import re
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST, PORT = "127.0.0.1", 8765
INTERVAL = 180          # detik, auto refresh jalur API (endpoint di-rate-limit Anthropic, jangan terlalu rapat)
CLI_INTERVAL = 300      # detik, kalau terpaksa lewat `claude -p /usage` (lambat)
MAX_BACKOFF = 900       # detik, batas backoff kalau kena 429
MIN_GAP = 10            # detik, jarak minimum antar panggilan API (anti spam tombol)
CMD_TIMEOUT = 180       # detik, batas satu panggilan /usage
LINE_RE = re.compile(r"^(Current [^:]+):\s*(\d+)% used(?:\s*·\s*resets (.+))?$")

state = {"limits": [], "updated_at": None, "error": None, "loading": False, "next_at": None}
state_lock = threading.Lock()
run_lock = threading.Lock()   # cegah dua panggilan /usage bersamaan
wake = threading.Event()      # dibangunkan tombol refresh


AMPM_RE = re.compile(r"\b(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b", re.I)


def to_24h(text):
    """'3pm' / '10:30am' -> '15:00' / '10:30' (output CLI /usage memakai am/pm)."""
    def conv(m):
        h, mi, ap = int(m.group(1)) % 12, m.group(2) or "00", m.group(3).lower()
        return f"{h + (12 if ap == 'pm' else 0):02d}:{mi}"
    return AMPM_RE.sub(conv, text)


def parse_usage(text):
    """Ambil baris 'Current ...: N% used · resets ...' dari output /usage."""
    limits = []
    for raw in text.splitlines():
        m = LINE_RE.match(raw.strip())
        if m:
            used = int(m.group(2))
            limits.append({"name": m.group(1), "used": used, "left": 100 - used,
                           "resets": to_24h((m.group(3) or "").strip())})
    return limits


API_URL = "https://api.anthropic.com/api/oauth/usage"


def parse_api(data):
    """Petakan respons /api/oauth/usage ke format kartu yang sama dengan /usage."""
    limits = []
    for l in data.get("limits") or []:
        kind, used = l.get("kind"), l.get("percent")
        if used is None:
            continue
        if kind == "session":
            name = "Current session"
        elif kind == "weekly_all":
            name = "Current week (all models)"
        elif kind == "weekly_scoped":
            model = ((l.get("scope") or {}).get("model") or {}).get("display_name")
            name = f"Current week ({model or 'scoped'})"
        else:
            continue
        resets = ""
        if l.get("resets_at"):
            t = datetime.fromisoformat(l["resets_at"]).astimezone()
            resets = f"{t.strftime('%b')} {t.day} at {t.strftime('%H:%M')} ({t.tzname()})"
        limits.append({"name": name, "used": int(used), "left": 100 - int(used), "resets": resets})
    return limits


def fetch_usage_api():
    """Jalur cepat (<1 dtk): endpoint resmi Anthropic dengan token login Claude Code di keychain.
    Return (limits, error, retry_after); retry_after tidak None hanya untuk 429."""
    try:
        raw = subprocess.run(["security", "find-generic-password", "-s", "Claude Code-credentials", "-w"],
                             capture_output=True, text=True, timeout=10).stdout
        token = json.loads(raw)["claudeAiOauth"]["accessToken"]
        req = urllib.request.Request(API_URL, headers={
            "Authorization": f"Bearer {token}", "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "claude-cli/usage-monitor"})
        limits = parse_api(json.load(urllib.request.urlopen(req, timeout=20)))
        return (limits, None, None) if limits else (None, "respons API tanpa data limit", None)
    except urllib.error.HTTPError as e:
        if e.code == 429:
            try:
                ra = int(e.headers.get("Retry-After", "0"))
            except ValueError:
                ra = 0
            return None, "kena rate limit Anthropic (429)", ra
        return None, f"API: HTTP {e.code}", None
    except Exception as e:  # token kedaluwarsa, offline, format berubah -> fallback ke CLI
        return None, f"API: {type(e).__name__}", None


def next_delay(kind, fails, retry_after=0):
    """Jeda sebelum panggilan berikutnya. kind: 'api' | 'cli' | 'rate' (429)."""
    if kind == "api":
        return INTERVAL
    if kind == "cli":
        return CLI_INTERVAL
    return min(MAX_BACKOFF, max(retry_after, 120 * 2 ** max(fails - 1, 0)))


def fetch_usage(fails):
    """API cepat dulu; kalau 429 -> backoff (tanpa CLI, supaya tidak menambah beban);
    kalau gagal biasa -> `claude -p /usage` (lambat). Return (limits, error, delay, fails)."""
    limits, err, ra = fetch_usage_api()
    if limits:
        return limits, None, next_delay("api", 0), 0
    if ra is not None:
        fails += 1
        d = next_delay("rate", fails, ra)
        return None, f"{err}, coba lagi otomatis dalam {d} dtk", d, fails
    limits, err = fetch_usage_cli()
    return limits, err, next_delay("cli", 0), 0


def fetch_usage_cli():
    """Jalankan /usage lewat CLI. Return (limits, error)."""
    try:
        # cwd netral supaya tidak memuat CLAUDE.md project mana pun
        p = subprocess.run(["claude", "-p", "/usage"], capture_output=True, text=True,
                           timeout=CMD_TIMEOUT, cwd=tempfile.gettempdir())
    except subprocess.TimeoutExpired:
        return None, f"/usage timeout ({CMD_TIMEOUT} detik)"
    except FileNotFoundError:
        return None, "perintah `claude` tidak ditemukan di PATH"
    limits = parse_usage(p.stdout)
    if not limits:
        return None, (p.stderr.strip() or p.stdout.strip() or "output /usage kosong")[:300]
    return limits, None


fails = 0
backoff_until = 0.0
last_call = 0.0


def refresh():
    """Satu siklus refresh. Return jeda (detik) sebelum siklus berikutnya."""
    global fails, backoff_until, last_call
    if not run_lock.acquire(blocking=False):
        return INTERVAL  # sudah ada yang jalan
    try:
        now = time.time()
        if now < backoff_until:                      # masih masa backoff 429: jangan ketuk API
            wait = int(backoff_until - now) + 1
            with state_lock:
                state["loading"] = False
                state["next_at"] = backoff_until
            return wait
        if now - last_call < MIN_GAP:                # klik beruntun: pakai data yang ada
            with state_lock:
                state["loading"] = False
            return INTERVAL
        with state_lock:
            state["loading"] = True
        last_call = now
        limits, err, delay, fails = fetch_usage(fails)
        if fails:
            backoff_until = time.time() + delay
        with state_lock:
            state["loading"] = False
            state["next_at"] = time.time() + delay
            if err:
                state["error"] = err   # angka lama tetap ditampilkan (stale)
            else:
                state.update(limits=limits, error=None, updated_at=time.time())
        return delay
    finally:
        run_lock.release()


def loop():
    while True:
        delay = refresh()
        wake.wait(delay)
        wake.clear()


PAGE = """<!doctype html><html lang="id"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Claude Usage</title>
<style>
:root{--bg:#fff;--fg:#1b1b1f;--mut:#6b6b76;--card:#f4f4f7;--track:#dcdce3;--ok:#2e9d5b;--warn:#d99a00;--bad:#d9382f}
@media(prefers-color-scheme:dark){:root{--bg:#16161a;--fg:#ececf1;--mut:#9a9aa6;--card:#202026;--track:#34343c}}
body{margin:0;background:var(--bg);color:var(--fg);font:15px -apple-system,system-ui,sans-serif}
main{max-width:520px;margin:0 auto;padding:20px 16px}
h1{font-size:18px;margin:0 0 4px}.sub{color:var(--mut);font-size:13px;margin-bottom:16px}
.card{background:var(--card);border-radius:12px;padding:14px 16px;margin-bottom:12px}
.row{display:flex;justify-content:space-between;align-items:baseline;gap:8px}
.name{font-weight:600}.left{font-size:22px;font-weight:700}
.track{height:10px;background:var(--track);border-radius:6px;margin:10px 0 6px;overflow:hidden}
.fill{height:100%;border-radius:6px;transition:width .4s}
.meta{color:var(--mut);font-size:12.5px}
button{font:inherit;font-weight:600;padding:9px 16px;border-radius:8px;border:0;background:#4a5cf0;color:#fff;cursor:pointer}
button:disabled{opacity:.55;cursor:wait}
.err{background:#d9382f22;color:var(--bad);padding:10px 12px;border-radius:8px;margin-bottom:12px;font-size:13px}
.bar{display:flex;gap:12px;align-items:center;margin-top:4px}
</style></head><body><main>
<h1>Claude usage</h1><div class="sub" id="sub">memuat…</div>
<div id="err"></div><div id="cards"></div>
<div class="bar"><button id="btn">Refresh sekarang</button><span class="meta" id="next"></span></div>
</main><script>
const $=id=>document.getElementById(id);let S=null;
const color=u=>u>=90?'var(--bad)':u>=70?'var(--warn)':'var(--ok)';
const ago=t=>{if(!t)return'belum pernah';const s=Math.round(Date.now()/1000-t);return s<60?s+' dtk lalu':Math.floor(s/60)+' mnt lalu'};
function render(){if(!S)return;
 $('sub').textContent='Update terakhir: '+ago(S.updated_at);
 $('err').innerHTML=S.error?'<div class="err">Gagal refresh: '+S.error.replace(/[<>&]/g,'')+(S.updated_at?' (angka di bawah stale)':'')+'</div>':'';
 $('cards').innerHTML=S.limits.map(l=>`<div class="card"><div class="row"><span class="name">${l.name.replace('Current ','')}</span><span class="left" style="color:${color(l.used)}">${l.left}% sisa</span></div>
 <div class="track"><div class="fill" style="width:${l.used}%;background:${color(l.used)}"></div></div>
 <div class="meta">${l.used}% terpakai${l.resets?' · reset '+l.resets:''}</div></div>`).join('')||(S.loading?'':'<div class="meta">Belum ada data.</div>');
 $('btn').disabled=S.loading;$('btn').textContent=S.loading?'Mengambil /usage…':'Refresh sekarang';
 $('next').textContent=S.next_at&&!S.loading?'auto refresh dalam '+Math.max(0,Math.round(S.next_at-Date.now()/1000))+' dtk':'';
 const m=S.limits[0];document.title=m?`${m.left}% sisa · Claude`:'Claude Usage';}
async function poll(){try{S=await (await fetch('/state')).json();}catch(e){}render();}
$('btn').onclick=async()=>{$('btn').disabled=true;$('btn').textContent='Mengambil /usage…';await fetch('/refresh',{method:'POST'});poll();};
poll();setInterval(poll,2000);
</script></body></html>"""


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/state":
            with state_lock:
                self._send(200, json.dumps(state), "application/json")
        elif self.path in ("/", "/index.html"):
            self._send(200, PAGE, "text/html; charset=utf-8")
        else:
            self._send(404, "not found", "text/plain")

    def do_POST(self):
        if self.path == "/refresh":
            wake.set()  # loop langsung refresh, tidak menunggu 5 menit
            with state_lock:
                state["loading"] = True
            self._send(200, "{}", "application/json")
        else:
            self._send(404, "not found", "text/plain")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    threading.Thread(target=loop, daemon=True).start()
    print(f"Claude usage monitor: http://{HOST}:{PORT}  (Ctrl+C untuk berhenti)")
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
