#!/bin/bash
# Test merge script statusline. Pakai: ./statusline/test.sh
cd "$(dirname "$0")" || exit 1
T=$(mktemp -d); export CLAUDE_USAGE_FILE="$T/u.json"; fail=0; n=0
FUT=$(( $(date +%s) + 3600 )); FUT2=$(( FUT + 18000 )); WK=$(( FUT + 400000 )); PAST=$(( $(date +%s) - 100 ))
send() { printf '{"rate_limits":%s}' "$1" | ./claude-usage-statusline.sh >/dev/null; }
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
echo "$((n-fail))/$n lulus"; rm -rf "$T"; exit $fail
