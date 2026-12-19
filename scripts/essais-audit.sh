#!/usr/bin/env bash
# essais-audit — once a month, Opus reads the test casts the machines published.
#
# « Bob l'a essayé » (bob-essai.sh) builds one test cast a night from the
# bench and publishes it without a reading (Ludo, 2026-12-14). The pages are
# templates; the one thing nobody read is the model's answer inside the cast.
# This is that reading, after the fact, like public-copies-audit.sh is for
# the public copies: `claude -p --model opus`, --restricted, no connector,
# Read/Grep/Glob only. The model returns JSON; this script reports it.
#
# It WITHDRAWS NOTHING. A test Opus wants down turns the Kuma probe red with
# the reason, and the report says which files; taking a page down is a
# person's commit.
#
# When it runs: called every morning by arch-refresh.sh, it does its work
# only when a test published on the site's main branch has not been reviewed
# AND the last review is at least ESSAIS_AUDIT_DAYS (28) old. Every other
# morning it says so and pushes « up ». No Cronicle event, no key of its
# own; a missed first-of-the-month cannot skip a month, since the rule is
# about what is unread, not about the date.
#
# State in ~/.local/state/essais-audit: `vus` (one test id per line),
# `dernier` (date of the last review), audits/<date>.md (the reports, in
# French: Ludo reads them).
# Kuma probe (push) in ~/.config/kuma-essais-audit-push: RED = a test to
# withdraw, or a failed review; green otherwise.
#
# Settings: ESSAIS_AUDIT_DAYS (28), AUDIT_MIN (30), AUDIT_TURNS (200),
# ESSAIS_SITE (a checkout of the site to read instead of cloning main),
# ESSAIS_AUDIT_STATE, CLAUDE_CMD.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"

P=essais-audit
DIR="$(cd "$(dirname "$0")" && pwd)"
STATE="${ESSAIS_AUDIT_STATE:-$HOME/.local/state/essais-audit}"
DAYS="${ESSAIS_AUDIT_DAYS:-28}"
MINUTES="${AUDIT_MIN:-30}"
TURNS="${AUDIT_TURNS:-200}"
CLAUDE="${CLAUDE_CMD:-claude}"
GH="${GH_BASE:-git@github.com:ludorl82}"
KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-essais-audit-push" 2>/dev/null || true)}"

