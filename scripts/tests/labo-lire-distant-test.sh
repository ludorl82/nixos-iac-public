#!/usr/bin/env bash
# Tests for labo-lire-distant.sh — the forced command behind labo-mcp's key.
# labo-lire is replaced by a fake that records its argv, so nothing leaves
# the machine; labo-lire's own allowlist has its own tests.
#
# Proven: NUL-separated words reach labo-lire unchanged and unsplit (spaces,
# quotes and metacharacters stay inside one word, for labo-lire to refuse);
# « conso-claude » (and only that exact word) goes to labo-conso-claude; a malformed input (one word, a last word without its NUL) is refused
# before labo-lire runs; every call is logged.
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
D="$SCRIPTS/labo-lire-distant.sh"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/distant-test.XXXXXX"); trap 'rm -rf "$ROOT"' EXIT
cat > "$ROOT/lire" <<'F'
#!/usr/bin/env bash
for a in "$@"; do printf '[%s]' "$a"; done > "$(dirname "$0")/calls"
F
{ echo '#!/usr/bin/env bash'; echo 'echo conso >&2'; tail -n1 "$ROOT/lire"; } > "$ROOT/conso"
chmod +x "$ROOT/lire" "$ROOT/conso"; export LABO_LIRE="$ROOT/lire" LABO_CONSO="$ROOT/conso" LABO_LIRE_LOG="$ROOT/log"
pass=0; failed=0
ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; failed=$((failed+1)); }
passes() { local want=$1; shift; rm -f "$ROOT/calls"; printf "$@" | "$D"; rc=$?
  got=$(cat "$ROOT/calls" 2>/dev/null)
  [ $rc -eq 0 ] && [ "$got" = "$want" ] && ok "passed: $want" || bad "want $want, got ${got:-nothing} (rc=$rc)"; }
refused() { rm -f "$ROOT/calls"; printf "$@" | "$D" 2>/dev/null; rc=$?
  [ $rc -eq 64 ] && [ ! -e "$ROOT/calls" ] && ok "refused: $*" || bad "should be refused: $* (rc=$rc)"; }

printf '\n\033[1m== words reach labo-lire as they were sent\033[0m\n'
passes '[bob][uptime]' 'bob\0uptime\0'
passes '[luna][journalctl][-u][nix daemon][--no-pager]' 'luna\0journalctl\0-u\0nix daemon\0--no-pager\0'
passes '[bob][uptime; reboot]' 'bob\0uptime; reboot\0'
passes '[bob][cat][$(id)]' 'bob\0cat\0$(id)\0'

printf '\n\033[1m== « conso-claude » goes to labo-conso-claude, without the word\033[0m\n'
rm -f "$ROOT/calls"; got=$(printf 'conso-claude\0semaines\0003\0' | "$D" 2>&1 >/dev/null)
[ "$got" = conso ] && [ "$(cat "$ROOT/calls")" = '[semaines][3]' ] && ok "conso-claude semaines 3" || bad "conso: $got $(cat "$ROOT/calls" 2>/dev/null)"
rm -f "$ROOT/calls"; got=$(printf 'conso-claude\0resume\0' | "$D" 2>&1 >/dev/null)
[ "$got" = conso ] && [ "$(cat "$ROOT/calls")" = '[resume]' ] && ok "conso-claude resume" || bad "conso resume: $got"
passes '[conso-claudex][uptime]' 'conso-claudex\0uptime\0'

printf '\n\033[1m== malformed input never reaches labo-lire\033[0m\n'
refused 'bob\0'
refused 'bob'
refused 'bob\0uname\0-a'
refused ''

printf '\n\033[1m== every call is logged\033[0m\n'
grep -q 'luna journalctl -u nix\\ daemon' "$ROOT/log" && ok "log line, quoted" || bad "log: $(cat "$ROOT/log")"

printf '\n%d passed, %d failed\n' "$pass" "$failed"; [ "$failed" -eq 0 ]
