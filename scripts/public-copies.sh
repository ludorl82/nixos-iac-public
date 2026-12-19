#!/usr/bin/env bash
# public-copies — the public copies, every night, reviewed by qwen4 before they leave.
# Night session G (the letter: scripts/night/README.md, "Les lettres").
#
# Decided by Ludo on 2026-12-11. Until then, publish-snapshots.sh only ran by hand
# (« le passage du privé au public reste une décision humaine ») and nobody had run it
# since 2026-10-19: the site's architecture diagram showed the lab of mid-October
# (no robin, no nova, no llama.cpp). Ludo: « je ne veux pas avoir à me pencher
# là-dessus », and no Claude plan usage every night. So:
#   - every night: sanitizing + gate (unchanged, closed by default), then qwen4
#     (local, on bob) reviews the diff against what is public today, and only what
#     it lets through leaves;
#   - every Sunday: Opus reviews what left during the week and alerts if something
#     private got out (public-copies-audit.sh), and settles qwen4's refusals (false
#     alarms -> acceptes.json, the publication resumes on its own).
#
# What this script guarantees:
#   - it NEVER reads the shared checkouts of ~/git/ludorl82: it clones each repo
#     fresh from GitHub (no draft from another session, no "dirty tree");
#   - what qwen4 reviews is, byte for byte, what gets pushed
#     (publish-snapshots.sh --prepare then --publish-prepared, on the same directory);
#   - an unchanged repo is not republished; a refused repo stays at its previous copy;
#   - every published diff is kept (publies/) for Opus's Sunday audit, and every
#     refusal (refus/) with its verdict, for Opus to settle.
#
# Started by Cronicle ("Copies publiques (nuit)", 02:30, before the 03:30 bench)
# through a forced-command key on the console: run-from-cp-1.sh public-copies.sh
# (publication-nuit.sh until 2026-12-12).
# Lease on bob (scripts/night/bob-lease.sh): the bench does not cut qwen4 off mid-run.
# Kuma probe (push) in ~/.config/kuma-publication-nuit-push: green = everything that
# had changed went out; RED = at least one refusal or failure (the message says which).
#
# The state directory (~/.local/state/publication-nuit, with publies/, refus/,
# acceptes.json) and the Kuma push file keep their old French names ON PURPOSE:
# they live outside the repo and public-copies-audit.sh reads them.
# Kuma messages (the $bilan lines, fail()) stay in French: Ludo reads them on his phone.
#
# Settings (for tests):
#   PUBLIC_COPIES_PUSH=0   do everything but push
#   GH_BASE                where to clone the private repos from (git@github.com:ludorl82)
#   PUBLIC_COPIES_STATE    the state (~/.local/state/publication-nuit)
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"
export LC_ALL=C
P=public-copies
DIR="$(cd "$(dirname "$0")" && pwd)"
GH="${GH_BASE:-git@github.com:ludorl82}"
PUBLIC="${PUBLISH_CLONE_BASE:-https://github.com/ludorl82}"
PUSH="${PUBLIC_COPIES_PUSH:-1}"
STATE="${PUBLIC_COPIES_STATE:-$HOME/.local/state/publication-nuit}"
BOB_V1="${BOB_V1:-http://bob.lab.example:11434/v1}"; export BOB_V1
LEASE="${LEASE_BOB_CMD:-$DIR/night/bob-lease.sh}"
mapfile -t REPOS < <(sed -n 's/^REPOS=(\(.*\))$/\1/p' "$DIR/publish-snapshots.sh" | tr ' ' '\n')

KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-publication-nuit-push" 2>/dev/null || true)}"
kuma() { # kuma <up|down> <msg>
  [ -n "$KUMA_PUSH_URL" ] || { echo "$P: no Kuma URL — no heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=${2:0:200}" >/dev/null 2>&1 \
    || echo "$P: Kuma heartbeat failed (harmless)"
}
fail() { echo "$P: $1"; kuma down "$1"; exit 1; }

mkdir -p "$STATE/publies" "$STATE/refus"
[ -f "$STATE/acceptes.json" ] || echo '[]' > "$STATE/acceptes.json"
# a month of published diffs and refusals is enough for the weekly audit
find "$STATE/publies" "$STATE/refus" -type f -mtime +45 -delete 2>/dev/null || true

scratch=$(mktemp -d /tmp/$P.XXXXXX)
holder="publication-$$"
trap '"$LEASE" release "$holder" >/dev/null 2>&1; rm -rf "$scratch"' EXIT
umask 077

# ---- 1. fresh clones, never the shared checkouts ----
mkdir -p "$scratch/git/ludorl82"
for r in "${REPOS[@]}"; do
  git clone -q --depth 1 "$GH/$r.git" "$scratch/git/ludorl82/$r" 2>&1 || fail "clone de $r raté"
done

# ---- 2. sanitizing + gate, without pushing anything ----
PUBLISH_GIT_BASE="$scratch/git/ludorl82" "$DIR/publish-snapshots.sh" --prepare "$scratch/prep" \
  > "$scratch/prepare.log" 2>&1
sed 's/^/  /' "$scratch/prepare.log"

# ---- 3. the diff of each prepared repo against what is public today ----
# $summary lines become the Kuma message: French on purpose.
mkdir -p "$scratch/pub" "$scratch/diff"
changed=(); summary=(); red=0
for r in "${REPOS[@]}"; do
  if [ ! -d "$scratch/prep/$r-public" ]; then
    summary+=("$r: barrière refusée"); red=1; continue
  fi
  git clone -q --depth 1 "$PUBLIC/$r-public.git" "$scratch/pub/$r-public" 2>/dev/null \
    || { summary+=("$r: copie publique illisible — rien comparé, rien publié"); red=1; continue; }
  ( cd "$scratch" && diff -ruN --exclude=.git "pub/$r-public" "prep/$r-public" > "diff/$r.diff" )
  if [ ! -s "$scratch/diff/$r.diff" ]; then
    summary+=("$r: inchangé"); continue
  fi
  changed+=("$r")
done
echo "$P: to review: ${changed[*]:-(nothing)}"

# ---- 4. qwen4 reviews what changed ----
if [ ${#changed[@]} -gt 0 ]; then
  "$LEASE" wait 20 "$BOB_V1" || fail "qwen4 (bob) ne répond pas — rien n'est publié"
  "$LEASE" take 90 "$holder" || echo "$P: lease not taken (harmless)"
fi
# prep/approuves: the list publish-snapshots.sh --publish-prepared reads (its name, not ours)
: > "$scratch/prep/approuves"
day=$(date +%F)
for r in "${changed[@]}"; do
  python3 -I "$DIR/public-copies-qwen.py" "$r" "$scratch/diff/$r.diff" "$STATE/acceptes.json" \
    > "$scratch/verdict-$r.json" 2> "$scratch/qwen-$r.log"
  rc=$?
  sed 's/^/  /' "$scratch/qwen-$r.log"
  lines=$(grep -c '^+[^+]\|^+$' "$scratch/diff/$r.diff" || true)
  if [ "$rc" = 0 ]; then
    echo "$r" >> "$scratch/prep/approuves"
    cp "$scratch/diff/$r.diff" "$STATE/publies/$day-$r.diff"
    summary+=("$r: relu, $lines ligne(s) ajoutée(s)")
  else
    cp "$scratch/diff/$r.diff" "$STATE/refus/$day-$r.diff"
    cp "$scratch/verdict-$r.json" "$STATE/refus/$day-$r.json"
    # the verdict keeps its French keys (on-disk format, see public-copies-qwen.py)
    reason=$(python3 -c 'import json,sys
d = json.load(open(sys.argv[1])); p = d.get("passages") or []
print(d.get("erreur") or ("%d passage(s), ex. %s : %s" % (len(p), p[0]["fichier"], p[0]["raison"]) if p else "?"))' \
      "$scratch/verdict-$r.json" 2>/dev/null || echo "verdict illisible")
    summary+=("$r: REFUSÉ par qwen4 ($reason)"); red=1
    rm -f "$STATE/publies/$day-$r.diff"
  fi
done

# ---- 5. publish what was approved, exactly what was reviewed ----
if [ -s "$scratch/prep/approuves" ]; then
  if [ "$PUSH" != 1 ]; then
    echo "$P: PUBLIC_COPIES_PUSH=$PUSH — approved, not pushed: $(tr '\n' ' ' < "$scratch/prep/approuves")"
    for r in $(cat "$scratch/prep/approuves"); do rm -f "$STATE/publies/$day-$r.diff"; done
  elif ! "$DIR/publish-snapshots.sh" --publish-prepared "$scratch/prep" > "$scratch/publish.log" 2>&1; then
    sed 's/^/  /' "$scratch/publish.log"
    for r in $(cat "$scratch/prep/approuves"); do
      grep -q "$r: published" "$scratch/publish.log" || rm -f "$STATE/publies/$day-$r.diff"
    done
    summary+=("poussée en échec, voir le journal"); red=1
  else
    sed 's/^/  /' "$scratch/publish.log"
  fi
fi

msg=$(printf '%s ; ' "${summary[@]}")
echo "$P: $msg"
[ "$red" = 0 ] && kuma up "$msg" || kuma down "$msg"
[ "$red" = 0 ]
