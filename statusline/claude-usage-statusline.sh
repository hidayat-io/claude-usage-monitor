#!/bin/bash
# Claude Code statusLine: simpan data rate_limits ke ~/.claude/usage-latest.json (dibaca app Claude Usage)
# dan tampilkan ringkasan singkat. Dipanggil Claude Code tiap ada update, dan prosesnya DIBATALKAN kalau update
# berikutnya masuk, jadi harus cepat dan tidak boleh meninggalkan temp file. Di Mac yang sedang berat setiap fork bisa
# makan ratusan ms, jadi sebisa mungkin pakai builtin bash (read, regex, $(<file)) dan hanya 1x jq.
#
# Masalah yang dijaga:
# 1. Sesi idle tetap mengirim rate_limits TERAKHIR yang pernah dilihatnya (bisa basi, bahkan milik akun lama) tiap script
#    dipanggil. Data hanya dianggap segar kalau BERUBAH dibanding kiriman sebelumnya dari sesi yang sama; kiriman yang
#    sama persis diabaikan. Sesi yang baru pertama terlihat belum terpercaya: konflik window ditolak.
# 2. Beberapa sesi (satu akun) menulis file yang sama: window yang sama -> persen tertinggi menang (pemakaian hanya naik);
#    window beda (resets_at beda) -> kiriman segar menang (rollover atau akun lain), kiriman belum terpercaya kalah
#    selama window tersimpan belum lewat. Window yang resets_at-nya sudah lewat dibuang.
# 3. Data ditandai accountUuid pemiliknya; akun berubah -> data lama dibuang total.
IFS= read -r -d '' input
out="${CLAUDE_USAGE_FILE:-$HOME/.claude/usage-latest.json}"
seen="$out.seen"
tmp="$out.$$"; stmp="$seen.$$"
trap 'rm -f "$tmp" "$stmp"' EXIT TERM INT HUP

cfg="$HOME/.claude.json"; [ -n "$CLAUDE_CONFIG_DIR" ] && cfg="$CLAUDE_CONFIG_DIR/.claude.json"
# accountUuid dibaca dengan regex bash (tanpa fork): "oauthAccount": { ... "accountUuid": "<uuid>"
acct=""
if [ -r "$cfg" ]; then
  cfgraw=$(<"$cfg")
  re='"oauthAccount"[[:space:]]*:[[:space:]]*\{[^}]*"accountUuid"[[:space:]]*:[[:space:]]*"([^"]+)"'
  [[ $cfgraw =~ $re ]] && acct="${BASH_REMATCH[1]}"
fi
oldraw=""; [ -r "$out" ] && oldraw=$(<"$out")
seenraw=""; [ -r "$seen" ] && seenraw=$(<"$seen")

res=$(jq -nr --arg inp "$input" --arg oldraw "$oldraw" --arg seenraw "$seenraw" --arg acct "$acct" '
  def live($x): if $x == null then null elif ($x.resets_at // 9999999999) > now then $x else null end;
  def pick($a; $b; $fresh):
    if $a == null then $b elif $b == null then $a
    elif ($a.resets_at // 0) == ($b.resets_at // 0) then (if $fresh and ($a.used_percentage // 0) >= ($b.used_percentage // 0) then $a else $b end)
    elif $fresh or (($b.resets_at // 0) <= now) then $a else $b end;
  def when: if . == null then "" else
    ((strflocaltime("%Y%m%d")) as $d | (now | strflocaltime("%Y%m%d")) as $t
     | " reset " + (if $d == $t then strflocaltime("%H:%M") else strflocaltime("%b %d %H:%M") end)) end;
  ($inp | fromjson? // {}) as $in
  | ($in.rate_limits // null) as $new
  | ($oldraw | fromjson? // {}) as $oldf
  | ($seenraw | fromjson? // {}) as $seen
  | ($in.session_id // "") as $sid
  | ($new | tojson) as $h
  | (if $acct != "" and $acct != ($oldf.account // "") then null else ($oldf.rate_limits // null) end) as $old
  | (if $sid != "" then ($seen[$sid].h // null) else null end) as $prev
  | ($prev != null and $prev == $h) as $skip
  | ($prev != null and $prev != $h) as $fresh
  | (if $new != null and ($skip | not) then
       ({five_hour: pick(live($new.five_hour); live($old.five_hour); $fresh),
         seven_day: pick(live($new.seven_day); live($old.seven_day); $fresh)}
        | with_entries(select(.value != null)))
     else null end) as $merged
  | (if $new != null and $sid != "" and $prev != $h
       then ($seen + {($sid): {h: $h, t: (now | floor)}} | with_entries(select(.value.t > ((now | floor) - 172800))))
       else null end) as $seennew
  | (if $merged != null then $merged else ($oldf.rate_limits // $new) end) as $show
  | ([$in.model.display_name // empty, $in.effort.level // empty] | join(" · ")) as $info
  | ($show | if . == null then "" else
       ([ (.five_hour // empty | select(.used_percentage != null) | "5h \(.used_percentage | round)%" + (.resets_at | when)),
          (.seven_day // empty | select(.used_percentage != null) | "7d \(.used_percentage | round)%" + (.resets_at | when)) ]
        | join(" · ")) end) as $limits
  | ([$info, $limits] | map(select(. != "")) | join(" · ")) as $text
  | (if $merged != null then "1" else "0" end),
    (if $merged != null then ({ts: (now | floor), account: $acct, rate_limits: $merged} | tojson) else "" end),
    (if $seennew != null then ($seennew | tojson) else "" end),
    $text,
    "END"' 2>/dev/null)

# Pecah 5 baris hasil jq (flag, file JSON, seen JSON, teks, penanda) dengan parameter expansion. JANGAN pakai here-string
# (<<<): bash 3.2 bawaan macOS membuatnya lewat temp file di /tmp, dan itu gagal total kalau disk penuh.
nl=$'\n'
w="${res%%"$nl"*}";      rest="${res#*"$nl"}"
fjson="${rest%%"$nl"*}"; rest="${rest#*"$nl"}"
sjson="${rest%%"$nl"*}"; rest="${rest#*"$nl"}"
txt="${rest%%"$nl"*}"

if [ -n "$sjson" ]; then printf '%s\n' "$sjson" > "$stmp" 2>/dev/null && mv "$stmp" "$seen" 2>/dev/null; fi
if [ "$w" = 1 ] && [ -n "$fjson" ]; then
  printf '%s\n' "$fjson" > "$tmp" 2>/dev/null && mv "$tmp" "$out" 2>/dev/null
  # Sapu temp file sisa milik proses yang sudah mati (terpotong/di-kill); kill -0 adalah builtin, tanpa fork.
  for f in "$out".[0-9]* "$seen".[0-9]*; do
    [ -e "$f" ] || continue
    pid="${f##*.}"
    kill -0 "$pid" 2>/dev/null || rm -f "$f"
  done
  # Beri tahu app Claude Usage (notifikasi Darwin, instan, tanpa polling); di background supaya tidak menahan output.
  /usr/bin/notifyutil -p local.claude-usage.update >/dev/null 2>&1 &
fi
[ -n "$txt" ] && printf '%s\n' "$txt"
exit 0
