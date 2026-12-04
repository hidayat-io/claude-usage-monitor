#!/bin/bash
# Claude Code statusLine: simpan data rate_limits ke ~/.claude/usage-latest.json (dibaca app Claude Usage)
# dan tampilkan ringkasan singkat. Dipanggil Claude Code tiap ada update; harus cepat dan tidak boleh gagal.
#
# Beberapa sesi Claude Code bisa menulis file yang sama, dan sesi idle mengirim data lamanya. Karena itu data di-merge
# per window: yang resets_at-nya lebih baru menang; kalau sama, persen yang lebih tinggi menang (pemakaian hanya naik).
# Window yang resets_at-nya sudah lewat dibuang.
input=$(cat)
out="${CLAUDE_USAGE_FILE:-$HOME/.claude/usage-latest.json}"
new=$(printf '%s' "$input" | jq -c '.rate_limits // null' 2>/dev/null)
[ -z "$new" ] && new=null

if [ "$new" != "null" ]; then
  old=$(jq -c '.rate_limits // null' "$out" 2>/dev/null)
  [ -z "$old" ] && old=null
  merged=$(jq -nc --argjson new "$new" --argjson old "$old" '
    def pick($a; $b):
      if $a == null then $b elif $b == null then $a
      elif ($a.resets_at // 0) != ($b.resets_at // 0) then (if ($a.resets_at // 0) > ($b.resets_at // 0) then $a else $b end)
      elif ($a.used_percentage // 0) >= ($b.used_percentage // 0) then $a else $b end;
    {five_hour: pick($new.five_hour; $old.five_hour), seven_day: pick($new.seven_day; $old.seven_day)}
    | with_entries(select(.value != null and ((.value.resets_at // 9999999999) > now)))' 2>/dev/null)
  if [ -n "$merged" ]; then
    tmp="$out.$$"
    printf '{"ts":%s,"rate_limits":%s}\n' "$(date +%s)" "$merged" > "$tmp" 2>/dev/null && mv "$tmp" "$out" 2>/dev/null
    # Beri tahu app Claude Usage (notifikasi Darwin, instan, tanpa polling); aman kalau app tidak jalan.
    /usr/bin/notifyutil -p local.claude-usage.update >/dev/null 2>&1
  fi
fi

# Model dan effort sesi INI (tiap sesi Claude Code mengirim miliknya sendiri): "Opus 5.5 · medium".
info=$(printf '%s' "$input" | jq -r '[.model.display_name // empty, .effort.level // empty] | join(" · ")' 2>/dev/null)

# Tampilan di status line: "Opus 5.5 · medium · 5h 41% reset 10:30 · 7d 21% reset Dec 10 15:00" (jam lokal 24 jam; tanggal hanya kalau bukan hari ini).
# Diambil dari data hasil merge supaya sama dengan yang dilihat app; kalau belum ada, dari data sesi ini.
show="${merged:-$new}"
[ -z "$show" ] && show=null
limits=$(printf '%s' "$show" | jq -r '
  def when: if . == null then "" else
    ((strflocaltime("%Y%m%d")) as $d | (now | strflocaltime("%Y%m%d")) as $t
     | " reset " + (if $d == $t then strflocaltime("%H:%M") else strflocaltime("%b %d %H:%M") end)) end;
  if . == null then empty else
    [ (.five_hour // empty | select(.used_percentage != null) | "5h \(.used_percentage | round)%" + (.resets_at | when)),
      (.seven_day // empty | select(.used_percentage != null) | "7d \(.used_percentage | round)%" + (.resets_at | when)) ]
    | join(" · ") end' 2>/dev/null)
if [ -n "$info" ] && [ -n "$limits" ]; then printf '%s · %s\n' "$info" "$limits"
elif [ -n "$info" ]; then printf '%s\n' "$info"
elif [ -n "$limits" ]; then printf '%s\n' "$limits"; fi
exit 0
