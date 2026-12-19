#!/usr/bin/env bash
# bob-thread — Session K: the weekly digest « Le fil de Bob », every Tuesday.
# (The letters: scripts/night/README.md, "The letters".)
#
# Ludo, 2026-12-12: move the scheduled tasks out of the app (cloud) and into Cronicle.
# Before: the claude.ai scheduled task « Le fil de Bob (digest hebdo) », Tuesday 06:45,
# Opus, in Anthropic's cloud. Now: here, same time, same model, visible in Cronicle and
# Kuma like the others.
#
# THE MODEL HAS NO SHELL. `claude -p --model opus --restricted --tools …`: read, search,
# edit, write, web search, WebFetch (named in --tools, otherwise --restricted drops it)
# and subagents (the cold verification). No Bash, no git, no gh, no connector
# (--strict-mcp-config), never a question (--permission-mode dontAsk). What the cloud
# task did in a shell, this script does: it prepares the data (bench, flake.lock,
# Renovate: context/), checks that only the digest and modeles.json changed, runs the
# site's guards and the build, creates the branch `nouvelles/<date>` and opens the PR
# against `dev` — as a draft if a guard fails or if the model left a doubt
# (output/draft). Never against main, never a merge: Ludo reviews and merges.
#
# The article is written in FRENCH, in Bob's voice (labodeludo.dev skill voix-bob), then
# put into English by the same session, in a second file of the same name under
# nouvelles-en/ (Ludo, 2026-12-13: everything in both languages). The prompt
# (prompts/bob-thread.md) says so. This script checks what a program can: the English
# file exists and cites exactly the same links as the French one; otherwise the PR is
# a draft. The PR title and body are English.
#
# Run by Cronicle (« K — Le fil de Bob », Tuesday 06:45) through a forced-command key on
# the console: run-from-cp-1.sh bob-thread.sh (fil-de-bob.sh until 2026-12-12). Kuma probe (push) in ~/.config/kuma-fil-de-bob-push — that file keeps the
# old name on purpose (it lives outside the repo): green = PR opened or nothing to
# publish; red = failure. Kuma messages stay French (Ludo reads them on his phone).
#
# Settings: THREAD_MIN (max duration, 90 min), THREAD_TURNS (300), THREAD_DATE (the
# Tuesday, YYYY-MM-DD; today by default), THREAD_PR (0 = everything but the push and
# the PR, for a trial). KEEP=1 keeps the work directory (/tmp/bob-thread.*) to review
# a trial.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"
P=bob-thread
DIR="$(cd "$(dirname "$0")" && pwd)"
MINUTES="${THREAD_MIN:-90}"
TURNS="${THREAD_TURNS:-300}"
DATE="${THREAD_DATE:-$(TZ=America/Toronto date +%F)}"
PR="${THREAD_PR:-1}"
CLAUDE="${CLAUDE_CMD:-claude}"
GH="${GH_BASE:-git@github.com:ludorl82}"
TOOLS="Read,Grep,Glob,Edit,Write,WebSearch,WebFetch,Agent"
BENCH_URL="${BENCH_URL:-https://labodeludo.dev/banc/resultats.json}"

