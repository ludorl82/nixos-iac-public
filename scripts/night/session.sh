#!/usr/bin/env bash
# session.sh <label> <view> <doc> <words.txt> <state-dir>
#
# ONE night reconciliation session on LOCAL qwen4 (bob's Ollama, 128k),
# guided OpenCode harness. Called by docs-and-drawings.sh (reconcile_doc)
# when DIAGRAM_AUTHOR_PRIVATE=night; see scripts/night/README.md for the why.
#
#   <view>   the session's directory: labo/ (detached worktree) and one directory per repo
#   <doc>    the document, relative to labo/ (current-state.md)
#   <words>  words touched by the evening's commits (empty = rotation only)
#
# What it does:
#   0. checks that bob answers (otherwise code 4: the night is skipped, NO hosted fallback);
#   1. splits the document into claims (claims.py), picks the evening's ones
#      (selection.py: the delta first, then the rotation);
#   2. PASS 1 — in batches of NIGHT_BATCH_SIZE, one fresh OpenCode session per batch, as long as
#      the NIGHT_P1_MIN budget holds: one verdict per claim (night_verdict);
#   3. TRIAGE (triage.py) — contradictions of a SIMPLE FACT go to pass 2; the
#      relations go straight to the uncertainty queue;
#   4. PASS 2 — one fresh session per contradiction (at most NIGHT_P2_MAX, within
#      NIGHT_P2_MIN minutes; what is left goes to the uncertainty queue): the
#      only write is night_replace, bounded to the claim's lines;
#   5. everything that was not written goes to labo/nuit/incertitudes.md.
#
# Last line on stdout: « night: key=value … », read by the driver.
# Codes: 0 = done (even with no change), 2 = preparation failed, 4 = bob unreachable.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LABEL="$1"; VIEW="$2"; DOC="$3"; WORDS="$4"; STATE="$5"
BASEURL="${NIGHT_BASEURL:-http://bob.lab.example:11434/v1}"
BATCH_SIZE="${NIGHT_BATCH_SIZE:-40}"
P1_MIN="${NIGHT_P1_MIN:-25}"
P2_MAX="${NIGHT_P2_MAX:-15}"
P2_MIN="${NIGHT_P2_MIN:-10}"
MODEL="${NIGHT_MODEL:-qwen4}"
# Memory ceiling of ONE OpenCode batch (MiB), enforced by memory-guard.sh. A
# normal batch stays under 1.5 GiB; those of 2026-12-08 swelled to 12 GiB and
# the kernel killed one of Ludo's sessions along with them.
MEM_MAX="${NIGHT_MEM_MAX_MIB:-4096}"
# WRITING OFF BY DEFAULT (2026-12-08). On the first complete pass, A wrote
# 7 corrections on labo's cp-1 and 4 were wrong (OpenVPN rule read as
# « enabled » despite `disabled: ""`, defined aliases taken for referenced ones,
# HA pipelines confused with conversation entities, Autologon). All of them
# sentences of meaning, which the guards could not hold back. The night JUDGES
# only: every contradiction goes to Opus's queue. NIGHT_WRITE=1 turns pass 2
# back on, once a stricter guard has proven itself on these cases.
WRITE="${NIGHT_WRITE:-0}"
# THE THREE TIERS (tiers.py, README « Les trois étages »): 1 mechanical, without a model; 2 one
# grouped shot with the batch's casefile; 3 the loop below, for what the first two did not
# prove. NIGHT_TIERS=0: the loop alone, as before (2026-12-12: back on by default, Ludo's decision).
TIERS="${NIGHT_TIERS:-1}"
# NIGHT_GROUPED=0 turns off tier 2 alone (the grouped shot): tier 1 and the loop remain.
MEMORY="$STATE/proofs-$LABEL.json"

say() { echo "night[$LABEL]: $*" >&2; }

curl -fsS -m 15 "$BASEURL/models" 2>/dev/null | grep -Eq "\"$MODEL(:latest)?\"" || {
  say "bob is not answering ($BASEURL) or does not have the model $MODEL — the session is skipped, no fallback"
  echo "night: skipped=bob-unreachable"; exit 4; }

