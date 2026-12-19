#!/usr/bin/env bash
# recall.sh [state]: measures what the night MISSES. Plants RECALL_N known errors in a
# COPY of labo/current-state.md (a throwaway view taken from origin), adds as many
# untouched controls, has them judged by the same session as the night (session.sh, qwen4
# on bob, writing off), and writes one line: caught, wrongly confirmed, false
# alarms. Nothing is pushed, nothing is written outside <state> (default:
# ~/.local/state/nightly-diagram-sync/night); the view is deleted at the end.
# Why: recall.py. Once a week, from docs-and-drawings.sh.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
STATE="${1:-$HOME/.local/state/nightly-diagram-sync/night}"
GIT_BASE="${GIT_BASE:-$HOME/git/ludorl82}"
N="${RECALL_N:-10}"
SEED="${RECALL_SEED:-$(date -u +%G-%V)}"   # one seed per week: a different draw, replayable
DOC=current-state.md
mkdir -p "$STATE"
V=$(mktemp -d "$STATE/recall-view.XXXXXX"); trap 'rm -rf "$V"' EXIT
for r in labo nixos-iac k3s-iac aws-iac cloudflare-iac pfsense-iac ha-iac labodeludo.dev mcp-servers; do
  [ -d "$GIT_BASE/$r/.git" ] || continue
  ref=origin/cp-1; git -C "$GIT_BASE/$r" rev-parse -q --verify "$ref" >/dev/null || ref=origin/main
  git -C "$GIT_BASE/$r" archive --prefix="$r/" "$ref" | tar -x -C "$V" || { echo "recall: failed — $r"; exit 1; }
done
rm -f "$STATE/recall/neighbours-seen-R"   # every week, the mechanical check starts from scratch
python3 -I "$HERE/recall.py" plant "$V/labo/$DOC" "$V" "$SEED" "$N" "$V/recall" >&2 \
  || { echo "recall: failed — planting"; exit 1; }
out=$(NIGHT_SELECTION="$V/recall/sel.json" NIGHT_WRITE=0 NIGHT_OC_TEMPLATE="${NIGHT_OC_TEMPLATE:-$STATE/opencode-config}" NIGHT_P1_MIN="${RECALL_MIN:-15}" \
      "$HERE/session.sh" R "$V" "$DOC" /dev/null "$STATE/recall" | tail -1)
rc=$?
[ "$rc" = 0 ] || { echo "recall: failed — session (rc=$rc) $out"; exit 1; }
R=$(sed -n 's/.*traces=//p' <<<"$out")
line="$(python3 -I "$HERE/recall.py" score "$V/recall/key.json" "$R/verdicts.json" "$V/labo/nuit/incertitudes.md") (seed $SEED)"
cp "$V/recall/key.json" "$R/key.json" 2>/dev/null
echo "$(date -u +%FT%TZ) $line" >> "$STATE/recall.log"
echo "$line"
