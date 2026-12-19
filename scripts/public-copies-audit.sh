#!/usr/bin/env bash
# public-copies-audit — every Sunday, Opus reviews what became public.
# Night session H (the letter: scripts/night/README.md, "Les lettres").
#
# Decided by Ludo on 2026-12-11: public-copies.sh publishes the public copies every
# night with qwen4 as the only reviewer (no Claude plan usage every night); once a
# week, Opus reviews AFTER THE FACT everything that left, and alerts if something
# private got out. It also settles qwen4's refusals of the week: a false alarm goes
# into acceptes.json, and the repo's publication resumes on its own the next night,
# without Ludo having to deal with it.
#
# Like night-queue.sh did until 2026-12-12: `claude -p --model opus`, --restricted (no shell, no tool
# that runs code, not Ludo's settings), --strict-mcp-config (no connector),
# --permission-mode dontAsk + --allowedTools Read,Grep,Glob: READ ONLY. The model
# returns JSON; this script applies it, and only accepts as a false alarm a key
# that really appears in a refusal of the week.
#
# Started by Cronicle ("Opus : audit des copies publiques", Sunday 10:00) through a
# forced-command key on the console: run-from-cp-1.sh public-copies-audit.sh
# (audit-publication-opus.sh until 2026-12-12).
# Kuma probe (push) in ~/.config/kuma-audit-publication-push: RED = possible leak
# (the message says where) or failed audit; green = nothing private, or nothing to review.
#
# The state directory (~/.local/state/publication-nuit, written by public-copies.sh:
# publies/, refus/, acceptes.json, plus audits/ and audites here) and the Kuma push
# file keep their old French names ON PURPOSE: they live outside the repo.
# Kuma messages (fail(), kuma up/down) and the audit report stay in French: Ludo reads them.
#
# Settings: AUDIT_MIN (max duration, 90 min), AUDIT_TURNS (300), PUBLIC_COPIES_STATE.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"
P=public-copies-audit
DIR="$(cd "$(dirname "$0")" && pwd)"
STATE="${PUBLIC_COPIES_STATE:-$HOME/.local/state/publication-nuit}"
MINUTES="${AUDIT_MIN:-90}"
TURNS="${AUDIT_TURNS:-300}"
CLAUDE="${CLAUDE_CMD:-claude}"

KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-audit-publication-push" 2>/dev/null || true)}"
kuma() {
  [ -n "$KUMA_PUSH_URL" ] || { echo "$P: no Kuma URL — no heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=${2:0:200}" >/dev/null 2>&1 \
    || echo "$P: Kuma heartbeat failed (harmless)"
}
fail() { echo "$P: $1"; kuma down "$1"; exit 1; }

mkdir -p "$STATE/publies" "$STATE/refus" "$STATE/audits"
[ -f "$STATE/acceptes.json" ] || echo '[]' > "$STATE/acceptes.json"
# Already reviewed: one name (publies/… or refus/…) per line. Not a date: a diff written
# in the same second an audit started was reviewed twice (CI, 2026-12-11).
seen="$STATE/audites"
touch "$seen"
scratch=$(mktemp -d /tmp/$P.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
umask 077
mkdir -p "$scratch/publies" "$scratch/refus"
new() { find "$STATE/$1" -type f | sed "s|^$STATE/||" | sort | comm -23 - <(sort -u "$seen"); }
new publies > "$scratch/read"; new refus >> "$scratch/read"
while read -r f; do cp "$STATE/$f" "$scratch/$f"; done < "$scratch/read"
np=$(find "$scratch/publies" -type f | wc -l); nr=$(find "$scratch/refus" -type f -name '*.json' | wc -l)
if [ "$np" = 0 ] && [ "$nr" = 0 ]; then
  echo "$P: nothing published or refused since the last audit"; kuma up "rien à relire"; exit 0
fi
echo "$P: to review: $np published diff(s), $nr refusal(s)"

prompt=$(sed -e "s/{date}/$(date +%F)/g" "$DIR/prompts/public-copies-audit.md")
cd "$scratch" || fail "pas de dossier de travail"
timeout "${MINUTES}m" "$CLAUDE" -p "$prompt" --model opus \
  --restricted --strict-mcp-config --permission-mode dontAsk \
  --allowedTools Read,Grep,Glob --max-turns "$TURNS" \
  --no-session-persistence --output-format json < /dev/null > session.json 2> session.err
rc=$?
[ "$rc" -eq 124 ] && fail "la session a dépassé ${MINUTES} min — audit à refaire"
[ "$rc" -eq 0 ] || fail "la session a échoué (rc=$rc) : $(tail -c 200 session.err | tr '\n' ' ')"

# The verdict: the LAST JSON block of the report. Unreadable = failed audit (red), never "nothing".
# acceptes.json and the refusals' "passages"/"cle" keep their French on-disk names.
python3 - "$scratch" "$STATE" > applied.txt <<'PY' || fail "verdict d'Opus illisible — audit à refaire"
import glob, json, os, re, sys
scratch, state = sys.argv[1:3]
d = json.load(open(os.path.join(scratch, "session.json")))
text = (d.get("result") or "").strip()
blocks = re.findall(r"\{.*\}", text, re.S)
v = None
for b in reversed(blocks):
    try:
        v = json.loads(b); break
    except ValueError:
        # the longest block may enclose prose: try from the last opening brace
        i = b.rfind('{"leaks"')
        if i >= 0:
            try:
                v = json.loads(b[i:]); break
            except ValueError:
                pass
if not isinstance(v, dict) or not isinstance(v.get("leaks"), list) or not isinstance(v.get("false_positives"), list):
    sys.exit(1)
# a false alarm is accepted only if its key appears in a refusal of the week
known = set()
for f in glob.glob(os.path.join(scratch, "refus", "*.json")):
    try:
        known |= {p.get("cle") for p in json.load(open(f)).get("passages", [])}
    except ValueError:
        pass
acc_f = os.path.join(state, "acceptes.json")
acc = set(json.load(open(acc_f)))
newly = [c for c in v["false_positives"] if isinstance(c, str) and c in known and c not in acc]
json.dump(sorted(acc | set(newly)), open(acc_f, "w"), indent=0)
print(json.dumps({"leaks": v["leaks"], "accepted": newly,
                  "ignored": [c for c in v["false_positives"] if c not in known],
                  "summary": str(v.get("summary", ""))[:500]}, ensure_ascii=False))
PY
res=$(cat applied.txt)
report=$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("result") or "").strip())' session.json)
# the report file is for Ludo: French on purpose
{ echo "# Audit des copies publiques — $(date +%F)"; echo; echo "$np diff(s) publié(s), $nr refus relus."; echo;
  echo "$report"; echo; echo '```json'; echo "$res"; echo '```'; } > "$STATE/audits/$(date +%F).md"
cat "$scratch/read" >> "$seen"
nl=$(python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["leaks"]))' "$res")
na=$(python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["accepted"]))' "$res")
echo "$P: $nl possible leak(s), $na qwen4 false alarm(s) accepted — report: $STATE/audits/$(date +%F).md"
if [ "$nl" != 0 ]; then
  first=$(python3 -c 'import json,sys; f=json.loads(sys.argv[1])["leaks"][0]; print("%s %s : %s" % (f.get("repo","?"), f.get("file","?"), f.get("reason","?")))' "$res")
  kuma down "FUITE possible dans une copie publique ($nl) : $first"
  exit 1
fi
kuma up "rien de privé dans $np publication(s) ; $na fausse(s) alerte(s) acceptée(s) sur $nr refus"
