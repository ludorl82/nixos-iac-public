#!/usr/bin/env bash
# scripts/qnap/plex_watchdog.sh with stubbed QNAP commands.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/dir"
echo "https://kuma.invalid/api/push/EXAMPLEPUSHTOKEN" > "$t/dir/plex_watchdog.url"
cat > "$t/bin/getcfg" <<'S'
#!/bin/sh
cat "$T/enable"
S
cat > "$t/bin/curl" <<'S'
#!/bin/sh
for a; do case "$a" in status=*|msg=*) echo "$a" >> "$T/push" ;; esac; done
echo 200
S
cat > "$t/bin/ps" <<'S'
#!/bin/sh
[ -f "$T/running" ] && echo "admin 1 Plex Media Server"
exit 0
S
cat > "$t/bin/init" <<'S'
#!/bin/sh
echo "$1" >> "$T/init"
[ -f "$T/startable" ] && touch "$T/running"
exit 0
S
printf '#!/bin/sh\nexit 0\n' > "$t/bin/logger"
chmod +x "$t"/bin/*
fail=0
run() {
  rm -f "$t/push" "$t/init"
  T="$t" PATH="$t/bin:$PATH" PLEX_WD_DIR="$t/dir" GETCFG="$t/bin/getcfg" CURL="$t/bin/curl" \
    PLEX_INIT="$t/bin/init" PLEX_WD_WAIT=0 sh "$here/qnap/plex_watchdog.sh"
}
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

echo FALSE > "$t/enable"; run
check "disabled without marker is down" 'grep -qx status=down "$t/push"'
check "disabled is never started" '[ ! -e "$t/init" ]'
touch "$t/dir/plex.off"; run
check "disabled by the switch is up" 'grep -qx status=up "$t/push" && grep -q "on purpose" "$t/push"'
check "disabled by the switch is not started" '[ ! -e "$t/init" ]'
echo TRUE > "$t/enable"; touch "$t/running"; run
check "enabled and running is up" 'grep -qx status=up "$t/push"'
check "enabled clears a leftover marker" '[ ! -e "$t/dir/plex.off" ]'
rm "$t/running"; touch "$t/startable"; run
check "enabled and dead is restarted" 'grep -qx start "$t/init" && grep -qx status=up "$t/push"'
rm "$t/running" "$t/startable"; run
check "restart failure is down" 'grep -qx status=down "$t/push"'
exit $fail