mkdir -p "$STATE"
# seven days of traces, to reread a night that went wrong
find "$STATE" -maxdepth 1 -name 'run-*' -mtime +7 -exec rm -rf {} + 2>/dev/null || true
R="$STATE/run-$LABEL-$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$R/p2" "$R/home"
# A ready-made install of @opencode-ai/plugin: in an empty HOME,
# OpenCode installs it in the background during the first batch, and that is what
# made it swell to 4–12 GiB (oc-template.sh says why).
OC_TEMPLATE="${NIGHT_OC_TEMPLATE:-$STATE/opencode-config}"
"$HERE/oc-template.sh" seed "$OC_TEMPLATE" "$R/home"
D="$VIEW/labo/$DOC"
[ -f "$D" ] || { say "document not found: $D"; echo "night: failed=document"; exit 2; }

# ---- recording relay (relay.py) ----
# The batches go through a local relay that keeps bob's RAW answer. A batch
# that ended normally has its recording deleted; that of a batch killed by the
# memory guard stays in $R/relay/<batch>/ (2026-12-09: a short answer from
# qwen4 makes OpenCode swell, and nobody kept its text). If the relay
# does not answer, the batches talk to bob directly: it never stops the night.
URL_OC="$BASEURL"
RELAY_PID=""
if [ "${NIGHT_RELAY:-1}" = 1 ]; then
  mkdir -p "$R/relay"
  python3 -I "$HERE/relay.py" "$BASEURL" "$R/relay" > "$R/relay/port" 2> "$R/relay/err" &
  RELAY_PID=$!
  trap '[ -n "$RELAY_PID" ] && kill "$RELAY_PID" 2>/dev/null' EXIT
  for _ in $(seq 50); do [ -s "$R/relay/port" ] && break; sleep 0.1; done
  port=$(head -1 "$R/relay/port" 2>/dev/null)
  if [ -n "$port" ] && curl -fsS -m 15 "http://127.0.0.1:$port/${BASEURL#http://*/}/models" 2>/dev/null | grep -Eq "\"$MODEL(:latest)?\""; then
    URL_OC="http://127.0.0.1:$port/${BASEURL#http://*/}"
  else
    say "relay silent — the batches talk to bob directly"
    kill "$RELAY_PID" 2>/dev/null; RELAY_PID=""
  fi
fi

n=$(wc -l < "$D")
python3 -I "$HERE/claims.py" "$D" 1 "$n" "$R/all.json" >/dev/null \
  || { echo "night: failed=claims"; exit 2; }
if [ -n "${NIGHT_SELECTION:-}" ]; then
  # an imposed selection (recall.sh: planted errors and controls), not the rotation
  cp "$NIGHT_SELECTION" "$R/sel.json" || { echo "night: failed=selection"; exit 2; }
  ndelta=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$R/sel.json")
  ntotal=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$R/all.json")
  kept_words="imposed selection"
else
read -r ndelta ntotal kept_words < <(python3 -I "$HERE/selection.py" "$R/all.json" "$D" "$WORDS" \
  "$STATE/cursor-$LABEL" "$R/sel.json") || { echo "night: failed=selection"; exit 2; }
fi
say "$ntotal claims; $ndelta touched by the delta${kept_words:+ ($kept_words)}"

# ---- tier 1: renew without a model the « confirmed » whose proofs still exist ----
SELF="$R/sel.json"; nmech=0; rotmech=0; ngrouped=0; echo '[]' > "$R/batch-m.json"
if [ "$TIERS" = 1 ] && [ -z "${NIGHT_SELECTION:-}" ]; then
  if read -r nmech rotmech < <(python3 -I "$HERE/tiers.py" mechanical "$R/sel.json" "$MEMORY" "$VIEW" "$D" \
        "$R/verdicts.json" "$R/rest-sel.json" "$R/batch-m.json"); then
    SELF="$R/rest-sel.json"
    say "tier 1: $nmech claims renewed without a model ($rotmech from the rotation)"
  else
    say "tier 1 failed: the night goes on without it"; nmech=0; rotmech=0; echo '[]' > "$R/batch-m.json"
  fi
else
  TIERS=0
fi

# traps <claims.json>: the known traps that concern THESE claims (traps.py;
# before 2026-12-09, the first 6,000 characters of the file, and the end was lost)
traps() {
  local p; [ -s "$VIEW/labo/nuit/pieges.md" ] || return 0
  p=$(python3 -I "$HERE/traps.py" "$VIEW/labo/nuit/pieges.md" "$1" "${NIGHT_TRAPS_MAX:-5000}") || return 0
  [ -n "$p" ] && printf '\n\nKnown traps (wrong readings already made; do not repeat them):\n%s' "$p"
}

