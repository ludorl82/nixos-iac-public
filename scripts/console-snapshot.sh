#!/usr/bin/env bash
# The forced command of the Cronicle event "Console instantané" — 23:00 local
# (the Cronicle event title is owned by Cronicle and keeps its French name).
# Night session I (the letter: scripts/night/README.md, « Les lettres »).
# Kuma push monitor (absence-shaped), URL in ~/.config/kuma-console-instantane-push.
#
# Names that keep the old French "instantane" ON PURPOSE, because something
# outside this script owns them: the Kuma push URL file above (on-disk state);
# the Cronicle event title and the coquille ssh key / Secret
# cronicle-ssh-console-instantane; in the labodeludo.dev repo,
# scripts/console/instantane.mjs, its JSON fields and status values
# (windows, status, "publiee", retirees, generated) and the published object
# console/instantane.json that /casts reads; in the labo repo,
# console-instantane.txt. Rename them only together with their owners.
#
# Publishes the public snapshot of the console's tmux session « claude » that
# the top of labodeludo.dev/casts/ shows: every window, the conversation in it,
# sanitized. The work — reading the transcripts, the private replacements, the
# allowlist and denylist, the review by qwen4 on bob — lives in the SITE
# repo (scripts/console/instantane.mjs), next to the page that reads it; this
# only clones main, feeds it the private config, and uploads the result.
#
# MAIN, not dev: the snapshot crosses private -> public with no human in the
# loop, so it must run code that was reviewed and merged, never a dev branch.
#
# The private half comes from labo ORIGIN/cp-1 (console-instantane.txt,
# public-denylist.txt), read with `git show` after a fetch: the checkout on
# the console is shared with interactive sessions and may sit on any branch.
#
# Fail closed. Any error before the upload means no upload: yesterday's
# snapshot stays up, Kuma goes down with the reason, and an exit code that is
# not 0 turns the Cronicle event red. Never a less-guarded snapshot.
#
# The detailed report (which guard removed which passage) is this job's log,
# on the console, under ~/.local/state/jobs/console-snapshot/. It names real
# hosts' replacement targets and passage numbers; it never goes public.
#
# Takes no arguments, deliberately: forced-command key, one script.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"

KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-console-instantane-push" 2>/dev/null || true)}"
kuma() { # kuma <up|down> <msg>
  [ -n "$KUMA_PUSH_URL" ] || { echo "console-snapshot: no kuma push url — skipping heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=$2" >/dev/null 2>&1 \
    || echo "console-snapshot: kuma push failed (non-fatal)"
}
fail() { echo "console-snapshot: $1"; kuma down "$1"; exit 1; }

LABO_REPO="$HOME/git/ludorl82/labo"
PUBLIC="https://labodeludo.dev/console/instantane.json"
R2_PROFILE="${R2_PROFILE:-r2-labodeludo-live}"
R2_TARGET="s3://labodeludo-live/console/instantane.json"

scratch=$(mktemp -d /tmp/console-snapshot.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
umask 077

git clone -q --depth 1 --branch main git@github.com:ludorl82/labodeludo.dev.git "$scratch/site" 2>&1 \
  || fail "could not clone labodeludo.dev main"
echo "console-snapshot: labodeludo.dev main at $(git -C "$scratch/site" rev-parse --short HEAD)"
[ -f "$scratch/site/scripts/console/instantane.mjs" ] || fail "main has no scripts/console/instantane.mjs yet"

git -C "$LABO_REPO" fetch -q origin cp-1 2>&1 || fail "could not fetch labo"
git -C "$LABO_REPO" show origin/cp-1:console-instantane.txt > "$scratch/config.txt" \
  || fail "labo cp-1 has no console-instantane.txt"
git -C "$LABO_REPO" show origin/cp-1:public-denylist.txt > "$scratch/denylist.txt" \
  || fail "labo cp-1 has no public-denylist.txt"

# The claude.ai chats deposited by chat_deposer (labo/conversations/), for the « claude.ai »
# window. Only the ones the night job judged publishable and not sensitive are used (the
# site script filters); none yet is fine, so a missing folder is not an error.
mkdir -p "$scratch/conv"
git -C "$LABO_REPO" archive origin/cp-1 conversations 2>/dev/null | tar -x -C "$scratch/conv" 2>/dev/null || true

PUBLIC_DENYLIST_FILE="$scratch/denylist.txt" \
  node "$scratch/site/scripts/console/instantane.mjs" \
    --config "$scratch/config.txt" --out "$scratch/snapshot.json" \
    --conversations "$scratch/conv/conversations" 2>&1 \
  || fail "the snapshot did not complete — nothing uploaded"

read_json() { # read_json <file> : prints "<generated>\t<summary>"
  python3 - "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
w = d["windows"]
pub = [x for x in w if x["status"] == "publiee"]
gone = sum(x.get("retirees", 0) for x in pub)
# The summary is the Kuma message: it stays French (Ludo reads it on his phone).
print(d["generated"] + "\t" + f"{len(pub)} publiées, {len(w) - len(pub)} retenues, {gone} passages retirés")
PY
}
meta=$(read_json "$scratch/snapshot.json") || fail "the snapshot is not readable JSON"
generated=${meta%%$'\t'*}
summary=${meta#*$'\t'}

# The file goes to the R2 bucket that the Worker labodeludo-live serves
# (cloudflare-iac): the site is on Cloudflare Pages, which takes no file
# dropped beside a deploy. R2 is the only target since 2026-12-19; S3 got a
# copy until then. The aws profile carries the key and the endpoint_url;
# neither is written here. No profile means nothing can be published, so that
# is a failure, like a failed upload; the read-back below then checks what the
# site serves. The two checksum settings: a recent aws CLI adds a checksum by
# default that R2 does not always accept.
aws configure list-profiles 2>/dev/null | grep -qxF "$R2_PROFILE" \
  || fail "no aws profile $R2_PROFILE on the console — nothing uploaded"
AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required \
  aws --profile "$R2_PROFILE" s3 cp "$scratch/snapshot.json" "$R2_TARGET" --only-show-errors \
  --content-type application/json 2>&1 \
  || fail "upload to R2 failed — the site keeps serving the previous copy"

# Read it back the way a visitor would. A cache-busting query, because the
# point is to see what the origin now serves, not what an edge kept.
served=$(curl -fsS --max-time 20 "$PUBLIC?v=$(date +%s)" \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["generated"])' 2>/dev/null) || served=""
[ "$served" = "$generated" ] || fail "uploaded $generated but the site serves '${served:-nothing}'"

echo "console-snapshot: published $generated — $summary"
kuma up "$summary"
