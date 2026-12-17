#!/bin/bash
# Test merge script statusline. Pakai: ./statusline/test.sh
cd "$(dirname "$0")" || exit 1
T=$(mktemp -d "${TMPDIR:-/tmp}/slt.XXXXXX"); export CLAUDE_USAGE_FILE="$T/u.json"; export CLAUDE_CONFIG_DIR="$T/cfg"; mkdir -p "$T/cfg"; fail=0; n=0
setacct() { printf '{"oauthAccount":{"accountUuid":"%s"}}' "$1" > "$T/cfg/.claude.json"; }
FUT=$(( $(date +%s) + 3600 )); FUT2=$(( FUT + 18000 )); WK=$(( FUT + 400000 )); PAST=$(( $(date +%s) - 100 ))
send() { printf '{"session_id":"%s","rate_limits":%s}' "${2:-s1}" "$1" | ./claude-usage-statusline.sh >/dev/null; }
get()  { jq -r "$1" "$CLAUDE_USAGE_FILE" 2>/dev/null; }
check() { n=$((n+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); echo "GAGAL: $1 (dapat '$2', harusnya '$3')"; fi; }

send "{\"five_hour\":{\"used_percentage\":40,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":21,\"resets_at\":$WK}}"
check "tulis pertama" "$(get .rate_limits.five_hour.used_percentage)" "40"
send "{\"five_hour\":{\"used_percentage\":38,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":20,\"resets_at\":$WK}}"
check "sesi idle (angka lebih rendah) tidak menimpa 5h" "$(get .rate_limits.five_hour.used_percentage)" "40"
check "sesi idle tidak menimpa 7d" "$(get .rate_limits.seven_day.used_percentage)" "21"
send "{\"five_hour\":{\"used_percentage\":41,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":21,\"resets_at\":$WK}}"
check "angka lebih tinggi menang" "$(get .rate_limits.five_hour.used_percentage)" "41"
send "{\"five_hour\":{\"used_percentage\":3,\"resets_at\":$FUT2},\"seven_day\":{\"used_percentage\":22,\"resets_at\":$WK}}"
check "window baru (resets_at lebih baru) menang walau persen lebih rendah" "$(get .rate_limits.five_hour.used_percentage)" "3"
before=$(get .ts); sleep 1
printf '{"model":{}}' | ./claude-usage-statusline.sh >/dev/null
check "input tanpa rate_limits tidak mengubah file" "$(get .ts)" "$before"
send "{\"five_hour\":{\"used_percentage\":90,\"resets_at\":$PAST}}"
check "window kedaluwarsa dibuang dari data baru" "$(get '.rate_limits.five_hour.used_percentage')" "3"
rm -f "$CLAUDE_USAGE_FILE"; send "{\"five_hour\":{\"used_percentage\":90,\"resets_at\":$PAST},\"seven_day\":{\"used_percentage\":5,\"resets_at\":$WK}}"
check "window kedaluwarsa dibuang" "$(get '.rate_limits.five_hour')" "null"
check "window lain tetap ada" "$(get .rate_limits.seven_day.used_percentage)" "5"
rm -f "$CLAUDE_USAGE_FILE"
out=$(printf '{"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":%s}}}' "$FUT" | ./claude-usage-statusline.sh)
[[ "$out" =~ ^5h\ 24%\ reset\ ([A-Z][a-z]{2}\ [0-9]{2}\ )?[0-9]{2}:[0-9]{2}$ ]] && ok=ok || ok="$out"
check "tampilan status line (persen dibulatkan + jam reset)" "$ok" "ok"
# deterministik: zona WIB, epoch jauh di masa depan (1 Jan 2100 00:00 UTC = 07:00 WIB; 8 Jan 2100 = 07:00 WIB)
rm -f "$CLAUDE_USAGE_FILE"
out=$(printf '{"rate_limits":{"five_hour":{"used_percentage":41,"resets_at":4102444800},"seven_day":{"used_percentage":21,"resets_at":4103049600}}}' | TZ=Asia/Jakarta ./claude-usage-statusline.sh)
check "format jam reset 24 jam + tanggal" "$out" "5h 41% reset Jan 01 07:00 · 7d 21% reset Jan 08 07:00"
rm -f "$CLAUDE_USAGE_FILE"
out=$(printf '{"rate_limits":{"five_hour":{"used_percentage":41}}}' | ./claude-usage-statusline.sh)
check "tanpa resets_at tidak error" "$out" "5h 41%"
out=$(printf '{"model":{}}' | CLAUDE_USAGE_FILE="$T/none.json" ./claude-usage-statusline.sh)
check "tanpa rate_limits -> kosong" "$out" ""
# --- ganti akun: data akun lama tidak boleh menang
rm -f "$CLAUDE_USAGE_FILE"; setacct AAAA
send "{\"five_hour\":{\"used_percentage\":10,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":100,\"resets_at\":$(( WK + 100000 ))}}"
check "akun A: weekly 100% tersimpan" "$(get .rate_limits.seven_day.used_percentage)" "100"
check "akun A: penanda akun tersimpan" "$(get .account)" "AAAA"
send "{\"five_hour\":{\"used_percentage\":9,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":100,\"resets_at\":$(( WK + 100000 ))}}"
check "akun A: merge tetap jalan (sesi idle tidak menimpa)" "$(get .rate_limits.five_hour.used_percentage)" "10"
setacct BBBB
send "{\"five_hour\":{\"used_percentage\":2,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":0,\"resets_at\":$WK}}"
check "ganti ke akun B: weekly 100% milik A dibuang" "$(get .rate_limits.seven_day.used_percentage)" "0"
check "ganti ke akun B: 5h ikut akun B" "$(get .rate_limits.five_hour.used_percentage)" "2"
check "ganti ke akun B: penanda akun ikut B" "$(get .account)" "BBBB"
# file dari versi lama (tanpa penanda akun) tidak dipercaya kalau akun sekarang diketahui
printf '{"ts":1,"rate_limits":{"seven_day":{"used_percentage":100,"resets_at":%s}}}' "$(( WK + 100000 ))" > "$CLAUDE_USAGE_FILE"
send "{\"seven_day\":{\"used_percentage\":0,\"resets_at\":$WK}}"
check "file lama tanpa penanda akun dibuang" "$(get .rate_limits.seven_day.used_percentage)" "0"
rm -f "$T/cfg/.claude.json"
# --- sesi basi: sesi idle mengirim ulang rate_limits lama (mis. milik akun lama) tidak boleh menimpa data segar
rm -f "$CLAUDE_USAGE_FILE" "$CLAUDE_USAGE_FILE.seen"; setacct AAAA
OLD7="{\"five_hour\":{\"used_percentage\":5,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":100,\"resets_at\":$(( WK + 100000 ))}}"
NEW7="{\"five_hour\":{\"used_percentage\":2,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":0,\"resets_at\":$WK}}"
send "$NEW7" fresh1
check "sesi segar menulis weekly 0%" "$(get .rate_limits.seven_day.used_percentage)" "0"
send "$OLD7" stale1
check "sesi basi pertama kali terlihat: konflik window ditolak" "$(get .rate_limits.seven_day.used_percentage)" "0"
send "$OLD7" stale1
check "sesi basi mengirim ulang data sama: diabaikan" "$(get .rate_limits.seven_day.used_percentage)" "0"
send "$NEW7" fresh1
check "sesi segar tetap menang" "$(get .rate_limits.seven_day.used_percentage)" "0"
# nyangkut: file sudah terlanjur berisi data basi; sesi segar yang datanya berubah harus memperbaikinya
printf '{"ts":1,"account":"AAAA","rate_limits":%s}' "$OLD7" > "$CLAUDE_USAGE_FILE"
NEW7B="{\"five_hour\":{\"used_percentage\":3,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":0,\"resets_at\":$WK}}"
send "$NEW7B" fresh1
check "data basi yang terlanjur nyangkut dikoreksi oleh sesi segar" "$(get .rate_limits.seven_day.used_percentage)" "0"
check "reset weekly ikut data segar" "$(get .rate_limits.seven_day.resets_at)" "$WK"
rm -f "$T/cfg/.claude.json"
# --- model dan effort
rm -f "$CLAUDE_USAGE_FILE"
out=$(printf '{"model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"effort":{"level":"medium"},"rate_limits":{"five_hour":{"used_percentage":41,"resets_at":4102444800},"seven_day":{"used_percentage":21,"resets_at":4103049600}}}' | TZ=Asia/Jakarta ./claude-usage-statusline.sh)
check "model + effort + limit" "$out" "Opus 5.5 · medium · 5h 41% reset Jan 01 07:00 · 7d 21% reset Jan 08 07:00"
out=$(printf '{"model":{"display_name":"Sonnet 5.5"},"effort":{"level":"high"}}' | CLAUDE_USAGE_FILE="$T/none2.json" ./claude-usage-statusline.sh)
check "model + effort tanpa rate_limits" "$out" "Sonnet 5.5 · high"
out=$(printf '{"model":{"display_name":"Haiku 5.5"}}' | CLAUDE_USAGE_FILE="$T/none3.json" ./claude-usage-statusline.sh)
check "model tanpa effort" "$out" "Haiku 5.5"
out=$(printf '{"effort":{"level":"low"},"rate_limits":{"five_hour":{"used_percentage":9}}}' | CLAUDE_USAGE_FILE="$T/none4.json" ./claude-usage-statusline.sh)
check "effort tanpa model" "$out" "low · 5h 9%"
# --- sesi yang belum dikenal (mis. milik akun lain, window sama) tidak boleh menaikkan angka; hanya sesi yang terlihat berubah (aktif)
rm -f "$CLAUDE_USAGE_FILE" "$CLAUDE_USAGE_FILE.seen"
send "{\"five_hour\":{\"used_percentage\":9,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":1,\"resets_at\":$WK}}" aktif
send "{\"five_hour\":{\"used_percentage\":9,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":41,\"resets_at\":$WK}}" asing
check "sesi asing (belum dikenal) tidak menaikkan 7d window sama" "$(get .rate_limits.seven_day.used_percentage)" "1"
send "{\"five_hour\":{\"used_percentage\":10,\"resets_at\":$FUT},\"seven_day\":{\"used_percentage\":2,\"resets_at\":$WK}}" aktif
check "sesi aktif (angka berubah) boleh menaikkan 7d" "$(get .rate_limits.seven_day.used_percentage)" "2"
echo "$((n-fail))/$n lulus"; rm -rf "$T"; exit $fail