# kuma-fil-de-bob-push keeps the old name on purpose (outside the repo, set up by hand).
KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-fil-de-bob-push" 2>/dev/null || true)}"
kuma() {
  [ -n "$KUMA_PUSH_URL" ] || { echo "$P: no Kuma URL — no heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=${2:0:200}" >/dev/null 2>&1 \
    || echo "$P: Kuma heartbeat failed (harmless)"
}
# fail <English log line> <French Kuma message>
fail() { echo "$P: $1"; kuma down "$2"; exit 1; }

START=$(TZ=America/Toronto date -d "$DATE -7 days" +%F)
WEEK=$(date -d "$DATE" +%V)
BRANCH="nouvelles/$DATE"
FILE="src/content/nouvelles/$DATE-semaine-$WEEK.md"
FILE_EN="src/content/nouvelles-en/$DATE-semaine-$WEEK.md"
SINCE=$(TZ=America/Toronto date -d "$START 07:00" --iso-8601=seconds)   # the previous Tuesday, 07:00 in Montréal
UNTIL=$(TZ=America/Toronto date -d "$DATE 07:00" --iso-8601=seconds)

scratch=$(mktemp -d /tmp/$P.XXXXXX)
trap '[ -n "${KEEP:-}" ] || rm -rf "$scratch"' EXIT
umask 077
cd "$scratch" || fail "no work directory" "pas de répertoire de travail"
mkdir -p context output

# One PR per week: the branch already exists → nothing to do
if git ls-remote --exit-code --heads "$GH/labodeludo.dev.git" "$BRANCH" >/dev/null 2>&1; then
  echo "$P: branch $BRANCH already exists — nothing to do"; kuma up "déjà fait ($BRANCH)"; exit 0
fi

git clone -q --depth 1 --branch dev "$GH/labodeludo.dev.git" site 2>&1 \
  || fail "cannot clone labodeludo.dev" "clone de labodeludo.dev impossible"
git clone -q --depth 1 "$GH/k3s-iac.git" k3s-iac 2>&1 || fail "cannot clone k3s-iac" "clone de k3s-iac impossible"
git clone -q --shallow-since="$(date -d "$START -14 days" +%F)" "$GH/nixos-iac.git" nixos-iac 2>&1 \
  || fail "cannot clone nixos-iac" "clone de nixos-iac impossible"

# --- the context, prepared here because the model has no shell ---------------------
# The bench JSON keys (mesures, statut, moteur, modele, qualite…) belong to the site.
curl -fsS --max-time 60 "$BENCH_URL" -o context/bench-results.json \
  || fail "bench: cannot read $BENCH_URL" "banc : $BENCH_URL illisible"
python3 - context/bench-results.json "$START" "$DATE" > context/bench-window.md <<'PY' \
  || fail "bench: comparison failed" "banc : comparaison impossible"
import json, sys
d = json.load(open(sys.argv[1])); start, end = sys.argv[2], sys.argv[3]
m = [x for x in d.get("mesures", []) if x.get("statut") in (None, "ok")]
key = lambda x: (x.get("moteur"), x.get("modele"), x.get("config"), x.get("quant"))
FIELDS = ("decode_jps", "prefill_jps", "ttft_court_s", "vram_pic_total_mio")
print(f"# Model bench: measurements from {start} to {end}\n")
print("Each measurement in the window, and the previous one of the same engine, model, config and quant"
      " (different version). Deltas computed here; copy them, do not redo them.\n")
win = [x for x in m if start <= x.get("date", "") <= end]
if not win:
    print("No measurement in the window.")
for x in sorted(win, key=lambda x: (x["date"], str(key(x)))):
    before = [y for y in m if key(y) == key(x) and y.get("date", "") < x["date"] and y.get("version") != x.get("version")]
    p = max(before, key=lambda y: y["date"]) if before else None
    print(f"## {x['date']} — {x.get('moteur')} {x.get('version')} · {x.get('modele')} · {x.get('config')} · {x.get('quant')}")
    print(f"- before: {p['date'] + ' — ' + str(p.get('version')) if p else 'no comparable previous measurement'}")
    for c in FIELDS:
        v = x.get(c)
        if v is None:
            continue
        if p and isinstance(p.get(c), (int, float)) and isinstance(v, (int, float)) and p[c]:
            print(f"- {c}: {p[c]} → {v} ({(v - p[c]) / p[c] * 100:+.1f} %)")
        else:
            print(f"- {c}: {v}")
    q = x.get("qualite") or {}
    if q:
        qp = (p or {}).get("qualite") or {}
        print("- quality: " + ", ".join(f"{k} {qp.get(k, '?')} → {v}" if p else f"{k} {v}" for k, v in sorted(q.items())))
    print()
PY

python3 - nixos-iac "$SINCE" "$UNTIL" > context/flake.md <<'PY' || fail "flake: cannot read" "flake : lecture impossible"
import datetime, json, subprocess, sys
repo, since, until = sys.argv[1], sys.argv[2], sys.argv[3]
g = lambda *a: subprocess.run(["git", "-C", repo, *a], capture_output=True, text=True).stdout
print(f"# nixos-iac: flake.lock and pins.nix from {since} to {until}\n")
commits = g("log", f"--since={since}", f"--until={until}", "--format=%H %cI %s", "--", "flake.lock", "pins.nix").splitlines()
if not commits:
    print("No commit in the window.")
for l in commits:
    h, when, subject = l.split(" ", 2)
    print(f"## {when[:10]} — {subject}\n")
    for f in g("show", "--format=", "--name-only", h, "--", "flake.lock", "pins.nix").split():
        if f == "flake.lock":
            try:
                a, b = json.loads(g("show", f"{h}^:flake.lock")), json.loads(g("show", f"{h}:flake.lock"))
            except Exception:
                print("- flake.lock: unreadable (first commit of the clone?)"); continue
            for n, nb in sorted(b.get("nodes", {}).items()):
                la, lb = a.get("nodes", {}).get(n, {}).get("locked", {}), nb.get("locked", {})
                if la.get("rev") != lb.get("rev") and lb.get("rev"):
                    ts = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%d") if t else "?"
                    src = "/".join(x for x in (lb.get("owner"), lb.get("repo")) if x) or lb.get("url", "?")
                    before = f"{la['rev'][:12]} ({ts(la.get('lastModified'))})" if la.get("rev") else "new entry"
                    print(f"- flake.lock `{n}` ({src}): {before} → {lb['rev'][:12]} ({ts(lb.get('lastModified'))})")
        else:
            print("- pins.nix:\n```diff\n" + g("show", "--format=", h, "--", "pins.nix").strip() + "\n```")
    print()
PY

python3 - "$SINCE" "$UNTIL" > context/renovate.json <<'PY' || fail "Renovate: cannot read" "Renovate : lecture impossible"
import json, subprocess, sys, datetime
since, until = (datetime.datetime.fromisoformat(a) for a in sys.argv[1:3])
out = []
for r in ("k3s-iac", "nixos-iac", "labodeludo.dev", "aws-iac", "cloudflare-iac", "ha-iac", "mcp-servers"):
    p = subprocess.run(["gh", "pr", "list", "-R", f"ludorl82/{r}", "--state", "all", "--limit", "200", "--json",
                        "number,title,headRefName,state,createdAt,mergedAt,closedAt,body,url"],
                       capture_output=True, text=True)
    if p.returncode != 0:
        print(f"gh pr list {r}: {p.stderr.strip()[:200]}", file=sys.stderr); sys.exit(1)
    for x in json.loads(p.stdout):
        if not (x["title"].startswith("chore(deps)") or x["headRefName"].startswith("renovate/")):
            continue
        t = lambda k: datetime.datetime.fromisoformat(x[k].replace("Z", "+00:00")) if x.get(k) else None
        inside = any(v and since <= v < until for v in (t("createdAt"), t("mergedAt"), t("closedAt")))
        if inside or (x["state"] == "OPEN" and t("createdAt") < until):
            x["repo"] = r
            x["private"] = r in ("k3s-iac", "nixos-iac", "aws-iac", "cloudflare-iac", "ha-iac")
            x["pending"] = x["state"] == "OPEN" and t("createdAt") < since
            x["body"] = (x.get("body") or "")[:6000]
            out.append(x)
json.dump(out, sys.stdout, ensure_ascii=False, indent=1)
PY
echo "$P: context ready ($(grep -c '^## ' context/bench-window.md) measurements, $(grep -c '^## ' context/flake.md) flake commits, $(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))))' context/renovate.json) Renovate PRs)"

# --- the session --------------------------------------------------------------------
prompt=$(sed -e "s/{date}/$DATE/g" -e "s/{start}/$START/g" -e "s/{week}/$WEEK/g" "$DIR/prompts/bob-thread.md")
timeout "${MINUTES}m" "$CLAUDE" -p "$prompt" --model opus \
  --restricted --tools "$TOOLS" --strict-mcp-config --permission-mode dontAsk \
  --allowedTools "$TOOLS" --max-turns "$TURNS" \
  --no-session-persistence --output-format json < /dev/null > "$scratch/session.json" 2> "$scratch/session.err"
rc=$?
last=$(python3 -c 'import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
print((d.get("result") or "").strip())' "$scratch/session.json")
echo "$P: session ended (rc=$rc)"; echo "$last"
[ "$rc" -eq 124 ] && fail "the session went over ${MINUTES} min — nothing published" \
  "la session a dépassé ${MINUTES} min — rien n'est publié"
err=$(tail -c 200 "$scratch/session.err" | tr '\n' ' ')
[ "$rc" -eq 0 ] || fail "the session failed (rc=$rc): $err" "la session a échoué (rc=$rc) : $err"

# --- the gate: the digest (both languages) and modeles.json, nothing else -------------
changes=$(git -C site status --porcelain -uall | sed 's/^...//')
for c in $changes; do
  case "$c" in "$FILE"|"$FILE_EN"|src/data/modeles.json) ;;
    *) fail "file not allowed: $c — nothing published" "fichier hors permis : $c — rien n'est publié" ;; esac
