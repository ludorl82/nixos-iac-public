#!/usr/bin/env bash
# bob-essai.sh — « Bob l'a essayé » : one test cast per night, from the bench.
#
# The bench (k3s-iac banc-modeles/) measures models at night and, since
# 2026-12-14, keeps one real answer per run, timestamped piece by piece. The
# site has a script that turns that into a test: a data file, four casts and
# two pages (labodeludo.dev scripts/essai-from-banc.py). This runs it.
#
#   1. clone the site's dev branch;
#   2. ask the site's script which models could get a test (--list): no test
#      yet, not the reference model, one ok run with a complete answer;
#   3. build the FIRST one. One a night: a PR a person can read;
#   4. refuse anything written outside the test's own files;
#   5. run the site's full build, guards included;
#   6. push the branch essai/<id> and open the PR to dev;
#   7. build passed: merge the PR to dev. daily-bob-sync.sh, next in the
#      morning chain, publishes it to main (Ludo, 2026-12-14: this chain
#      publishes without a reading). Build failed: the PR stays a draft,
#      nothing is merged, and Kuma goes down.
#
# No model writes anything in this chain: the pages are templates filled
# with the bench's figures, and the model's answer is the thing measured.
#
# Runs on the console as part of the morning chain (arch-refresh.sh), after
# the bench (03:30). Needs: git + gh access to labodeludo.dev, the aws CLI
# with read access to the bench's bucket, node.
#
# Kuma: the push URL is read from ~/.config/kuma-bob-essai-push. Up on every
# clean end (« nothing new » included), down on a failure. No file, no push.
#
#   ESSAI_PR=0     build and commit in the scratch clone, no push, no PR
#   BANC_DIR=<dir> read a local copy of the bucket instead of S3 (tests)
#   KEEP=1         keep the scratch directory
#   ESSAI_FORCE=1  build one even if tonight already has its test
#
# ONE A NIGHT is held by a state file, not by the schedule: the morning chain
# runs twice a night (2026-12-17: 02:36 and 04:36), and published two tests.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"

P=bob-essai
GH="${GH_BASE:-git@github.com:ludorl82}"
BUCKET="${BANC_BUCKET:-s3://banc-modeles-example-com}"
SRC=(--bucket "$BUCKET")
[ -n "${BANC_DIR:-}" ] && SRC=(--dir "$BANC_DIR")
PR="${ESSAI_PR:-1}"
KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-bob-essai-push" 2>/dev/null || true)}"

kuma() {
  [ -n "$KUMA_PUSH_URL" ] || { echo "$P: no Kuma URL — no heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=${2:0:200}" >/dev/null 2>&1 \
    || echo "$P: Kuma heartbeat failed (harmless)"
}
# fail <log line, English> <Kuma message, French>
fail() { echo "$P: $1"; kuma down "$2"; exit 1; }

# « <night> ok|open », written once a PR exists. The night is the date twelve
# hours ago, so that 23:00 and 04:00 are the same one. « open »: the PR is a
# draft or could not be merged. Kuma went down for that, and a later pass must
# not turn it green again: no heartbeat at all then.
STATE="${ESSAI_STATE:-$HOME/.local/state/bob-essai/last-night}"
night=$(date -d '12 hours ago' +%F)
read -r last_night last_result 2>/dev/null <"$STATE" || true
if [ "${last_night:-}" = "$night" ] && [ "${ESSAI_FORCE:-0}" != 1 ]; then
  echo "$P: tonight ($night) already has its test (${last_result:-?}), nothing to do"
  [ "${last_result:-}" = ok ] && kuma up "déjà un essai cette nuit"
  exit 0
fi
# A state file that cannot be written must not stop a test: it only means a
# second one tonight, and the log says so.
remember() {
  { mkdir -p "$(dirname "$STATE")" && echo "$night $1" >"$STATE"; } \
    || echo "$P: cannot write $STATE — a second test may be built tonight"
}

scratch=$(mktemp -d "/tmp/$P.XXXXXX")
trap '[ -n "${KEEP:-}" ] || rm -rf "$scratch"' EXIT
cd "$scratch" || fail "no work directory" "pas de répertoire de travail"

git clone -q --depth 1 --branch dev "$GH/labodeludo.dev.git" site 2>&1 \
  || fail "cannot clone labodeludo.dev" "clone de labodeludo.dev impossible"
[ -f site/scripts/essai-from-banc.py ] \
  || fail "the site has no scripts/essai-from-banc.py" "le site n'a pas scripts/essai-from-banc.py"

# One model per line: `<id>` or `<id> --quant <QUANT>`.
list=$(cd site && python3 scripts/essai-from-banc.py "${SRC[@]}" --list 2> "$scratch/list.err") \
  || fail "cannot list the candidates: $(tail -c 300 "$scratch/list.err" | tr '\n' ' ')" \
          "liste des candidats impossible (bucket du banc illisible ?)"
total=$(grep -c . <<<"$list" || true)
if [ "$total" -eq 0 ]; then
  echo "$P: no model waiting for a test"; kuma up "rien de neuf"; exit 0
fi

# The first whose branch does not exist yet: an open PR from an earlier
# night must not block the next model for ever.
choice="" id=""
while IFS= read -r line; do
  [ -n "$line" ] || continue
  model=${line%% *}
  quant=""
  case "$line" in *" --quant "*) quant=${line##* --quant } ;; esac
  # The same slug as the site's script: <id>[-<quant, lowercase, _ to ->].
  slug="$model"
  [ -n "$quant" ] && slug="$model-$(tr 'A-Z_' 'a-z-' <<<"$quant")"
  case "$slug" in *[!a-z0-9._-]*|"") echo "$P: skipping an odd name"; continue ;; esac
  if git ls-remote --exit-code --heads "$GH/labodeludo.dev.git" "essai/$slug" >/dev/null 2>&1; then
    echo "$P: essai/$slug already exists, next"; continue
  fi
  choice="$line"; id="$slug"; break
