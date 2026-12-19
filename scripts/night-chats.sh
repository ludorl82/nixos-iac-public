#!/usr/bin/env bash
# The forced command of the Cronicle event "Chats de la nuit" — 22:00 local (Cronicle is the authority).
# Night session J (the letter: scripts/night/README.md, « Les lettres »).
# Kuma push monitor (absence-shaped), URL in ~/.config/kuma-chats-nuit-push.
#
# Summarizes and judges the claude.ai chats deposited by chat_deposer in
# labo/conversations/ (see night-chats.py: the model is LOCAL, when in doubt
# it is no, judging is not publishing). Runs BEFORE the 23:00 snapshot: the site's
# « claude.ai » window reads the verdict, so it must exist before it.
#
# Commits DIRECTLY to labo cp-1, but only the conversation files this run
# wrote, added by name, never a sweep. Fail closed: model unreachable or the
# denylist missing means nothing written, Kuma down with the reason, red in
# Cronicle. No hosted fallback, ever — these chats are private.
set -uo pipefail
export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"

# The Kuma push file keeps its old name (kuma-chats-nuit-push) on purpose: it lives
# on coquille, outside the repo.
KUMA_PUSH_URL="${KUMA_PUSH_URL:-$(cat "$HOME/.config/kuma-chats-nuit-push" 2>/dev/null || true)}"
kuma() { # kuma <up|down> <msg>
  [ -n "$KUMA_PUSH_URL" ] || { echo "night-chats: no kuma push url — skipping heartbeat"; return 0; }
  curl -fsS --max-time 10 -G "$KUMA_PUSH_URL" \
    --data-urlencode "status=$1" --data-urlencode "msg=$2" >/dev/null 2>&1 \
    || echo "night-chats: kuma push failed (non-fatal)"
}
fail() { echo "night-chats: $1"; kuma down "$1"; exit 1; }

DIR="$(cd "$(dirname "$0")" && pwd)"
scratch=$(mktemp -d /tmp/night-chats.XXXXXX)
trap 'rm -rf "$scratch"' EXIT
umask 077

git clone -q --depth 50 --branch cp-1 "${LABO_REMOTE:-git@github.com:ludorl82/labo.git}" "$scratch/labo" 2>&1 \
  || fail "could not clone labo"
[ -f "$scratch/labo/public-denylist.txt" ] || fail "labo cp-1 has no public-denylist.txt"

out=$(python3 -I "$DIR/night-chats.py" "$scratch/labo" "$scratch/labo/public-denylist.txt" 2> "$scratch/detail.log")
rc=$?
cat "$scratch/detail.log"
echo "$out"
if [ "$rc" -ne 0 ] && ! grep -q '^WROTE ' <<<"$out"; then
  fail "no conversation written (rc=$rc): $(tail -1 "$scratch/detail.log" | cut -c1-120)"
fi

mapfile -t files < <(grep '^WROTE ' <<<"$out" | sed 's/^WROTE //')
# The « bilan » line is French on purpose: it is the Kuma message.
summary=$(grep '^bilan' <<<"$out" | tail -1)
if [ "${#files[@]}" -gt 0 ]; then
  git -C "$scratch/labo" add -- "${files[@]}"
  git -C "$scratch/labo" -c user.name="labo (night chats)" -c user.email="labo@labo.invalid" \
    commit -q -m "conversations: ${#files[@]} judged by the night

Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>
Claude-Session: https://claude.ai/code/session_EXEMPLE" \
    || fail "commit failed"
  git -C "$scratch/labo" push -q origin HEAD:cp-1 2>&1 || { git -C "$scratch/labo" pull -q --rebase origin cp-1 && git -C "$scratch/labo" push -q origin HEAD:cp-1; } \
    || fail "push to labo cp-1 failed — nothing recorded"
fi

if [ "$rc" -ne 0 ]; then
  kuma down "partial: $summary"
  exit 1
fi
kuma up "$summary"
echo "night-chats: $summary"