done
for d in k3s-iac nixos-iac; do
  [ -z "$(git -C "$d" status --porcelain)" ] \
    || fail "the session modified $d — nothing published" "la session a modifié $d — rien n'est publié"
done
if [ ! -f "site/$FILE" ]; then
  [ ! -f "site/$FILE_EN" ] \
    || fail "an English digest without the French one — nothing published" "fil anglais sans le français — rien n'est publié"
  echo "$P: no digest this week"; kuma up "rien qui passe le filtre"; exit 0
fi

# --- the site's guards ---------------------------------------------------------------
guards=""
# The two languages: same sources. A translation that drops a link, adds one or changes
# its target is not the same article; a person looks before it goes out.
if [ -f "site/$FILE_EN" ]; then
  links=$(python3 - "site/$FILE" "site/$FILE_EN" <<'PY'
import re, sys
urls = lambda p: set(re.findall(r'\]\(([^)\s]+)', open(p, encoding="utf-8").read()))
fr, en = urls(sys.argv[1]), urls(sys.argv[2])
out = [f"only in French: {u}" for u in sorted(fr - en)] + [f"only in English: {u}" for u in sorted(en - fr)]
print("; ".join(out[:6]) + (f" (+{len(out) - 6} more)" if len(out) > 6 else ""))
PY
  ) || links="comparison failed"
  [ -z "$links" ] || guards+="the two languages do not cite the same links: $links; "
