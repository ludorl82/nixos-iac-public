#!/usr/bin/env bash
# drawings-look — Session L: the look of the site's drawings, every Sunday.
# (The letters: scripts/night/README.md, « Les lettres ».)
#
# Ludo, 2026-12-12: move the scheduled tasks out of the app (cloud) and into
# Cronicle. Before: the claude.ai scheduled task « L'allure des dessins », Sunday 07:55,
# Opus. Now: here, same time, same model, visible in Cronicle and Kuma.
#
# The night (qwen4) keeps the FACTS of the two drawings (/architecture, /inventaire) up
# to date; once a week Opus judges their LOOK and proposes at most one small change,
# only when there is a real need.
#
# THE MODEL HAS NO SHELL: `claude -p --model opus --restricted --tools
# Read,Grep,Glob,Edit,Write`, no connector, never a question. This script: skips the
# week if a drawings-look PR is already open against dev; checks that only
# src/components/, src/styles/ and scripts/topology/prompts/ changed; builds the site
# (SHOW_LIVE_ARCH=1, like the night), runs check-diagram-lint (B and/or D) and
# scan-public; opens the PR against dev, as a draft if a check fails. Never
# merges.
#
# Started by Cronicle (« L — L'allure des dessins », Sunday 07:55) through a
# forced-command key on the console: run-from-cp-1.sh drawings-look.sh
# (allure-dessins.sh until 2026-12-12). Kuma probe (push) in
# ~/.config/kuma-allure-dessins-push: green = PR opened, nothing to change or week
# skipped; red = failure.
#
# Settings: LOOK_MINUTES (60 min), LOOK_TURNS (200), LOOK_PR (0 = dry run, no push).
# KEEP_SCRATCH=1 keeps the working directory (/tmp/drawings-look.*) to read a run again.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"
P=drawings-look
DIR="$(cd "$(dirname "$0")" && pwd)"
MINUTES="${LOOK_MINUTES:-60}"
TURNS="${LOOK_TURNS:-200}"
PR="${LOOK_PR:-1}"
CLAUDE="${CLAUDE_CMD:-claude}"
GH="${GH_BASE:-git@github.com:ludorl82}"
TOOLS="Read,Grep,Glob,Edit,Write"
DATE=$(TZ=America/Toronto date +%F)
BRANCH="drawings-look/$DATE"
ARCH=src/components/LiveArchDiagram.astro
RACK=src/components/RackDiagram.astro