done <<<"$list"
if [ -z "$choice" ]; then
  echo "$P: $total waiting, each with a branch already"; kuma up "$total en attente, PR déjà ouvertes"; exit 0
fi
echo "$P: $total waiting; tonight: $choice"

# $choice is `<id>` or `<id> --quant <QUANT>`, both checked above: split on purpose.
# shellcheck disable=SC2086
( cd site && python3 scripts/essai-from-banc.py "${SRC[@]}" $choice ) > "$scratch/build-essai.log" 2>&1 \
  || fail "essai-from-banc failed for $id: $(tail -c 300 "$scratch/build-essai.log" | tr '\n' ' ')" \
          "essai-from-banc a échoué pour $id"
cat "$scratch/build-essai.log"

# Only the test's own eight files may have appeared.
changes=$(git -C site status --porcelain -uall | sed 's/^...//')
[ -n "$changes" ] || fail "nothing was written for $id" "rien d'écrit pour $id"
for c in $changes; do
  case "$c" in
    "scripts/essais/$id.json"|"src/content/casts/essai-$id.md"|"src/content/casts-en/essai-$id.md") ;;
    "public/casts/essai-$id.cast"|"public/casts/essai-$id-narrow.cast") ;;
    "public/casts/essai-$id-en.cast"|"public/casts/essai-$id-en-narrow.cast") ;;
    *) fail "file not allowed: $c — nothing published" "fichier hors permis : $c — rien n'est publié" ;;
  esac
done

# The site's whole build: Astro, then every guard (leaks, prose, diagrams).
guards=""
( cd site && npm ci --silent ) > "$scratch/npm.log" 2>&1 || guards+="npm ci failed; "
( cd site && SHOW_LIVE_ARCH=1 SHOW_TMUX=1 npm run build ) > "$scratch/build.log" 2>&1 \
  || guards+="build: $(grep -m3 -i -E 'error|refus|fuite' "$scratch/build.log" | tr '\n' ' ' | cut -c1-400); "
# The build may rewrite generated files; only the test's files are committed.
git -C site checkout -q -- . 2>/dev/null || true

summary=$(grep -m1 "^scripts/essais/" "$scratch/build-essai.log" || true)
title="Test: $id, from the bench"
# The backticks below are Markdown, not command substitutions.
# shellcheck disable=SC2016
{
  [ -n "$guards" ] && printf '> **Site guards failed**: %s\n\n' "$guards"
  printf 'A test built from the bench, untouched: `scripts/essai-from-banc.py %s`.\n\n' "$choice"
  printf '%s\n\n' "\`$summary\`"
  printf 'The data file, four casts (two languages, two widths) and two pages. '
  printf 'No model wrote any of it: the pages are templates filled with the bench figures, '
  printf 'and the answer in the cast is the one the bench captured.\n\n'
  printf 'Pages: `/casts/essai-%s/` and `/en/casts/essai-%s/`.\n\n' "$id" "$id"
  printf '%s\n\n' "Still waiting after this one: $((total - 1))."
  printf -- '---\nCronicle morning chain, nixos-iac `scripts/bob-essai.sh`. Guards: %s.\n' \
    "${guards:-npm run build passed, every guard included}"
} > "$scratch/body.md"

git -C site checkout -q -b "essai/$id"
# shellcheck disable=SC2086
git -C site add -- $changes
git -C site -c user.name="Bob (le banc)" -c user.email="labo@labo.invalid" \
  commit -q -m "$title" || fail "commit failed" "commit impossible"

if [ "$PR" != 1 ]; then
  echo "$P: ESSAI_PR=$PR — commit kept in $scratch/site, no push, no PR"; cat "$scratch/body.md"; exit 0
fi
git -C site push -q origin "essai/$id" 2>&1 || fail "cannot push essai/$id" "push de essai/$id impossible"
url=$(cd site && gh pr create --base dev --head "essai/$id" --title "$title" --body-file "$scratch/body.md" \
      ${guards:+--draft} 2>&1) || fail "gh pr create: $url" "gh pr create : $url"
echo "$P: $url${guards:+ (draft)}"
remember open
if [ -n "$guards" ]; then
  kuma down "PR brouillon, gardes en échec : $url"
  exit 1
fi
# The build passed and only the test's own files are in the PR: merge it to
# dev. Publishing to main is daily-bob-sync.sh's decision, not this script's.
if (cd site && gh pr merge "$url" --merge --delete-branch=false) > "$scratch/merge.log" 2>&1; then
  echo "$P: merged to dev"
  remember ok
  kuma up "essai $id fusionné dans dev : $url"
else
  fail "cannot merge $url: $(tail -c 200 "$scratch/merge.log" | tr '\n' ' ')" "PR ouverte mais pas fusionnée : $url"
fi