AGENT1="You check, one by one, claims from a private infrastructure document against the lab's code repos, which are authoritative. Tools: night_search (exact text, short), night_read (range of lines), night_verdict (one per claim). For each claim, in order: spot the checkable value (name, number, port, version, region, role, direction of a connection), search for it with night_search, read the useful range with night_read, then call night_verdict. ONE SINGLE wrong value (a port, a number, a name, a direction of connection) is enough: status 'contradicted', with the excerpt that shows the right value. 'confirmed' requires a proof for EVERY value of the claim (several excerpts in \`proofs\` if needed); otherwise the tool refuses and says what is missing. If the repos say nothing about it, 'unverifiable', without searching more than three times. But if the repos name, for the same thing, a DIFFERENT value than the document (another model, another host, another port, another name), it is 'contradicted', not 'unverifiable': cite the excerpt that names the other value. Deal only with the current claim; fix nothing in this pass. Be brief between calls."
AGENT2="You fix ONE claim of a private infrastructure document, using a proof taken from the repos. Tools: night_read, night_search, night_replace. Call night_replace with: before = the smallest exact and unique fragment of the claim that is wrong, after = the same fragment fixed according to the proof, and the proof (repo, path, excerpt copied as is, which contains the new values). If the proof is not enough or if you are in doubt, do not call night_replace and say why in one sentence."

# opencode.json of a pass: <output> <tools> <steps> <instructions> <claims.json> <SA> <SB> <log>
config() {
  python3 - "$@" "$HERE/night-mcp.py" "$D" "$VIEW" "$R/verdicts.json" "$URL_OC" "$MODEL" <<'PY'
import json, sys
out, tools, steps, prompt, claims, sa, sb, log, srv, doc, root, ver, base, model = sys.argv[1:15]
off = ["bash", "edit", "write", "patch", "glob", "grep", "list", "read", "todowrite", "todoread",
       "webfetch", "websearch", "codesearch", "task", "skill", "question", "lsp", "multiedit", "apply_patch"]
cfg = {"$schema": "https://opencode.ai/config.json", "autoupdate": False, "share": "disabled",
  # NO SNAPSHOTS (2026-12-07): OpenCode copies the working directory into a shadow
  # git store before the first tool. Over the site and its node_modules that took
  # 2.5 min and 10.8 GiB, and the console (14 GiB) killed the session. Off: 780 MiB.
  "snapshot": False,
  # NO REASONING (2026-12-11). Under Ollama, qwen4 did not reason here;
  # llama-server reasons by default. The night of the 11th paid 5 times more
  # tokens per step for it (761 against 154): A judged 80 claims instead of 360.
  # The model's "options" → reasoning_effort: "none" in every request
  # (checked by capturing what OpenCode sends).
  "provider": {"bob": {"npm": "@ai-sdk/openai-compatible", "name": "bob's llama.cpp",
     "options": {"baseURL": base, "apiKey": "local"},
     "models": {model: {"name": model, "temperature": True, "reasoning": True, "tool_call": True,
                        "limit": {"context": 393216, "output": 16384},
                        "options": {"reasoningEffort": "none"}}}}},
  "model": f"bob/{model}",
  # The ONLY tools: those of night-mcp. `doom_loop: deny` stops a model that
  # repeats the same call instead of letting it run up to the ceiling.
  "mcp": {"night": {"type": "local", "enabled": True, "command": ["python3", "-I", srv],
     "environment": {"NIGHT_DOC": doc, "NIGHT_ROOT": root, "NIGHT_SA": sa, "NIGHT_SB": sb, "NIGHT_LOG": log,
                     "NIGHT_VERDICTS": ver, "NIGHT_CLAIMS": claims, "NIGHT_TOOLS": tools}}},
  "tools": {t: False for t in off},
  "default_agent": "night",
  "agent": {"night": {"mode": "primary", "description": "night", "steps": int(steps), "prompt": prompt,
            "permission": {"*": "deny", "doom_loop": "deny", "night_*": "allow"}}}}
json.dump(cfg, open(out, "w"), indent=1)
PY
}
# oc <config> <message> <timeout> <output> — isolated HOME: nothing of Ludo's OpenCode is read or touched
oc() {
  local batch; batch=$(basename "$4" .jsonl)
  [ -n "$RELAY_PID" ] && echo "$batch" > "$R/relay/current"
  ( cd "$VIEW" && HOME="$R/home" XDG_CONFIG_HOME="$R/home/.config" XDG_DATA_HOME="$R/home/.local/share" \
      XDG_STATE_HOME="$R/home/.local/state" OPENCODE_CONFIG="$1" OPENCODE_DISABLE_AUTOUPDATE=1 \
      "$HERE/memory-guard.sh" "$MEM_MAX" \
      timeout "$3" opencode run --format json --agent night "$2" < /dev/null > "$4" 2> "$4.err" )
  local rc=$?
  grep -h '^memory-guard:' "$4.err" 2>/dev/null | while read -r l; do say "$(basename "$4"): $l"; done
  "$HERE/oc-template.sh" keep "$OC_TEMPLATE" "$R/home"
  if [ -n "$RELAY_PID" ] && [ -d "$R/relay/$batch" ]; then
    if [ "$rc" = 137 ]; then say "$batch: bob's raw answers kept in $R/relay/$batch"
    else rm -rf "${R:?}/relay/${batch:?}"; fi
  fi
  return $rc
}