else
  guards+="no English version ($FILE_EN); "
fi
( cd site && npm ci --silent ) > "$scratch/npm.log" 2>&1 || guards+="npm ci failed; "
for g in check-summary-length check-bob-register; do
  ( cd site && node "scripts/$g.mjs" ) > "$scratch/$g.log" 2>&1 \
    || guards+="$g: $(tail -3 "$scratch/$g.log" | tr '\n' ' '); "
done
( cd site && npx astro build ) > "$scratch/build.log" 2>&1 || guards+="build: $(grep -m3 -i error "$scratch/build.log" | tr '\n' ' '); "
draft=""
[ -n "$guards" ] && draft=1
[ -s output/draft ] && draft=1

title=$(head -1 output/title.txt 2>/dev/null)
[ -n "$title" ] || title="Le fil de Bob: week of $START to $DATE"
{
  [ -n "$guards" ] && printf '> **Site guards failed**: %s\n\n' "$guards"
  [ -s output/draft ] && { printf '> **Verifier doubts**:\n'; sed 's/^/> - /' output/draft; echo; }
  cat output/pr.md 2>/dev/null || echo "(the model wrote no body)"
  printf '\n---\nWritten by Opus 5.5 (`claude -p`, no shell), Cronicle « K — Le fil de Bob ». Guards: %s.\n\n' \
    "${guards:-same links in both languages, check-summary-length, check-bob-register and astro build passed}"
  printf '🤖 Generated with [Claude Code](https://claude.com/claude-code)\n'
} > "$scratch/body.md"

git -C site checkout -q -b "$BRANCH"
git -C site add -- $changes
git -C site -c user.name="Bob (le fil, Opus)" -c user.email="labo@labo.invalid" \
  commit -q -m "$title" || fail "commit failed" "commit impossible"
if [ "$PR" != 1 ]; then
  echo "$P: THREAD_PR=$PR — commit kept, no push, no PR"; cat "$scratch/body.md"; exit 0
fi
git -C site push -q origin "$BRANCH" 2>&1 || fail "cannot push $BRANCH" "push de $BRANCH impossible"
url=$(cd site && gh pr create --base dev --head "$BRANCH" --title "$title" --body-file "$scratch/body.md" \
      ${draft:+--draft} 2>&1) || fail "gh pr create: $url" "gh pr create : $url"
echo "$P: $url${draft:+ (draft)}"
kuma up "PR ${draft:+brouillon }$url"
