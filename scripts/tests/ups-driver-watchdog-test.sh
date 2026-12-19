#!/usr/bin/env bash
# Tests for scripts/ups-driver-watchdog.sh with a fake upsc and systemctl.
set -u
here=$(cd "$(dirname "$0")" && pwd)
W="$here/../ups-driver-watchdog.sh"
ROOT=$(mktemp -d); trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin"
pass=0; failed=0
ok()  { printf '  ok   %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  FAIL %s\n' "$*"; failed=$((failed+1)); }
has() { case "$2" in *"$3"*) ok "$1";; *) bad "$1: output lacks '$3' (got: $2)";; esac; }
cat > "$ROOT/bin/upsc" <<'S'
#!/usr/bin/env bash
[ "$(cat "$FAKE/ups")" = ok ] && { echo OL; exit 0; }
echo "Error: Data stale" >&2; exit 1
S
cat > "$ROOT/bin/systemctl" <<'S'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/systemctl"
S
chmod +x "$ROOT/bin/"*
export FAKE="$ROOT" STATE_DIR="$ROOT/state" PATH="$ROOT/bin:$PATH"
run() { NOW="$1" bash "$W" 2>&1; }
restarts() { [ -f "$ROOT/systemctl" ] && wc -l < "$ROOT/systemctl" || echo 0; }

echo ok > "$ROOT/ups"
out=$(run 1000); [ -z "$out" ] && ok "a healthy UPS says nothing" || bad "a healthy UPS says nothing: $out"

echo stale > "$ROOT/ups"
has "the first stale check is only noted" "$(run 1015)" "restart in 30s if it lasts"
[ "$(restarts)" = 0 ] && ok "no restart yet" || bad "no restart yet"
out=$(run 1030); [ "$(restarts)" = 0 ] && ok "15 s later, still no restart" || bad "15 s later, still no restart"
has "past 30 s: restart" "$(run 1045)" "restarting upsdrv (1/3 this hour)"
grep -qx "restart upsdrv.service" "$ROOT/systemctl" && ok "it restarted upsdrv.service" || bad "it restarted upsdrv.service"

echo ok > "$ROOT/ups"
has "reading again is reported once" "$(run 1060)" "reads again"
[ ! -e "$ROOT/state/stale-since" ] && ok "the stale mark is gone" || bad "the stale mark is gone"

echo stale > "$ROOT/ups"
run 1075 >/dev/null; run 1105 >/dev/null   # restart 2
run 1120 >/dev/null; run 1150 >/dev/null   # restart 3
[ "$(restarts)" = 3 ] && ok "three restarts in the hour" || bad "three restarts in the hour (got $(restarts))"
run 1165 >/dev/null
has "the fourth is refused" "$(run 1195)" "giving up"
[ "$(restarts)" = 3 ] && ok "still three" || bad "still three (got $(restarts))"
has "an hour after the third, it may restart again" "$(run 4800)" "restarting upsdrv (1/3 this hour)"

printf '\n%s passed, %s failed\n' "$pass" "$failed"
[ "$failed" = 0 ]