# ---- pass 1: verdicts, in batches, under a time budget ----
end_p1=$(( $(date +%s) + P1_MIN * 60 ))
total_sel=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$SELF")
rot_sent=$rotmech; batches=0; i=0
while [ "$i" -lt "$total_sel" ] && [ "$(date +%s)" -lt "$end_p1" ]; do
  python3 - "$SELF" "$i" "$BATCH_SIZE" "$R/batch.json" > "$R/batch.txt" <<'PY'
import json, sys
sel, i, n = json.load(open(sys.argv[1])), int(sys.argv[2]), int(sys.argv[3])
batch = sel[i:i + n]
json.dump(batch, open(sys.argv[4], "w"), ensure_ascii=False)
for a in batch:
    print(f"#{a['num']} (l. {a['lines']}): {a['seen']}")
PY
  [ -s "$R/batch.txt" ] || break
  rot_sent=$(( rot_sent + $(python3 -c 'import json,sys; print(sum(a["rotation"] for a in json.load(open(sys.argv[1]))))' "$R/batch.json") ))
  cp "$R/batch.json" "$R/batch-$i.json"
  # ---- tier 2: one grouped shot with the casefile; only the proven « confirmed » are kept ----
  cp "$R/batch-$i.json" "$R/rest-$i.json"
  if [ "$TIERS" = 1 ]; then
    if [ "${NIGHT_GROUPED:-1}" != 1 ]; then g_ok=0; g_ref=0
    elif read -r g_ok g_ref < <(python3 -I "$HERE/tiers.py" grouped "$R/batch-$i.json" "$VIEW" "$D" "$R/verdicts.json" \
          "$R/rest-$i.json" "$BASEURL" "$MODEL" 2> "$R/grouped-$i.err"); then
      ngrouped=$((ngrouped + g_ok)); say "tier 2, batch $i: $g_ok proven confirmations, $g_ref refused by the guards"
    else
      say "tier 2 failed (batch $i): the whole batch goes to the loop"; cp "$R/batch-$i.json" "$R/rest-$i.json"
    fi
    python3 - "$R/rest-$i.json" > "$R/batch.txt" <<'PY'
import json, sys
for a in json.load(open(sys.argv[1])):
    print(f"#{a['num']} (l. {a['lines']}): {a['seen']}")
PY
    if [ ! -s "$R/batch.txt" ]; then batches=$((batches + 1)); i=$((i + BATCH_SIZE)); continue; fi
  fi
  # ---- tier 3: the loop with tools, on what tier 2 did not prove ----
  config "$R/p1.json" "search,read,verdict" 300 "$AGENT1$(traps "$R/rest-$i.json")" "$R/rest-$i.json" 1 "$n" "$R/p1.log.jsonl"
  left=$(( (end_p1 - $(date +%s)) / 60 + 1 ))
  oc "$R/p1.json" "Document: labo/$DOC (private and written in French; real host names and addresses are normal in it). Give a verdict to EACH of the claims below, in order, with night_verdict. A table claim carries ONE value: check that value.

$(cat "$R/batch.txt")" "$(( left < 25 ? left : 25 ))m" "$R/p1-$i.jsonl" || true
  batches=$((batches + 1)); i=$((i + BATCH_SIZE))