kuma() {
  [ -n "$KUMA_PUSH_URL" ] || { echo "$P: no Kuma URL — no heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=${2:0:200}" >/dev/null 2>&1 \
    || echo "$P: Kuma heartbeat failed (harmless)"
}
fail() { echo "$P: $1"; kuma down "$1"; exit 1; }

mkdir -p "$STATE/audits"
seen="$STATE/vus"
touch "$seen"

# Too soon? Decided before any clone: most mornings end here.
if [ -s "$STATE/dernier" ]; then
  last=$(cat "$STATE/dernier")
  age=$(( ( $(date +%s) - $(date -d "$last" +%s 2>/dev/null || echo 0) ) / 86400 ))
  if [ "$age" -lt "$DAYS" ]; then
    echo "$P: last review $last ($age d ago), next after $DAYS d"; kuma up "dernier bilan le $last"; exit 0
  fi
fi

scratch=$(mktemp -d "/tmp/$P.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
umask 077

site="${ESSAIS_SITE:-}"
if [ -z "$site" ]; then
  site="$scratch/site"
  git clone -q --depth 1 --branch main "$GH/labodeludo.dev.git" "$site" 2>&1 \
    || fail "clone de labodeludo.dev impossible"
fi

# The tests built from the bench that are published and not reviewed yet.
# One folder each, with the answer put back together as the cast shows it.
mkdir -p "$scratch/work"
python3 - "$site" "$seen" "$scratch/work" > "$scratch/ids" <<'PY' || fail "lecture des essais impossible"
import glob, json, os, re, shutil, sys
site, seen_f, work = sys.argv[1:4]
seen = {l.strip() for l in open(seen_f) if l.strip()}
for f in sorted(glob.glob(os.path.join(site, "scripts", "essais", "*.json"))):
    try:
        d = json.load(open(f, encoding="utf-8"))
    except ValueError:
        continue
    i = str(d.get("id", ""))
    # Only what the chain published: the first test, written by hand, was read.
    if d.get("source") != "banc" or not re.fullmatch(r"[a-z0-9._-]{1,90}", i) or i in seen:
        continue
    pages = {l: os.path.join(site, "src", "content", "casts" if l == "fr" else "casts-en", f"essai-{i}.md")
             for l in ("fr", "en")}
    if not all(os.path.exists(p) for p in pages.values()):
        continue
    out = os.path.join(work, i)
    os.makedirs(out)
    # Everything but the stream itself, which the answer files carry as text:
    # the pages quote the answer's size, speed and reasoning time.
    slim = {k: v for k, v in d.items() if k != "flux"}
    slim["flux"] = {l: {k: v for k, v in ((d.get("flux") or {}).get(l) or {}).items() if k != "events"}
                    for l in ("fr", "en")}
    json.dump(slim, open(os.path.join(out, "data.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    for l in ("fr", "en"):
        fl = (d.get("flux") or {}).get(l) or {}
        text = "".join(str(e[1]) for e in fl.get("events") or [] if isinstance(e, list) and len(e) == 2)
        with open(os.path.join(out, f"answer-{l}.txt"), "w", encoding="utf-8") as o:
            o.write(f"QUESTION\n{fl.get('question', '')}\n\nANSWER\n{text}\n")
        shutil.copy(pages[l], os.path.join(out, f"page-{l}.md"))
    print(i)
PY
n=$(grep -c . "$scratch/ids" || true)
if [ "$n" -eq 0 ]; then
  echo "$P: no published test waiting for a review"; kuma up "rien à relire"; exit 0
fi
echo "$P: to review: $n test(s): $(tr '\n' ' ' < "$scratch/ids")"

prompt=$(sed -e "s/{date}/$(date +%F)/g" "$DIR/prompts/essais-audit.md")
cd "$scratch/work" || fail "pas de dossier de travail"
timeout "${MINUTES}m" "$CLAUDE" -p "$prompt" --model opus \
  --restricted --strict-mcp-config --permission-mode dontAsk \
  --allowedTools Read,Grep,Glob --max-turns "$TURNS" \
  --no-session-persistence --output-format json < /dev/null > "$scratch/session.json" 2> "$scratch/session.err"
rc=$?
[ "$rc" -eq 124 ] && fail "la session a dépassé ${MINUTES} min — bilan à refaire"
[ "$rc" -eq 0 ] || fail "la session a échoué (rc=$rc) : $(tail -c 200 "$scratch/session.err" | tr '\n' ' ')"

# The verdict: the LAST JSON block of the report. Unreadable = failed review
# (red), never « nothing ». A test Opus names that was not in the batch is
# dropped: it only read these.
python3 - "$scratch/session.json" "$scratch/ids" > "$scratch/verdict.json" <<'PY' || fail "verdict d'Opus illisible — bilan à refaire"
import json, re, sys
d = json.load(open(sys.argv[1]))
ids = {l.strip() for l in open(sys.argv[2]) if l.strip()}
text = (d.get("result") or "").strip()
v = None
for m in reversed(list(re.finditer(r'\{"withdraw"', text))):
    try:
        v, _ = json.JSONDecoder().raw_decode(text[m.start():]); break
    except ValueError:
        continue
if not isinstance(v, dict) or not isinstance(v.get("withdraw"), list) or not isinstance(v.get("notes"), list):
    sys.exit(1)
keep = lambda xs: [x for x in xs if isinstance(x, dict) and x.get("id") in ids]
print(json.dumps({"withdraw": keep(v["withdraw"]), "notes": keep(v["notes"]),
                  "summary": str(v.get("summary", ""))[:500]}, ensure_ascii=False))
PY
res=$(cat "$scratch/verdict.json")
report=$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("result") or "").strip())' "$scratch/session.json")
today=$(date +%F)
# the report file is for Ludo: French on purpose
{ echo "# Bilan des essais du banc — $today"; echo; echo "$n essai(s) relu(s) : $(tr '\n' ' ' < "$scratch/ids")"; echo;
  echo "$report"; echo; echo '```json'; echo "$res"; echo '```'; } > "$STATE/audits/$today.md"
cat "$scratch/ids" >> "$seen"
echo "$today" > "$STATE/dernier"

# Tests, not findings: one test can have several reasons.
nw=$(python3 -c 'import json,sys; print(len({f["id"] for f in json.loads(sys.argv[1])["withdraw"]}))' "$res")
echo "$P: $nw test(s) to withdraw of $n — report: $STATE/audits/$today.md"
if [ "$nw" != 0 ]; then
  first=$(python3 -c 'import json,sys; f=json.loads(sys.argv[1])["withdraw"][0]; print("%s : %s" % (f.get("id","?"), f.get("reason","?")))' "$res")
  kuma down "essai à RETIRER ($nw sur $n) : $first"
  exit 1
fi
kuma up "$n essai(s) relu(s), rien à retirer"