# The Kuma push file keeps its old (French) name on purpose: it is imperative state
# on the console, written before the rename.
KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-allure-dessins-push" 2>/dev/null || true)}"
kuma() {
  [ -n "$KUMA_PUSH_URL" ] || { echo "$P: no Kuma URL — no heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=${2:0:200}" >/dev/null 2>&1 \
    || echo "$P: Kuma heartbeat failed (harmless)"
}
# $1 = French Kuma message (Ludo reads it on his phone), $2 = English log line.
fail() { echo "$P: ${2:-$1}"; kuma down "$1"; exit 1; }

# One PR at a time. Titles were French (« Allure des dessins ») before 2026-12-12:
# match both so a PR opened before the rename still counts.
open_pr=$(gh pr list -R ludorl82/labodeludo.dev --base dev --state open --json title,url \
  -q '[.[] | select((.title | startswith("Drawings look")) or (.title | startswith("Allure des dessins")))][0].url' 2>/dev/null) \
  || fail "gh pr list impossible" "gh pr list failed"
if [ -n "$open_pr" ]; then
  echo "$P: a PR is already open ($open_pr) — week skipped"; kuma up "PR déjà ouverte : $open_pr"; exit 0
fi

scratch=$(mktemp -d /tmp/$P.XXXXXX)
trap '[ -n "${KEEP_SCRATCH:-}" ] || rm -rf "$scratch"' EXIT
umask 077
cd "$scratch" || fail "pas de répertoire de travail" "no working directory"
mkdir -p output
git clone -q --depth 1 --branch dev "$GH/labodeludo.dev.git" site 2>&1 \
  || fail "clone de labodeludo.dev impossible" "cannot clone labodeludo.dev"

prompt=$(sed -e "s/{date}/$DATE/g" "$DIR/prompts/drawings-look.md")
timeout "${MINUTES}m" "$CLAUDE" -p "$prompt" --model opus \
  --restricted --tools "$TOOLS" --strict-mcp-config --permission-mode dontAsk \
  --allowedTools "$TOOLS" --max-turns "$TURNS" \
  --no-session-persistence --output-format json < /dev/null > "$scratch/session.json" 2> "$scratch/session.err"
rc=$?
final=$(python3 -c 'import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
print((d.get("result") or "").strip())' "$scratch/session.json")
echo "$P: session finished (rc=$rc)"; echo "$final"
[ "$rc" -eq 124 ] && fail "la session a dépassé ${MINUTES} min — rien n'est proposé" \
  "the session ran past ${MINUTES} min — nothing is proposed"
[ "$rc" -eq 0 ] || { err=$(tail -c 200 "$scratch/session.err" | tr '\n' ' ')
  fail "la session a échoué (rc=$rc) : $err" "the session failed (rc=$rc): $err"; }

changes=$(git -C site status --porcelain -uall | sed 's/^...//')
for c in $changes; do
  case "$c" in src/components/*|src/styles/*|scripts/topology/prompts/*) ;;
    *) fail "fichier hors permis : $c — rien n'est proposé" "file outside the allowed paths: $c — nothing is proposed" ;; esac
done
if [ -z "$changes" ]; then
  echo "$P: nothing to change this week"; kuma up "rien à changer : ${final:0:150}"; exit 0
fi

# --- the night's checks, on this change ---------------------------------------------
failed=""; passed=""
if ( cd site && npm ci --silent && SHOW_LIVE_ARCH=1 npm run build ) > "$scratch/build.log" 2>&1; then
  passed+="build ; "
  for c in B D; do
    [ "$c" = B ] && f="$ARCH" || f="$RACK"
    grep -qx "$f" <<<"$changes" || continue
    if out=$(cd site && node scripts/check-diagram-lint.mjs "$c" --dist dist 2>&1); then passed+="lint $c ; "
    else failed+="lint $c : $(tail -5 <<<"$out" | tr '\n' ' ') ; "; fi
  done
else
  failed+="build : $(grep -m3 -i error "$scratch/build.log" | tr '\n' ' ') ; "
fi
if out=$(cd site && python3 scripts/topology/scan-public.py src/data/architecture.json src/data/fleet.json "$ARCH" "$RACK" 2>&1); then
  passed+="scan-public ; "
else
  failed+="scan-public : $(tail -3 <<<"$out" | tr '\n' ' ') ; "
fi

# output/title.txt and output/pr.md: the file names the prompt asks the session for.
title=$(head -1 output/title.txt 2>/dev/null)
[ -n "$title" ] || title="Drawings look: change of $DATE"
{
  [ -n "$failed" ] && printf '> **Failed checks**: %s\n\n' "$failed"
  cat output/pr.md 2>/dev/null || echo "$final"
  printf '\n---\nProposed by Opus 5.5 (`claude -p`, no shell), Cronicle « L — L'"'"'allure des dessins ». Passed: %s\n\n' "${passed:-nothing}"
  printf '🤖 Generated with [Claude Code](https://claude.com/claude-code)\n'
} > "$scratch/body.md"

git -C site checkout -q -b "$BRANCH"
git -C site add -- $changes
git -C site -c user.name="labo (Opus, drawings look)" -c user.email="labo@labo.invalid" \
  commit -q -m "$title" || fail "commit impossible" "commit failed"
if [ "$PR" != 1 ]; then
  echo "$P: LOOK_PR=$PR — commit kept, no push, no PR"; git -C site show --stat HEAD | tail -5; cat "$scratch/body.md"; exit 0
fi
git -C site push -q origin "$BRANCH" 2>&1 || fail "push de $BRANCH impossible" "cannot push $BRANCH"
url=$(cd site && gh pr create --base dev --head "$BRANCH" --title "$title" --body-file "$scratch/body.md" \
      ${failed:+--draft} 2>&1) || fail "gh pr create : $url" "gh pr create: $url"
echo "$P: $url${failed:+ (draft)}"
kuma up "PR ${failed:+brouillon }$url"