done
python3 - "$R"/batch-*.json > "$R/judged.json" <<'PY'
import json, sys
out = []
for f in sys.argv[1:]:
    out += json.load(open(f))
print(json.dumps(out, ensure_ascii=False))
PY
round=$(python3 -I "$HERE/selection.py" advance "$STATE/cursor-$LABEL" "$rot_sent" "$ntotal")
if [ "$TIERS" = 1 ]; then   # the confirmations judged tonight (proofs included) feed tomorrow's tier 1
  python3 -I "$HERE/tiers.py" memorize "$MEMORY" "$R/verdicts.json" "$VIEW" "$R/judged.json" >/dev/null 2>&1 \
    || say "proof memory: update failed (the night goes on)"
fi

# ---- triage, then pass 2 on the contradicted simple facts ----
written=0; p2=0; end_p2=$(( $(date +%s) + P2_MIN * 60 ))
for num in $(python3 -I "$HERE/triage.py" to-fix "$R/judged.json" "$R/verdicts.json"); do
  [ "$WRITE" = 1 ] || break
  [ "$p2" -ge "$P2_MAX" ] && break
  [ "$(date +%s)" -lt "$end_p2" ] || break
  p2=$((p2 + 1))
  python3 - "$R/judged.json" "$num" > "$R/p2/$num.claim.json" <<'PY'
import json, sys
print(json.dumps([a for a in json.load(open(sys.argv[1])) if a["num"] == int(sys.argv[2])], ensure_ascii=False))
PY
  lines=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["lines"])' "$R/p2/$num.claim.json")
  config "$R/p2.json" "read,search,replace" 25 "$AGENT2$(traps "$R/p2/$num.claim.json")" "$R/p2/$num.claim.json" "${lines%-*}" "${lines#*-}" "$R/p2/$num.log.jsonl"
  msg=$(python3 - "$R/p2/$num.claim.json" "$R/verdicts.json" "$num" "$DOC" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))[0]
v = json.load(open(sys.argv[2]))[sys.argv[3]]
print(f"""Document: labo/{sys.argv[4]}, lines {a["lines"]}. Claim (exact text):
<<<
{a["text"]}
>>>
Judged contradicted in pass 1: {v.get("note", "")}
Proof found: {v.get("repo")}/{v.get("path")}: “{v.get("excerpt")}”
Check the proof with night_read, then fix with night_replace, or explain why you are not fixing it.""")
PY
)
  left=$(( (end_p2 - $(date +%s)) / 60 + 1 ))
  oc "$R/p2.json" "$msg" "$(( left < 10 ? left : 10 ))m" "$R/p2/$num.jsonl" || true
  grep -q '"ok": true' "$R/p2/$num.log.jsonl" 2>/dev/null && written=$((written + 1))
done

nunc=$(python3 -I "$HERE/triage.py" uncertain "$R/judged.json" "$R/verdicts.json" "$R/p2" \
  "$VIEW/labo/nuit/incertitudes.md" "$LABEL" "$DOC")
# the mechanical check of neighbouring values (triage.py neighbours), without a model
nneigh=$(python3 -I "$HERE/triage.py" neighbours "$R/judged.json" "$R/verdicts.json" "$VIEW" \
  "$VIEW/labo/nuit/incertitudes.md" "$LABEL" "$DOC" "$STATE/neighbours-seen-$LABEL") || nneigh=0
python3 - "$R/verdicts.json" "$R/judged.json" <<'PY' >&2
import collections, json, os, sys
v = json.load(open(sys.argv[1])) if os.path.exists(sys.argv[1]) and os.path.getsize(sys.argv[1]) else {}
print("night: verdicts", dict(collections.Counter(x["status"] for x in v.values())), "out of", len(json.load(open(sys.argv[2]))), "sent")
PY
njudged=$(python3 -c 'import json,os,sys; p=sys.argv[1]; print(len(json.load(open(p))) if os.path.exists(p) and os.path.getsize(p) else 0)' "$R/verdicts.json")
echo "night: judged=$njudged sent=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$R/judged.json") total=$ntotal delta=$ndelta batches=$batches corrections=$written mechanical=$nmech grouped=$ngrouped uncertain=$((nunc + nneigh)) neighbours=$nneigh round=$([ -n "$round" ] && echo 1 || echo 0) traces=$R"
