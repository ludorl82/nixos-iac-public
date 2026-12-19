#!/usr/bin/env bash
# End-to-end harness for docs-and-drawings.sh.
#
# The driver derives everything from $HOME — GIT_BASE, the state dir, the
# credential files, and (line 48) PATH itself, which it resets to
# $HOME/.local/bin first. So a fake HOME is enough to own the whole world it
# runs in: repos, remotes, `claude`, `npm`, Kuma, ntfy. The only things not
# already derived are the hardcoded GitHub URLs, which git's
# `url.<base>.insteadOf` rewrites to local bare repos, and the drift-gate URL,
# which reads $KUMA_STATUS.
#
# Nothing here touches the real repos, the real remotes, or the real monitor.
#
#   ./docs-and-drawings-test.sh            # all scenarios
#   ./docs-and-drawings-test.sh race       # one scenario
set -uo pipefail

# The scenarios were written for the hosted sessions; since the local author
# became the default for A and C (2026-12-07), every run asks for the hosted
# one by name — including the ones that start the driver without run_driver.
# The night* scenarios override it per run.
export DIAGRAM_AUTHOR_PRIVATE=qwen DIAGRAM_AUTHOR_PUBLIC=hosted
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DRIVER="$SCRIPTS/docs-and-drawings.sh"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/dsync-test.XXXXXX")
# DSYNC_KEEP=1 leaves the fake worlds behind for post-mortem
[ -n "${DSYNC_KEEP:-}" ] && trap 'printf "\nworlds kept: %s\n" "$ROOT"' EXIT \
                         || trap 'rm -rf "$ROOT"' EXIT
pass=0; failed=0; only="${1:-}"

say()  { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()   { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass+1)); }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; failed=$((failed+1)); }
# check <description> <regex> — asserts against the captured run output
check() { grep -Eq "$2" "$OUT" && ok "$1" || { bad "$1"; printf '       wanted /%s/\n' "$2"; }; }
nocheck() { grep -Eq "$2" "$OUT" && { bad "$1"; printf '       did NOT want /%s/\n' "$2"; } || ok "$1"; }
# kuma_was <up|down> — did the driver actually push that status to the monitor?
# This is the honesty assertion: every scenario must reach the monitor, and
# with the right verdict. A silent night is the bug we are testing for.
kuma_was() { grep -q "GET /push?status=$1" "$KUMA_LOG" 2>/dev/null; }

# --------------------------------------------------------------------------
# A world the driver can run in
# --------------------------------------------------------------------------
# $1 = home dir to build. Creates bare "remotes" + working clones for the 4
# private repos, labo, the 4 public snapshots and the site.
build_world() {
  local H="$1" r
  export HOME="$H"
  mkdir -p "$H/git/ludorl82" "$H/remotes" "$H/.local/bin" "$H/.config"

  gitq() { git -C "$1" -c user.email=t@t -c user.name=t "${@:2}"; }

  for r in nixos-iac k3s-iac aws-iac cloudflare-iac labo; do
    git init -q --bare "$H/remotes/$r.git"
    git clone -q "$H/remotes/$r.git" "$H/git/ludorl82/$r" 2>/dev/null
    echo "seed" > "$H/git/ludorl82/$r/README.md"
    gitq "$H/git/ludorl82/$r" add README.md
    gitq "$H/git/ludorl82/$r" commit -qm seed
    gitq "$H/git/ludorl82/$r" push -q origin HEAD:cp-1
    gitq "$H/git/ludorl82/$r" branch -q --set-upstream-to=origin/cp-1 cp-1 2>/dev/null
  done
  # the docs the private sessions reconcile. physical-layout.md names the one
  # fixture model on purpose: emit-fleet's check_racked refuses a racked device
  # whose model the doc does not mention, which is the whole point of that gate
  # — the two inventories must not drift apart.
  echo "# current-state.md" > "$H/git/ludorl82/labo/current-state.md"
  printf '# physical-layout.md\n\nrack-a, U1 : commutateur Netgear GS348.\n' \
    > "$H/git/ludorl82/labo/physical-layout.md"
  # emit-fleet cross-checks nixos-iac/hosts/ against the iacDeclared devices and
  # refuses outright when the directory is absent. An empty one is a valid world:
  # no declared hosts, no iacDeclared devices, the two sets agree.
  mkdir -p "$H/git/ludorl82/nixos-iac/hosts"
  : > "$H/git/ludorl82/nixos-iac/hosts/.keep"
  # The seed's durable source. It stopped being an LLM deliverable on
  # 2026-08-19 — emit-fleet.py validates and copies this file instead — and
  # the fake world was never given one, so the seed failed here for a missing
  # input rather than for anything under test. One racked, undeclared device
  # is enough: emit-fleet's declared-half gate compares `hosts/*` against the
  # `iacDeclared: true` names, and this world has neither.
  cat > "$H/git/ludorl82/labo/fleet.json" <<'JSON'
{
  "fleetVersion": 1,
  "devices": [
    {
      "name": "sw-01",
      "class": "switch",
      "network": "vlan10",
      "role": "commutateur de la baie",
      "iacDeclared": false,
      "location": "rack-a",
      "rackOrder": 1,
      "model": "Netgear GS348"
    }
  ]
}
JSON
  gitq "$H/git/ludorl82/labo" add -A
  gitq "$H/git/ludorl82/labo" commit -qm docs
  gitq "$H/git/ludorl82/labo" push -q

  # the prompts the driver feeds to `claude`
  mkdir -p "$H/git/ludorl82/nixos-iac/scripts/prompts"
  for p in current-state-sync.md physical-layout-sync.md fleet-seed.md; do
    echo "prompt $p" > "$H/git/ludorl82/nixos-iac/scripts/prompts/$p"
  done

  # The seed calls a REAL script by path — emit-fleet.py, with host-map.env
  # beside it — rather than a stub on PATH. This world stopped shipping them
  # when that step was added, so the driver refused the seed for a missing
  # file and eight assertions across four scenarios went red for a reason
  # that had nothing to do with what they were testing. Copy the real ones:
  # they are deterministic, they read only what this world contains, and a
  # stub would have hidden the very gate the seed exists to exercise.
  cp "$SCRIPTS/emit-fleet.py" "$SCRIPTS/host-map.env" \
     "$H/git/ludorl82/nixos-iac/scripts/"
  gitq "$H/git/ludorl82/nixos-iac" add -A
  gitq "$H/git/ludorl82/nixos-iac" commit -qm prompts
  gitq "$H/git/ludorl82/nixos-iac" push -q

  # public snapshots
  for r in nixos-iac-public k3s-iac-public aws-iac-public cloudflare-iac-public; do
    git init -q --bare "$H/remotes/$r.git"
    local t="$ROOT/mk-$r"; rm -rf "$t"; git clone -q "$H/remotes/$r.git" "$t" 2>/dev/null
    echo '{"nodes":[]}' > "$t/topology.json"
    gitq "$t" add -A; gitq "$t" commit -qm seed; gitq "$t" push -q origin HEAD:cp-1
  done

  # the site, on dev
  git init -q --bare "$H/remotes/labodeludo.dev.git"
  local s="$ROOT/mk-site"; rm -rf "$s"; git clone -q "$H/remotes/labodeludo.dev.git" "$s" 2>/dev/null
  mkdir -p "$s/src/components" "$s/src/data" "$s/scripts/topology/prompts"
  echo "prompt arch" > "$s/scripts/topology/prompts/arch-diagram.md"
  echo "prompt rack" > "$s/scripts/topology/prompts/rack-diagram.md"
  { echo '<svg>'; for i in $(seq 1 12); do echo "  <g data-node=\"n$i\"></g>"; done; echo '</svg>'; } \
    > "$s/src/components/LiveArchDiagram.astro"
  echo '<svg>{fleet.devices.map(d => d)}</svg>' > "$s/src/components/RackDiagram.astro"
  echo '{"devices":[{"name":"x"}]}' > "$s/src/data/fleet.json"
  echo '{}' > "$s/src/data/architecture.json"
  cat > "$s/scripts/topology/join-topology.py" <<'PY'
import sys, json, pathlib
# regenerates architecture.json — the unstaged byproduct that made every push
# race look like a content conflict before rebase.autoStash
pathlib.Path(sys.argv[2]).write_text(json.dumps({"generated": "now", "nodes": []}) + "\n")
print("join-topology: fixture ->", sys.argv[2])
PY
  cat > "$s/scripts/topology/scan-public.py" <<'PY'
import sys
print(f"scan-public: {len(sys.argv)-1} file(s) clean")
sys.exit(0)
PY
  # The structural delta. $DELTA_MODE=skip-D says the racks' inputs did not
  # move; anything else reports one fixture change per component, so the
  # existing scenarios keep both sessions running as before.
  cat > "$s/scripts/topology/diagram-delta.py" <<'PY'
import json, os, sys
a = sys.argv
comp, out = a[a.index("--component") + 1], a[a.index("--out") + 1]
skip = f"skip-{comp}" in os.environ.get("DELTA_MODE", "").split(",")
json.dump({"component": comp, "base": "fixture", "empty": skip, "skip": skip,
           "changes": [] if skip else [f"fixture change for {comp}"]}, open(out, "w"))
PY
  # The lint. $LINT_MODE=fail-B|fail-D refuses that component with a rule id,
  # the way the real one reports.
  cat > "$s/scripts/check-diagram-lint.mjs" <<'JS'
const c = process.argv[2];
if (process.env.LINT_MODE === `fail-${c}`) {
  console.error(`check-diagram-lint ${c}: refused\n  - G2 fixture refusal`);
  process.exit(1);
}
console.log(`check-diagram-lint ${c}: ok`);
JS
  # Bob's search index: tracked, rebuilt by the build a session may run, and
  # committed by the driver. $VECT_MODE=down makes the rebuild fail (embedder
  # unreachable), =empty makes it produce a file with no chunks.
  mkdir -p "$s/public"
  echo '{"model":"bge-m3","dim":4,"generated":"seed","chunks":[{"h":"a","v":[0,0,0,1]}]}' \
    > "$s/public/bob-vectors.json"
  cat > "$s/scripts/build-bob-vectors.mjs" <<'JS'
import fs from "node:fs";
const OUT = "public/bob-vectors.json";
if (process.env.VECT_MODE === "down") {
  console.error("bge-m3 unreachable"); process.exit(1);
}
const d = process.env.VECT_MODE === "empty"
  ? { model: "bge-m3", dim: 4, generated: "rebuilt", chunks: [] }
  : { model: "bge-m3", dim: 4, generated: "rebuilt",
      chunks: [{ h: "a", v: [0, 0, 0, 1] }, { h: "b", v: [1, 0, 0, 0] }] };
fs.writeFileSync(OUT, JSON.stringify(d) + "\n");
console.log(`écrit ${OUT} — ${d.chunks.length} tronçons, 4 dimensions, 0.00 Mo`);
JS
  echo "node_modules/" > "$s/.gitignore"
  gitq "$s" add -A; gitq "$s" commit -qm seed; gitq "$s" push -q origin HEAD:dev
  # the driver reads the published seed here to decide if the seed ever ran
  git clone -q --branch dev "$H/remotes/labodeludo.dev.git" "$H/git/ludorl82/labodeludo.dev" 2>/dev/null

  # rewrite the driver's hardcoded GitHub URLs to our bare repos
  git config --global --replace-all url."$H/remotes/".insteadOf "https://github.com/ludorl82/"
  git config --global --add url."$H/remotes/".insteadOf "git@github.com:ludorl82/"
  git config --global init.defaultBranch cp-1
  git config --global user.email t@t
  git config --global user.name t

  # A real listener, so we can read the status= the driver actually pushed.
  # (file:// cannot work here — the driver GETs the URL, it does not write it.)
  KUMA_LOG="$H/kuma-requests.log"
  # banner (port) goes to stdout, request lines to stderr — capture both
  python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$H" >"$KUMA_LOG" 2>&1 &
  KUMA_PID=$!
  local port=""
  for _ in $(seq 1 50); do
    port=$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$KUMA_LOG" 2>/dev/null | head -1)
    [ -n "$port" ] && break
    sleep 0.1
  done
  [ -n "$port" ] || { echo "FATAL: no Kuma stub port"; exit 1; }
  echo "http://127.0.0.1:$port/push" > "$H/.config/kuma-diagram-sync-push"
}

# Stub `claude`. $CLAUDE_MODE decides what the "sessions" do.
install_stubs() {
  local H="$HOME"
  cat > "$H/.local/bin/claude" <<'STUB'
#!/usr/bin/env bash
# Which session is this? The driver passes the prompt as one argument.
mode="${CLAUDE_MODE:-normal}"
prompt="$*"
case "$prompt" in
  *"prompt current-state-sync.md"*) sess=A ;;
  *"prompt physical-layout-sync.md"*) sess=C ;;
  *"prompt fleet-seed.md"*)           sess=SEED ;;
  *"prompt arch"*)                    sess=B ;;
  *"prompt rack"*)                    sess=D ;;
  *)                                  sess=? ;;
esac
echo "[stub claude: session $sess, mode $mode]"
# every prompt a session received, so a scenario can assert what it was told
printf '=== %s\n%s\n' "$sess" "$prompt" >> "$HOME/claude-prompts.log"
[ "$mode" = "fail-$sess" ] && exit 1
[ "$mode" = "slow-$sess" ] && sleep 4
case "$sess" in
  # RELATIVE paths, like the real prompts say since 2026-09-16: A and C run in a
  # private view whose labo is a worktree, and an absolute $GIT/labo
  # would write the shared checkout the driver no longer commits from.
  A) echo "reconciled" >> labo/current-state.md
     [ "$mode" = "stray" ] && echo "oops" >> labo/physical-layout.md
     # the one way a session could still reach the shared checkout
     [ "$mode" = "escape" ] && echo "meddled" >> "$GIT/labo/current-state.md" ;;
  C) echo "reconciled" >> labo/physical-layout.md ;;
  # SEED is no longer an LLM session at all — emit-fleet.py replaced it on
  # 2026-08-19 and reads labo/fleet.json, which build_world now ships.
  # The branch stays so an unexpected seed session is still labelled rather
  # than falling through to `?`.
  SEED) : ;;
  B) f=site/src/components/LiveArchDiagram.astro
     [ -f "$f" ] || f=src/components/LiveArchDiagram.astro
     if [ "$mode" = "strip-interactivity" ]; then echo '<svg>bare</svg>' > "$f"
     else { echo '<svg>redrawn'; for i in $(seq 1 12); do echo "  <g data-node=\"n$i\"></g>"; done; echo '</svg>'; } > "$f"; fi ;;
  D) echo '<svg>racks redrawn {fleet.devices.map(d => d)}</svg>' > src/components/RackDiagram.astro
     # the 2026-08-08 case: a scratch file the sandbox would not let it delete
     [ "$mode" = "byproduct" ] && echo "// scratch" > .rack-layout-check.mjs
     # a genuinely alarming stray: a TRACKED file outside the deliverable set
     [ "$mode" = "tracked-stray" ] && echo "meddled" >> .gitignore
     # what `npm run build` does to the tracked search index inside a session
     if [ "$mode" = "vectors" ]; then
       for f in public/bob-vectors.json site/public/bob-vectors.json; do
         [ -f "$f" ] && echo '{"model":"bge-m3","dim":4,"generated":"by the session","chunks":[]}' > "$f"
       done
     fi ;;
esac
exit 0
STUB
  chmod +x "$H/.local/bin/claude"

  # Stub `qwen` — the default author since 2026-09-13. It hands the prompt to
  # the claude stub above, so every scenario exercises the same fake sessions
  # whichever backend the driver picks; only the harness-specific parts are
  # its own: a `-o json` result on stdout, a usage-ledger line (what the
  # driver prices the night from), and $QWEN_MODE=turns to end with exit 53
  # the way Qwen Code does at --max-session-turns. With --openai-logging-dir it
# writes one request log per call, the shape Qwen Code 0.23 writes; the
# ordinary one quotes the filter's code in its REQUEST text, as a session
# reading this driver would, so keeping it would mean the error field was not
# what got judged. $QWEN_MODE=refuse ends every call the way the content
# filter did on 2026-09-16 (exit 0, marker in the transcript, error in the
# log); refuse-once does that to the first call only. reads-marker is the
# 2026-10-02 false alarm: a clean session whose transcript quotes the marker
# inside a tool result, because the file it read names the filter's code.
  cat > "$H/.local/bin/qwen" <<'STUB'
#!/usr/bin/env bash
prompt=""; logdir=""
base=""; model=""
while [ $# -gt 0 ]; do case "$1" in -p) prompt="$2"; shift;; --openai-logging-dir) logdir="$2"; shift;; --max-session-turns) turns="$2"; shift;; --openai-base-url) base="$2"; shift;; -m) model="$2"; shift;; esac; shift; done
# which endpoint and model each session was sent to, and with which key
printf '%s %s %s %s\n' "$(sed -n 's/.*prompt \([a-z-]*\).*/\1/p' <<<"$prompt" | head -1)" "$base" "$model" "$OPENAI_API_KEY" >> "$REAL_HOME/qwen-calls.log"
mkdir -p "$HOME/.qwen"
echo "${turns:-}" >> "$HOME/.qwen/turns-asked"
# what the session sees in its view: the names in its working directory, and a
# marker that exists in nixos-iac on origin only (see qwen-view-origin)
{ echo "== $(basename "$PWD")"; ls -1; [ -f nixos-iac/ORIGIN_ONLY ] && echo "saw-ORIGIN_ONLY"; true; } >> "$HOME/.qwen/view-seen"
echo '{"models":{"qwen3.8-flash":{"requests":3,"inputTokens":600000,"outputTokens":9000,"cachedTokens":540000}}}' >> "$HOME/.qwen/usage_record.jsonl"
[ "${QWEN_MODE:-}" = turns ] && { echo '[{"type":"result","result":"Reached max turns"}]'; exit 53; }
if [ -n "$logdir" ]; then
  mkdir -p "$logdir"
  echo '{"request":{"messages":[{"role":"tool","content":"grep DataInspectionFailed"}]},"response":{},"error":null}' > "$logdir/openai-1-ok.json"
fi
refuse=""
case "${QWEN_MODE:-}" in
  refuse) refuse=1;;
  refuse-once) [ -e "$REAL_HOME/.refused-once" ] || { refuse=1; touch "$REAL_HOME/.refused-once"; };;
esac
if [ -n "$refuse" ]; then
  [ -n "$logdir" ] && echo '{"request":{"messages":[]},"response":null,"error":{"message":"400 <400> InternalError.Algo.DataInspectionFailed: Input text data may contain inappropriate content."}}' > "$logdir/openai-2-refused.json"
  echo '[{"type":"result","result":"[API Error: 400 <400> InternalError.Algo.DataInspectionFailed: Input text data may contain inappropriate content.]"}]'
  exit 0
fi
HOME="$REAL_HOME" "$REAL_HOME/.local/bin/claude" -p "$prompt" >&2; rc=$?
if [ "${QWEN_MODE:-}" = reads-marker ]; then
  echo '[{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"FILTERED = \"DataInspectionFailed\"\n400 InternalError.Algo.DataInspectionFailed\n[API Error"}]}},{"type":"result","result":"[stub qwen] rien à signaler"}]'
  exit $rc
fi
echo '[{"type":"result","result":"[stub qwen] rien à signaler"}]'
exit $rc
STUB
  chmod +x "$H/.local/bin/qwen"
  # No KeePass from the fake world: the driver's key lookup goes through ssh,
  # and the no-key scenario must see that fail rather than fetch a real key
  # (it did, once — the test quietly used production credentials).
  printf '#!/usr/bin/env bash\necho "stub ssh: no remote in the test world" >&2; exit 255\n' > "$H/.local/bin/ssh"
  chmod +x "$H/.local/bin/ssh"

  cat > "$H/.local/bin/npm" <<'STUB'
#!/usr/bin/env bash
[ "${NPM_MODE:-ok}" = "fail" ] && { echo "npm: build failed"; exit 1; }
echo "[stub npm $*]"; exit 0
STUB
  chmod +x "$H/.local/bin/npm"

  # the driver resets PATH to $HOME/.local/bin first, then system dirs; real
  # git/python3/curl still resolve there. Symlink anything unusual if needed.
  for t in git python3 curl mktemp date comm awk grep sed tr head; do
    command -v "$t" >/dev/null || echo "WARNING: $t missing"
  done
}

# A green drift gate served from a file:// URL the gate's urllib can read.
write_gate() { # write_gate <green|red>
  local now; now=$(date -u +"%Y-%m-%d %H:%M:%S")
  local status=1; [ "$1" = red ] && status=0
  printf '{"heartbeatList":{"1":[{"status":%s,"time":"%s"}]}}' "$status" "$now" \
    > "$HOME/gate.json"
  export KUMA_STATUS="file://$HOME/gate.json"
}

# run_driver <label> [env assignments...] — captures output to $OUT
run_driver() {
  OUT="$ROOT/out.$1"; shift
  # The driver hands the qwen stub a private HOME ($HOME/.config/qwen-pipeline);
  # REAL_HOME is how the stub finds the claude stub again from in there. A fake
  # key keeps the driver off KeePass.
  ( export GIT="$HOME/git/ludorl82" REAL_HOME="$HOME" QWEN_API_KEY="stub-key" \
           FLEET_OUT_FILE="$HOME/.cache/nightly-diagram-sync/fleet.json" \
           FLEET_SCRATCH_DIR="$HOME/git/ludorl82/.diagram-scratch"
    mkdir -p "$(dirname "$FLEET_OUT_FILE")"
    # the lease on bob, stubbed: every call is logged, none reaches bob
    printf '#!/usr/bin/env bash\necho "$*" >> "%s/bail.log"\n' "$HOME" > "$HOME/bail-stub"
    chmod +x "$HOME/bail-stub"; export LEASE_BOB_CMD="$HOME/bail-stub"
    # every call is its own night (nights/<night>.json would otherwise resume
    # the earlier run of the same day); a test that wants a rerun passes NIGHT_ID
    export NIGHT_ID="run-${OUT##*/out.}"
    env "$@" bash "$DRIVER" ) > "$OUT" 2>&1
  RC=$?
  printf '  (exit %s)\n' "$RC"
}

# fresh <name> — a brand-new world, stubs installed, gate green
fresh() {
  [ -n "${KUMA_PID:-}" ] && kill "$KUMA_PID" 2>/dev/null; KUMA_PID=""
  local H="$ROOT/home-$1"; rm -rf "$H"
  build_world "$H" >"$ROOT/build.$1.log" 2>&1 || { echo "world build FAILED, see $ROOT/build.$1.log"; exit 1; }
  install_stubs
  write_gate green
}

want() { [ -z "$only" ] || [ "$only" = "$1" ]; }

# --------------------------------------------------------------------------
# Scenarios
# --------------------------------------------------------------------------
if want happy; then
  say "happy path: everything moved, everything lands"
  fresh happy
  run_driver happy
  check "session A committed"            'A: current-state\.md reconciled'
  check "C says it is retired"           'C: retired \(its document is a section'
  check "seed passed both gates"         'seed: fleet\.json passed both gates'
  check "B redrew"                       'B: architecture redrawn'
  check "D redrew"                       'D: racks redrawn'
  check "B/D pushed"                     'B/D: pushed'
  check "B's change is notified, under its letter" "skipping notify: B — Dessin de l'architecture du site$"
  check "D's change is notified, under its letter" 'skipping notify: D — Dessin des baies du site$'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  kuma_was up   && ok "Kuma pushed UP"   || bad "Kuma pushed UP"
  # the real assertions: did the work actually reach the remotes?
  git -C "$HOME/remotes/labo.git" log --oneline -1 2>/dev/null | grep -q reconcile \
    && ok "labo remote advanced" || bad "labo remote advanced"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:src/components/LiveArchDiagram.astro 2>/dev/null \
    | grep -q redrawn && ok "site remote has the redraw" || bad "site remote has the redraw"
  # the delta reached the sessions, each its own
  grep -A20 '^=== B$' "$HOME/claude-prompts.log" | grep -q 'fixture change for B' \
    && ok "B was told what moved" || bad "B was told what moved"
  grep -A20 '^=== D$' "$HOME/claude-prompts.log" | grep -q 'fixture change for D' \
    && ok "D was told what moved" || bad "D was told what moved"
  # the same fleet the next night: its stamp does not move, so no commit for a stamp alone.
  # The step itself, lifted from the driver (a whole second night skips before it).
  sed -n "/<<'PYSEED'$/,/^PYSEED$/p" "$DRIVER" | sed '1d;$d' > "$ROOT/seedstamp.py"
  echo '{"devices": [{"name": "x"}]}' > "$ROOT/seed-out.json"; rm -f "$ROOT/seed-pub.json"
  python3 "$ROOT/seedstamp.py" "$ROOT/seed-out.json" "$ROOT/seed-pub.json" 2026-12-08T10:00:00Z
  python3 "$ROOT/seedstamp.py" "$ROOT/seed-out.json" "$ROOT/seed-pub.json" 2026-12-09T10:00:00Z
  grep -q '"generated": "2026-12-08T10:00:00Z"' "$ROOT/seed-pub.json" \
    && ok "an unchanged fleet keeps its stamp" || bad "an unchanged fleet keeps its stamp"
  echo '{"devices": [{"name": "y"}]}' > "$ROOT/seed-out.json"
  python3 "$ROOT/seedstamp.py" "$ROOT/seed-out.json" "$ROOT/seed-pub.json" 2026-12-10T10:00:00Z
  grep -q '"generated": "2026-12-10T10:00:00Z"' "$ROOT/seed-pub.json" \
    && ok "a changed fleet gets a new stamp" || bad "a changed fleet gets a new stamp"
fi

if want lint; then
  say "the lint refuses B: nothing lands, the work is kept, the night is red"
  fresh lint
  run_driver lint LINT_MODE=fail-B
  check "refusal reported with its rule"  'B: REFUSED by check-diagram-lint \(G2\)'
  check "deliverables were rescued"       'deliverables saved to .*lint-B-'
  nocheck "nothing pushed"                'B/D: pushed'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:src/components/LiveArchDiagram.astro 2>/dev/null \
    | grep -q redrawn && bad "the refused redraw must NOT be on the remote" \
    || ok "the refused redraw never reached the remote"
fi

if want lint-missing; then
  say "the site has no lint: fail closed, not open"
  fresh lintmissing
  git -C "$ROOT/mk-site" rm -q scripts/check-diagram-lint.mjs
  git -C "$ROOT/mk-site" -c user.email=t@t -c user.name=t commit -qm "no lint"
  git -C "$ROOT/mk-site" push -q origin HEAD:dev
  run_driver lintmissing
  check "refused for the missing checker" 'REFUSED by check-diagram-lint'
  nocheck "nothing pushed"                'B/D: pushed'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
fi

if want rack-skip; then
  say "the racks' inputs did not move: no D session, B still runs"
  fresh rackskip
  run_driver rackskip DELTA_MODE=skip-D
  check "D skipped, and said why"   'D: fleet unchanged since the last rack drawing — no session'
  check "B still redrew"            'B: architecture redrawn'
  check "and it landed"             'B/D: pushed'
  nocheck "no misleading D verdict" 'D: racks (redrawn|already matched)'
  grep -q '^=== D$' "$HOME/claude-prompts.log" 2>/dev/null \
    && bad "no D session was started" || ok "no D session was started"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  kuma_was up && ok "Kuma pushed UP" || bad "Kuma pushed UP"
fi

# B's inputs all still: the committed topology equals tonight's join (its
# stamp and snapshot SHAs aside), both deltas empty, the prompt unchanged.
# $1 = age in days of B's last real session (empty: no record at all)
b_still_world() {
  local t st="$HOME/.local/state/nightly-diagram-sync"
  t=$(mktemp -d); git clone -q --branch dev "$HOME/remotes/labodeludo.dev.git" "$t/s" 2>/dev/null
  echo '{"generated": "yesterday", "sources": {"k3s-iac-public": "old"}, "nodes": []}' \
    > "$t/s/src/data/architecture.json"
  git -C "$t/s" commit -qam "topology as Bob's morning job left it"; git -C "$t/s" push -q origin dev
  rm -rf "$t"
  mkdir -p "$st"
  [ -n "$1" ] && printf 'at %s\nprompt %s\n' "$(( $(date +%s) - $1 * 86400 ))" \
    "$(printf 'prompt arch\n' | sha256sum | cut -c1-16)" > "$st/seen-B"
  return 0
}

if want b-skip; then
  say "nothing B draws from moved, its last session is a day old: no B session"
  fresh bskip
  b_still_world 1
  run_driver bskip DELTA_MODE=skip-B,skip-D
  check "B skipped, and said why"   'B: topology unchanged since its last session — no session'
  check "D skipped too"             'D: fleet unchanged since the last rack drawing — no session'
  nocheck "no misleading B verdict" 'B: architecture (redrawn|already matched)'
  grep -q '^=== B$' "$HOME/claude-prompts.log" 2>/dev/null \
    && bad "no B session was started" || ok "no B session was started"
  check "the seed still landed"     'seed: fleet\.json passed both gates'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"

  say "same stillness, but B's last session is 8 days old: the net makes it run"
  fresh bstale
  b_still_world 8
  run_driver bstale DELTA_MODE=skip-B,skip-D
  check "B runs, and the log says why" 'B runs: last session over 7d ago'
  check "B's verdict is reported"      'B: architecture redrawn'
  at=$(awk '$1=="at"{print $2}' "$HOME/.local/state/nightly-diagram-sync/seen-B" 2>/dev/null)
  [ -n "$at" ] && [ $(( $(date +%s) - at )) -lt 3600 ] \
    && ok "a good session renews the record" || bad "a good session renews the record (at=$at)"

  say "same stillness, no record of B at all: B runs"
  fresh bnorec
  b_still_world ""
  run_driver bnorec DELTA_MODE=skip-B,skip-D
  check "B runs without a record"   'B runs: no record of a last session'

  say "still, but B's prompt changed since its last session: B runs"
  fresh bprompt
  b_still_world 1
  sed -i 's/^prompt [0-9a-f]*/prompt 0000000000000000/' "$HOME/.local/state/nightly-diagram-sync/seen-B"
  run_driver bprompt DELTA_MODE=skip-B,skip-D
  check "a new prompt is a reason"  'B runs: prompt changed'

  say "the topology moved: B runs even with a fresh record"
  fresh bmoved
  b_still_world 1
  run_driver bmoved DELTA_MODE=skip-D
  check "a structural delta is a reason" 'B runs: structural delta not empty'

  say "B's session fails: the record is not renewed"
  fresh bfail
  b_still_world 9
  before=$(cat "$HOME/.local/state/nightly-diagram-sync/seen-B")
  run_driver bfail DELTA_MODE=skip-B,skip-D CLAUDE_MODE=fail-B
  [ "$(cat "$HOME/.local/state/nightly-diagram-sync/seen-B")" = "$before" ] \
    && ok "a failed B leaves its record alone" || bad "a failed B leaves its record alone"
  [ "$RC" != 0 ] && ok "the run is not green" || bad "the run is not green (got $RC)"
fi

if want lettres; then
  say "one alert per letter: B fails, only B's monitor and B's ntfy say so"
  fresh lettres
  b_still_world 9
  port=$(sed -n 's#.*127.0.0.1:\([0-9]*\)/push#\1#p' "$HOME/.config/kuma-diagram-sync-push")
  for l in b c d; do echo "http://127.0.0.1:$port/push-$l" > "$HOME/.config/kuma-nuit-$l-push"; done
  run_driver lettres DELTA_MODE=skip-B,skip-D CLAUDE_MODE=fail-B
  grep -q "GET /push-b?status=down" "$KUMA_LOG" && ok "B's monitor heard DOWN" || bad "B's monitor heard DOWN"
  grep -q "GET /push?status=up" "$KUMA_LOG" && ok "A's monitor (#57) stayed UP" || bad "A's monitor (#57) stayed UP"
  grep -q "GET /push-c?status=up" "$KUMA_LOG" && ok "C's monitor stayed UP" || bad "C's monitor stayed UP"
  grep -q "GET /push?status=down" "$KUMA_LOG" && bad "B's failure must not reach A's monitor" || ok "B's failure did not reach A's monitor"
  check "B's ntfy names B"       "skipping notify: B — Dessin de l'architecture du site : ÉCHEC"
  nocheck "A did not ring a failure" 'skipping notify: A — .*ÉCHEC'
  [ "$RC" != 0 ] && ok "the run is not green" || bad "the run is not green (got $RC)"
fi

# --------------------------------------------------------------------------
# Each letter on its own (2026-12-12): --letters / NIGHT_LETTERS
# --------------------------------------------------------------------------
# lettre_monitors — B, C and D get their own push path on the stub Kuma
lettre_monitors() {
  local port; port=$(sed -n 's#.*127.0.0.1:\([0-9]*\)/push#\1#p' "$HOME/.config/kuma-diagram-sync-push")
  for l in b c d; do echo "http://127.0.0.1:$port/push-$l" > "$HOME/.config/kuma-nuit-$l-push"; done
}
pousse() { grep -q "GET /push$1?status=" "$KUMA_LOG"; }   # pousse "" | -b | -c | -d

if want lettre-a; then
  say "--letters A: A alone, nothing of C, B or D, and only A's monitor"
  fresh lettrea; lettre_monitors
  site_avant=$(git -C "$HOME/remotes/labodeludo.dev.git" rev-parse dev)
  run_driver lettrea NIGHT_LETTERS=A
  check "A committed"                    'A: current-state\.md reconciled'
  nocheck "no C"                          '(^|; )C: '
  nocheck "no seed"                       '(^|; )seed: '
  nocheck "no B"                          '(^|; )B: '
  nocheck "no D"                          '(^|; )D: '
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  [ "$(git -C "$HOME/remotes/labodeludo.dev.git" rev-parse dev)" = "$site_avant" ] \
    && ok "the site was not touched" || bad "the site was not touched"
  pousse "" && ok "A's monitor (#57) heard it" || bad "A's monitor (#57) heard it"
  pousse -b || pousse -c || pousse -d && bad "another letter's monitor was pushed" || ok "no other letter's monitor was pushed"
  check "its log names its letters"       'docs-and-drawings\[A\]:'
  [ -s "$HOME/.local/state/nightly-diagram-sync/last-heads-A" ] \
    && ok "it keeps its own record of what moved" || bad "it keeps its own record of what moved"
fi

if want lettre-b; then
  say "--letters B: the drawing alone — no session D, no seed, no rack"
  fresh lettreb; lettre_monitors
  run_driver lettreb NIGHT_LETTERS=B
  check "B redrew"                        'B: architecture redrawn'
  check "B's own commit, under its letter" 'B: pushed'
  nocheck "no D session"                  '(^|; )D: '
  nocheck "no seed"                       '(^|; )seed: '
  nocheck "no A"                          '(^|; )A: '
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  grep -q '^=== D$' "$HOME/claude-prompts.log" 2>/dev/null && bad "D's session ran" || ok "D's session did not run"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:src/components/RackDiagram.astro 2>/dev/null \
    | grep -q redrawn && bad "the racks changed" || ok "the racks did not change"
  pousse -b && ok "B's monitor heard it" || bad "B's monitor heard it"
  pousse -d && bad "D's monitor was pushed" || ok "D's monitor was left alone"
fi

if want lettre-d; then
  say "--letters D: the seed and the racks alone — no session B"
  fresh lettred; lettre_monitors
  run_driver lettred NIGHT_LETTERS=D
  check "seed passed both gates"          'seed: fleet\.json passed both gates'
  check "D redrew"                        'D: racks redrawn'
  check "D's own commit, under its letter" 'D: pushed'
  nocheck "no B"                          '(^|; )B: '
  nocheck "no index (B's)"                '(^|; )index: '
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  grep -q '^=== B$' "$HOME/claude-prompts.log" 2>/dev/null && bad "B's session ran" || ok "B's session did not run"
  pousse -d && ok "D's monitor heard it" || bad "D's monitor heard it"
  pousse -b && bad "B's monitor was pushed" || ok "B's monitor was left alone"
fi

if want lettre-tour; then
  say "two letters at once: the second waits its turn on bob, then runs"
  fresh lettretour
  st="$HOME/.local/state/nightly-diagram-sync"; mkdir -p "$st"
  ( flock 9; sleep 4 ) 9> "$st/turn.lock" &
  holder=$!; sleep 0.5
  run_driver lettretour NIGHT_LETTERS=C NIGHT_TURN_WAIT_MIN=1
  wait "$holder" 2>/dev/null
  check "it says it waits"                'another letter is running .* waiting for its end'
  check "then takes its turn"             'my turn'
  check "and does its letter"             'C: retired'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
fi

if want lettre-meme; then
  say "the same letter twice is refused at once; another letter is not"
  fresh lettrememe
  st="$HOME/.local/state/nightly-diagram-sync"; mkdir -p "$st"
  ( flock 9; sleep 30 ) 9> "$st/run-B.lock" &
  holder=$!; sleep 0.5
  run_driver lettrememe1 NIGHT_LETTERS=B
  check "B twice: refused, and why"       'another run is still in flight for B'
  [ "$RC" = 0 ] && ok "exit 0 — not a failure" || bad "exit 0 — not a failure (got $RC)"
  run_driver lettrememe2 NIGHT_LETTERS=A
  check "A is not held up by B's lock"    'A: current-state\.md reconciled'
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
fi

if want lettre-invalide; then
  say "--letters with a letter that is not A-D: refused before anything"
  fresh lettreinv
  run_driver lettreinv NIGHT_LETTERS=A,E
  check "it names the bad value"          'letters takes A, B, C and/or D'
  [ "$RC" = 2 ] && ok "exit 2" || bad "exit 2 (got $RC)"
  [ -e "$HOME/.local/state/nightly-diagram-sync/in-flight-A" ] && bad "it started" || ok "nothing started"
fi

if want seed-origin; then
  say "the shared site checkout is stale: the seed is compared at origin/dev"
  fresh seedorigin
  run_driver seedorigin1
  check "night 1 published the seed" 'B/D: pushed'
  # the checkout nobody pulls, as on the console since 10-16
  echo '{"devices":[{"name":"stale"}]}' > "$HOME/git/ludorl82/labodeludo.dev/src/data/fleet.json"
  # night 2: a private repo moved, no public snapshot did
  t=$(mktemp -d); git clone -q "$HOME/remotes/nixos-iac.git" "$t/r" 2>/dev/null
  echo more >> "$t/r/README.md"; git -C "$t/r" commit -qam more; git -C "$t/r" push -q origin HEAD:cp-1; rm -rf "$t"
  run_driver seedorigin2
  nocheck "the stale checkout does not count" 'fleet seed differs from the published copy'
  check "so B rests"                         'B: skipped \(no public change\)'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"

  say "the site cannot be reached: the seed counts as changed, B runs"
  fresh seedgone
  run_driver seedgone1 >/dev/null
  t=$(mktemp -d); git clone -q "$HOME/remotes/nixos-iac.git" "$t/r" 2>/dev/null
  echo more >> "$t/r/README.md"; git -C "$t/r" commit -qam more; git -C "$t/r" push -q origin HEAD:cp-1; rm -rf "$t"
  mv "$HOME/remotes/labodeludo.dev.git" "$HOME/remotes/site-away.git"
  run_driver seedgone2
  mv "$HOME/remotes/site-away.git" "$HOME/remotes/labodeludo.dev.git"
  check "the miss is logged"         'published seed: could not read fleet\.json at origin/dev'
  check "and treated as changed"     'fleet seed differs from the published copy'
fi

if want author-claude; then
  say "DIAGRAM_AUTHOR=claude: the Claude Code path still works end to end"
  fresh authorclaude
  run_driver authorclaude DIAGRAM_AUTHOR=claude
  check "B redrew"                   'B: architecture redrawn'
  nocheck "no cost line for claude"  'cost: .* USD'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  git -C "$HOME/remotes/labo.git" log -1 --format=%B 2>/dev/null | grep -q 'Co-Authored-By: Claude Opus 5' \
    && ok "commit trailer names Claude" || bad "commit trailer names Claude"
fi

if want qwen-cost; then
  say "qwen author: the night is priced from the ledger, commits name the model"
  fresh qwencost
  run_driver qwencost
  check "cost line in the summary"   'cost: [0-9.]+ USD on qwen3.8-flash'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  git -C "$HOME/remotes/labodeludo.dev.git" log -1 --format=%B dev 2>/dev/null | grep -q 'qwen3.8-flash via Qwen Code' \
    && ok "site commit trailer names the model" || bad "site commit trailer names the model"
  [ -f "$HOME/.config/qwen-pipeline/.qwen/settings.json" ] && ok "pipeline got its own Qwen Code HOME" || bad "pipeline got its own Qwen Code HOME"
fi

if want qwen-turns; then
  say "qwen author hits its turn ceiling: labelled, red, nothing pushed"
  fresh qwenturns
  run_driver qwenturns QWEN_MODE=turns
  check "ceiling reported"          'hit the turn ceiling'
  check "session failure labelled"  'A: qwen session failed \(exit 53\)'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
fi

if want qwen-catch-up; then
  say "A's last full pass is 20 days old: twice the turns, twice the wall clock"
  fresh catchup
  st="$HOME/.local/state/nightly-diagram-sync"
  mkdir -p "$st"
  printf 'full %s\n' "$(( $(date +%s) - 20 * 86400 ))" > "$st/seen-A"
  run_driver catchup
  check "the catch-up is announced"   'A: catching up 20d — ceiling raised to 320 turns, 240m'
  head -1 "$HOME/.config/qwen-pipeline/.qwen/turns-asked" 2>/dev/null | grep -qx 320 \
    && ok "A's session is given 320 turns" || bad "A's session is given 320 turns (got $(head -1 "$HOME/.config/qwen-pipeline/.qwen/turns-asked" 2>/dev/null))"
  grep -q 'C: catching up' "$OUT" && bad "C has no old base, keeps its ceiling" || ok "C has no old base, keeps its ceiling"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
fi

if want qwen-catch-up-recent; then
  say "a full pass 8 days after the last one gets the doubled ceiling too"
  # 2026-11-17/18/19: the weekly full pass did not fit in 160 turns and came back
  # at 160 every night until it turned 14 days old.
  fresh catchuprecent
  st="$HOME/.local/state/nightly-diagram-sync"
  mkdir -p "$st"
  printf 'full %s\n' "$(( $(date +%s) - 8 * 86400 ))" > "$st/seen-A"
  run_driver catchuprecent
  check "the full pass is given the ceiling" 'A: catching up 8d — ceiling raised to 320 turns, 240m'
  head -1 "$HOME/.config/qwen-pipeline/.qwen/turns-asked" 2>/dev/null | grep -qx 320 \
    && ok "A's session is given 320 turns" || bad "A's session is given 320 turns (got $(head -1 "$HOME/.config/qwen-pipeline/.qwen/turns-asked" 2>/dev/null))"
fi

if want qwen-delta-night; then
  say "an ordinary night (a delta, last full pass just now) keeps the normal ceiling"
  fresh deltanight
  run_driver deltanight1 >/dev/null          # the first-ever pass banks the base
  g="$HOME/git/ludorl82/nixos-iac"
  echo "a bump" >> "$g/README.md"
  git -C "$g" -c user.email=t@t -c user.name=t commit -qam "a bump"
  git -C "$g" push -q origin HEAD:cp-1
  rm -f "$HOME/.config/qwen-pipeline/.qwen/turns-asked"
  run_driver deltanight2
  check "the second pass is a delta, not a full one" 'A: (already matched the repos|current-state.md reconciled).*delta'
  nocheck "a delta night is not a catch-up" 'catching up'
  head -1 "$HOME/.config/qwen-pipeline/.qwen/turns-asked" 2>/dev/null | grep -qx 160 \
    && ok "A keeps 160 turns" || bad "A keeps 160 turns (got $(head -1 "$HOME/.config/qwen-pipeline/.qwen/turns-asked" 2>/dev/null))"
fi

if want qwen-view-origin; then
  say "the sessions read origin's files, not the shared checkout's, and nobody's unmerged worktree"
  # 2026-11-20: A read pfsense-iac 13 commits behind and k3s-iac 39 behind (the
  # view was a symlink to whatever a person last pulled) and "corrected" robin and
  # aria out of current-state.md because the stale copy had never heard of them.
  fresh viewo
  g="$HOME/git/ludorl82"
  o="$ROOT/viewo-other"; rm -rf "$o"
  git clone -q "$HOME/remotes/nixos-iac.git" "$o"
  echo "only on origin" > "$o/ORIGIN_ONLY"
  git -C "$o" add ORIGIN_ONLY
  git -C "$o" -c user.email=t@t -c user.name=t commit -qm "origin only"
  git -C "$o" push -q origin HEAD:cp-1
  # somebody's unmerged worktree beside the repo: a .git FILE, not a directory
  git -C "$g/nixos-iac" worktree add -q "$g/nixos-iac-feature" -b feature
  head_before=$(git -C "$g/nixos-iac" rev-parse HEAD)
  rm -f "$HOME/.config/qwen-pipeline/.qwen/view-seen"
  run_driver viewo
  seen="$HOME/.config/qwen-pipeline/.qwen/view-seen"
  grep -qx "saw-ORIGIN_ONLY" "$seen" 2>/dev/null \
    && ok "the session reads a file that exists on origin only" || bad "the session reads a file that exists on origin only"
  grep -qx "nixos-iac-feature" "$seen" 2>/dev/null \
    && bad "another session's worktree is not in the view" || ok "another session's worktree is not in the view"
  grep -qx "nixos-iac" "$seen" 2>/dev/null \
    && ok "nixos-iac is in the view" || bad "nixos-iac is in the view"
  [ "$(git -C "$g/nixos-iac" rev-parse HEAD)" = "$head_before" ] \
    && [ ! -e "$g/nixos-iac/ORIGIN_ONLY" ] \
    && ok "the shared checkout was not moved or pulled" || bad "the shared checkout was not moved or pulled"
  git -C "$g/nixos-iac" worktree list | grep -q "/views/" \
    && bad "the view's worktrees are gone after the run" || ok "the view's worktrees are gone after the run"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
fi

if want qwen-refuse-once; then
  say "the content filter refuses A once: saved, retried from a clean tree, lands"
  fresh refuseonce
  run_driver refuseonce QWEN_MODE=refuse-once
  st="$HOME/.local/state/nightly-diagram-sync"
  check "the refusal is detected"      'A: the API refused this session'
  check "one retry is announced"       'A: refused by the API — one more try'
  check "the retry lands and says so"  'A: current-state\.md reconciled \([0-9a-f]+, [a-z]+, after one API refusal\)'
  check "C untouched by A's refusal"   'C: retired'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  n=$(ls "$st/refused" 2>/dev/null | wc -l)
  [ "$n" = 1 ] && ok "exactly the refused request is kept" || bad "exactly the refused request is kept (got $n)"
  ls "$st/refused" 2>/dev/null | grep -q '^A-.*refused\.json$' \
    && ok "kept under the session's name" || bad "kept under the session's name"
  [ "$(stat -c %a "$st/refused")" = 700 ] && ok "refused/ is 0700" || bad "refused/ is 0700"
  [ -z "$(ls -A "$st/requests" 2>/dev/null)" ] \
    && ok "every other request log is deleted" || bad "every other request log is deleted"
fi

if want qwen-refuse-twice; then
  say "the content filter refuses A twice: red, base not banked"
  fresh refusetwice
  run_driver refusetwice QWEN_MODE=refuse
  st="$HOME/.local/state/nightly-diagram-sync"
  check "one retry, not more"          'A: refused by the API — one more try'
  [ "$(grep -c 'A: refused by the API — one more try' "$OUT")" = 1 ] \
    && ok "exactly one retry" || bad "exactly one retry"
  check "A fails with the refusal code" 'A: qwen session failed \(exit 60\)'
  [ ! -s "$st/seen-A" ] && ok "A's base is not advanced" || bad "A's base is not advanced"
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  n=$(ls "$st/refused" 2>/dev/null | grep -c '^A-')
  [ "$n" = 2 ] && ok "both refused requests are kept" || bad "both refused requests are kept (got $n)"
fi

if want qwen-reads-marker; then
  say "a session READS a file naming the filter's code: not a refusal"
  fresh readsmarker
  run_driver readsmarker QWEN_MODE=reads-marker
  nocheck "no refusal claimed"      'refused by the API'
  nocheck "no session failed"       'session failed'
  check "A reconciles"              'A: current-state\.md reconciled'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
fi

if want no-key; then
  say "qwen author without a key: refuses before any session"
  fresh nokey
  OUT="$ROOT/out.nokey"
  ( export GIT="$HOME/git/ludorl82" REAL_HOME="$HOME" QWEN_API_KEY="" ; bash "$DRIVER" ) > "$OUT" 2>&1; RC=$?
  check "says what is missing" 'no Model Studio API key'
  [ "$RC" != 0 ] && ok "non-zero exit" || bad "non-zero exit"
  nocheck "no session started" 'stub claude: session'
fi

if want skip; then
  say "no input moved: the whole run is skipped"
  fresh skip
  run_driver skip1 >/dev/null
  run_driver skip2
  check "second run skips"  'no input changed since last run'
  nocheck "a quiet night sends nothing" 'skipping notify'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
fi

if want race; then
  say "push race on dev: rebase, retry, land (the 2026-08-08 failure)"
  fresh race
  # a competing commit lands on dev while the driver is mid-run: the stub
  # pushes it from inside session B, which is exactly when the real one hit
  cat > "$HOME/.local/bin/claude.race" <<'STUB'
#!/usr/bin/env bash
t=$(mktemp -d); git clone -q --branch dev "$HOME/remotes/labodeludo.dev.git" "$t/s" 2>/dev/null
echo "meanwhile" > "$t/s/src/content-new.md"
git -C "$t/s" add -A
git -C "$t/s" -c user.email=t@t -c user.name=t commit -qm "someone else pushed"
git -C "$t/s" push -q origin dev; rm -rf "$t"
STUB
  chmod +x "$HOME/.local/bin/claude.race"
  # wrap the stub so session B triggers the competing push first
  mv "$HOME/.local/bin/claude" "$HOME/.local/bin/claude.real"
  cat > "$HOME/.local/bin/claude" <<'STUB'
#!/usr/bin/env bash
case "$*" in *"prompt arch"*) "$HOME/.local/bin/claude.race" ;; esac
exec "$HOME/.local/bin/claude.real" "$@"
STUB
  chmod +x "$HOME/.local/bin/claude"
  run_driver race
  check "the race was detected and rebased" 'push race on origin/dev — rebased, retrying'
  check "and the push then landed"          'B/D: pushed'
  nocheck "no bogus conflict report"        'conflicts with the remote'
  nocheck "nothing was discarded"           'DISCARDED|FAILED to push'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:src/components/LiveArchDiagram.astro 2>/dev/null \
    | grep -q redrawn && ok "redraw survived the race" || bad "redraw survived the race"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:src/content-new.md >/dev/null 2>&1 \
    && ok "the other commit survived too" || bad "the other commit survived too"
fi

if want conflict; then
  say "genuine conflict: refuse, rescue the commit, report down"
  fresh conflict
  mv "$HOME/.local/bin/claude" "$HOME/.local/bin/claude.real"
  cat > "$HOME/.local/bin/claude" <<'STUB'
#!/usr/bin/env bash
# push a conflicting edit to the SAME file session B is about to redraw
case "$*" in *"prompt arch"*)
  t=$(mktemp -d); git clone -q --branch dev "$HOME/remotes/labodeludo.dev.git" "$t/s" 2>/dev/null
  echo '<svg>theirs</svg>' > "$t/s/src/components/LiveArchDiagram.astro"
  git -C "$t/s" add -A
  git -C "$t/s" -c user.email=t@t -c user.name=t commit -qm "conflicting redraw"
  git -C "$t/s" push -q origin dev; rm -rf "$t" ;;
esac
exec "$HOME/.local/bin/claude.real" "$@"
STUB
  chmod +x "$HOME/.local/bin/claude"
  run_driver conflict
  check "conflict detected, not resolved"  'conflicts with the remote — not resolving'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  check "the commit was rescued"           'FAILED to push — commit rescued'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  b=$(ls "$HOME/.local/state/nightly-diagram-sync/rescue/"*.bundle 2>/dev/null | head -1)
  if [ -n "$b" ]; then
    ok "rescue bundle exists"
    t="$ROOT/recover"; rm -rf "$t"
    git clone -q --branch dev "$HOME/remotes/labodeludo.dev.git" "$t" 2>/dev/null
    if git -C "$t" fetch -q "$b" 2>/dev/null && \
       git -C "$t" show FETCH_HEAD:src/components/LiveArchDiagram.astro 2>/dev/null | grep -q redrawn
    then ok "the lost redraw is recoverable from the bundle"
    else bad "the lost redraw is recoverable from the bundle"; fi
  else bad "rescue bundle exists"; fi
fi

if want session-fail; then
  say "a session fails: reported, and the night is red"
  fresh sessionfail
  run_driver sessfail CLAUDE_MODE=fail-A
  check "A reported as failed" 'A: (claude|qwen) session failed'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  check "C still reported"     'C: retired'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
fi

if want stray; then
  say "a session touches a file it shouldn't: nothing is committed"
  fresh stray
  run_driver stray CLAUDE_MODE=stray
  check "stray files refused"   'A: FAILED \(unexpected files'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  nocheck "nothing committed"   'A: current-state\.md reconciled'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
fi

if want interactivity; then
  say "B strips the click targets: the gate catches it"
  fresh interactivity
  run_driver interact CLAUDE_MODE=strip-interactivity
  check "interactivity contract enforced" 'B: FAILED interactivity contract'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:src/components/LiveArchDiagram.astro 2>/dev/null \
    | grep -q bare && bad "the stripped file must NOT be on the remote" \
    || ok "the stripped file never reached the remote"
fi

if want build-fail; then
  say "the build fails: nothing is pushed"
  fresh buildfail
  run_driver buildfail NPM_MODE=fail
  check "build failure reported" 'B/D: FAILED build'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  nocheck "nothing pushed"       'B/D: pushed'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
fi

if want gate-red; then
  say "drift gate red: the private sessions do not run"
  fresh gatered
  write_gate red
  run_driver gatered
  check "A skipped on the gate" 'A: skipped \(not-green'
  check "C, retired, says so"  'C: retired'
  nocheck "A did not commit"    'A: current-state\.md reconciled'
  # the test world has no ntfy token, so notify logs the title it would send
  check "A's skip is notified, titled as a skip" 'skipping notify: A — Réconciliation du réseau \(current-state\.md\) : sautée \(dérive\)'
  nocheck "no skip notice for a retired C"       'skipping notify: C —'
  nocheck "and not as an ordinary summary"      'skipping notify: A — Réconciliation du réseau \(current-state\.md\)$'
fi

if want vectors; then
  say "the search index: a session's copy is discarded, the driver's is committed"
  fresh vectors
  run_driver vectors CLAUDE_MODE=vectors
  nocheck "the guard did not fire on it" 'unexpected files'
  check "B still redrew"                 'B: architecture redrawn'
  check "D still redrew"                 'D: racks redrawn'
  check "the driver rebuilt the index"   'index: écrit public/bob-vectors\.json — 2 tronçons'
  check "and committed it"               'index: bob-vectors\.json refreshed'
  check "it all landed"                  'B/D: pushed'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  v=$(git -C "$HOME/remotes/labodeludo.dev.git" show dev:public/bob-vectors.json)
  case "$v" in *'"generated":"rebuilt"'*) ok "the remote has the driver's index";;
    *) bad "the remote has the driver's index (got ${v:0:60})";; esac
  case "$v" in *'by the session'*) bad "the session's index must not be published";;
    *) ok "the session's index never reached the remote";; esac
fi

if want vectors-down; then
  say "the embedder is down: the index is left alone, the drawings still land"
  fresh vectorsdown
  run_driver vectorsdown CLAUDE_MODE=vectors VECT_MODE=down
  check "the failure is said"          'could not rebuild public/bob-vectors\.json'
  check "and summarised as not done"   'index: bob-vectors\.json NOT refreshed'
  check "the drawings still landed"    'B/D: pushed'
  [ "$RC" = 0 ] && ok "exit 0 — a stale fallback is not a failed night" || bad "exit 0 (got $RC)"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:public/bob-vectors.json | grep -q '"generated":"seed"' \
    && ok "the committed index is untouched" || bad "the committed index is untouched"
fi

if want vectors-empty; then
  say "the rebuilt index has no chunks: refused, and the old one kept"
  fresh vectorsempty
  run_driver vectorsempty CLAUDE_MODE=vectors VECT_MODE=empty
  check "the refusal is said"        'has no chunks — leaving the committed one alone'
  check "and it fails the run"       'index: FAILED \(rebuilt file unusable\)'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:public/bob-vectors.json | grep -q '"generated":"seed"' \
    && ok "the committed index is untouched" || bad "the committed index is untouched"
fi

if want death; then
  say "the driver dies unexpectedly: the monitor still hears about it"
  fresh death
  # make a mid-run command explode: remove a private repo after the heads scan
  cat > "$HOME/.local/bin/claude" <<'STUB'
#!/usr/bin/env bash
case "$*" in *"prompt current-state-sync.md"*) rm -rf "$HOME/git/ludorl82/labo/.git" ;; esac
exit 0
STUB
  chmod +x "$HOME/.local/bin/claude"
  run_driver death
  check "the death was reported to Kuma" 'driver died \(exit'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  [ "$RC" != 0 ] && ok "non-zero exit" || bad "non-zero exit (got $RC)"
fi

if want byproduct; then
  say "a session leaves an undeletable scratch file: swept, not fatal"
  fresh byproduct
  run_driver byproduct CLAUDE_MODE=byproduct
  check "the byproduct was swept"  'swept session scratch files.*rack-layout-check\.mjs'
  check "B still redrew"           'B: architecture redrawn'
  check "D still redrew"           'D: racks redrawn'
  check "and it all landed"        'B/D: pushed'
  nocheck "the guard did not fire" 'unexpected files'
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  kuma_was up && ok "Kuma pushed UP" || bad "Kuma pushed UP"
  git -C "$HOME/remotes/labodeludo.dev.git" show dev:.rack-layout-check.mjs >/dev/null 2>&1 \
    && bad "the scratch file must NOT be on the remote" || ok "the scratch file never reached the remote"
fi

if want tracked-stray; then
  say "a session edits a tracked file it shouldn't: refuse, but keep the work"
  fresh trackedstray
  run_driver trackedstray CLAUDE_MODE=tracked-stray
  check "the real guard still fires" 'FAILED \(unexpected files'
  check "deliverables were rescued"  'deliverables saved to'
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  pt=$(ls "$HOME/.local/state/nightly-diagram-sync/rescue/"stray-refusal-*.patch 2>/dev/null | head -1)
  if [ -n "$pt" ]; then
    ok "rescue patch exists"
    t="$ROOT/recover-patch"; rm -rf "$t"
    git clone -q --branch dev "$HOME/remotes/labodeludo.dev.git" "$t" 2>/dev/null
    if git -C "$t" apply "$pt" 2>/dev/null && grep -q redrawn "$t/src/components/LiveArchDiagram.astro"; then
      ok "the refused redraw re-applies cleanly"
    else bad "the refused redraw re-applies cleanly"; fi
  else bad "rescue patch exists"; fi
fi

# --------------------------------------------------------------------------
# Resilience (2026-09-16). On that day the cronicle Deployment was updated
# mid-run, the ssh that carried the job died with the old pod, and SIGHUP took
# the driver down between C and B — no Cronicle record, no Kuma heartbeat, and
# C's half-written prose left in the shared labo checkout, which then made
# the next two runs reconcile against a stale copy. Each scenario below
# replays one part of that.
# --------------------------------------------------------------------------
if want detach; then
  say "the follower dies mid-run: the run itself finishes and reports"
  fresh detach
  st="$HOME/.local/state/nightly-diagram-sync"
  OUT="$ROOT/out.detach"
  # The follower gets its own process group so the test can HUP exactly what
  # the ssh session would have taken with it — the follower and its tail —
  # and nothing else.
  ( export GIT="$HOME/git/ludorl82" REAL_HOME="$HOME" QWEN_API_KEY="stub-key" CLAUDE_MODE=slow-A
    setsid bash -c 'echo $$ > "$HOME/follower.pid"; exec bash "$1"' _ "$DRIVER" ) > "$OUT" 2>&1 &
  for _ in $(seq 1 50); do [ -s "$HOME/follower.pid" ] && break; sleep 0.1; done
  sleep 2   # inside session A's four-second nap
  kill -HUP -- "-$(cat "$HOME/follower.pid")" 2>/dev/null
  # the run left behind must still finish on its own
  rcf=""
  for _ in $(seq 1 300); do
    rcf=$(ls "$st"/../jobs/docs-and-drawings/*.rc 2>/dev/null | head -1); [ -n "$rcf" ] && break; sleep 0.1
  done
  [ -n "$rcf" ] && ok "the orphaned run recorded an exit code" || bad "the orphaned run recorded an exit code"
  [ "$(cat "$rcf" 2>/dev/null)" = 0 ] && ok "and it was 0" || bad "and it was 0 (got $(cat "$rcf" 2>/dev/null))"
  git -C "$HOME/remotes/labo.git" log --oneline -1 2>/dev/null | grep -q reconcile \
    && ok "A's reconcile still reached the remote" || bad "A's reconcile still reached the remote"
  kuma_was up && ok "and it pushed its own heartbeat" || bad "and it pushed its own heartbeat"
  [ ! -e "$st/in-flight" ] && ok "a clean end cleared the in-flight marker" || bad "a clean end cleared the in-flight marker"
fi

if want detach-sshd; then
  say "detached under a Cronicle-like sshd environment, with the console's bashrc"
  # Debian's bash reads ~/.bashrc for `bash -c` when SSH_CLIENT is set and SHLVL
  # is low; the console's rc replaces bash with zsh before any guard. The first
  # detach shipped with every test green and never started once in production.
  fresh detachsshd
  printf 'exec true\n' > "$HOME/.bashrc"
  OUT="$ROOT/out.detachsshd"
  ( export GIT="$HOME/git/ludorl82" REAL_HOME="$HOME" QWEN_API_KEY="stub-key"
    env -u SHLVL SSH_CLIENT="198.51.100.1 50000 2222" SSH_CONNECTION="198.51.100.1 50000 198.51.100.2 2222" \
      bash "$DRIVER" < /dev/null ) > "$OUT" 2>&1
  RC=$?
  [ "$RC" = 0 ] && ok "the run started and finished (exit 0)" || bad "the run started and finished (got $RC)"
  check "A still committed" 'A: current-state\.md reconciled'
  nocheck "no 'never started'" 'never started'
  rm -f "$HOME/.bashrc"
fi

if want lock; then
  say "a second run while one is in flight does nothing at all"
  fresh lock
  st="$HOME/.local/state/nightly-diagram-sync"; mkdir -p "$st"
  echo "started 2026-09-16T15:43:00Z, pid 4242" > "$st/in-flight"
  # one lock per letter since 2026-12-12: the full night holds A's among others
  ( flock 9; sleep 20 ) 9> "$st/run-A.lock" &
  holder=$!
  sleep 0.5
  run_driver lock
  check "it says why"                  'another run is still in flight'
  [ "$RC" = 0 ] && ok "exit 0 — not a failure" || bad "exit 0 — not a failure (got $RC)"
  git -C "$HOME/remotes/labo.git" log --oneline -1 2>/dev/null | grep -q reconcile \
    && bad "it touched labo anyway" || ok "it touched no repository"
  # the marker belongs to the run holding the lock and must survive
  [ -s "$st/in-flight" ] && ok "the live run's marker is left alone" || bad "the live run's marker is left alone"
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
fi

if want orphan; then
  say "a run that vanished is reported by the next one, at once"
  fresh orphan
  st="$HOME/.local/state/nightly-diagram-sync"; mkdir -p "$st"
  echo "started 2026-09-16T15:43:00Z, pid 4242" > "$st/in-flight"
  run_driver orphan
  check "it names the run that vanished" 'never recorded a clean end'
  kuma_was down && ok "Kuma heard it immediately" || bad "Kuma heard it immediately"
  kuma_was up   && ok "and this run still did its own work" || bad "and this run still did its own work"
  [ ! -e "$st/in-flight" ] && ok "and cleared the marker on its clean end" || bad "and cleared the marker on its clean end"
fi

if want worktree; then
  say "sessions never touch the shared labo checkout"
  fresh worktree
  run_driver worktree
  check "A committed"  'A: current-state\.md reconciled'
  check "C retired"    'C: retired'
  [ -z "$(git -C "$HOME/git/ludorl82/labo" status --porcelain)" ] \
    && ok "the shared checkout is clean afterwards" || bad "the shared checkout is clean afterwards"
  [ -z "$(ls -A "$HOME/.local/state/nightly-diagram-sync/views" 2>/dev/null)" ] \
    && ok "no view is left behind" || bad "no view is left behind"
  [ "$(git -C "$HOME/git/ludorl82/labo" worktree list | wc -l)" = 1 ] \
    && ok "no worktree stays registered" || bad "no worktree stays registered"

  say "a session that escapes to the shared checkout is flagged"
  fresh escape
  run_driver escape CLAUDE_MODE=escape
  check "the escape is reported" 'WARNING the shared labo checkout changed'
fi

if want deadview; then
  say "a view a dead run left behind is rescued, then removed"
  fresh deadview
  st="$HOME/.local/state/nightly-diagram-sync"; mkdir -p "$st/views/A.dead"
  nc="$HOME/git/ludorl82/labo"
  git -C "$nc" fetch -q origin
  ref=$(git -C "$nc" rev-parse -q --verify origin/cp-1 >/dev/null && echo origin/cp-1 || echo origin/main)
  git -C "$nc" worktree add -q --detach "$st/views/A.dead/labo" "$ref"
  echo "a dead session's reconcile" >> "$st/views/A.dead/labo/current-state.md"
  run_driver deadview
  check "the rescue is reported"  "a dead run's edit was rescued"
  ls "$st"/rescue/orphan-A-*.patch >/dev/null 2>&1 \
    && ok "its edit is saved as a patch" || bad "its edit is saved as a patch"
  [ ! -d "$st/views/A.dead" ] && ok "the dead view is gone" || bad "the dead view is gone"
fi

# --- the LOCAL author (DIAGRAM_AUTHOR_PRIVATE=night, scripts/night/) ---------
# A stub session.sh stands in for the harness: what is tested here is the
# driver's side — which files it commits, what it does when bob is down, and
# that A and C run even on a night where nothing moved.
night_stub() { # night_stub <mode> — installs a fake harness and a fake opencode
  local d="$HOME/night-stub"; mkdir -p "$d"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$HOME/.local/bin/opencode"; chmod +x "$HOME/.local/bin/opencode"
  cat > "$d/session.sh" <<STUB
#!/usr/bin/env bash
# session.sh <label> <vue> <doc> <mots> <etat>
printf '%s %s mots=%s p1=%s\n' "\$1" "\$3" "\$(paste -sd, "\$4")" "\${NIGHT_P1_MIN:-}" >> "$HOME/night-calls.log"
case "$1" in
  down)  echo "night: skipped=bob-unreachable"; exit 4 ;;
  cfail) [ "\$1" = C ] && { echo "C: boom" >&2; exit 1; } ;;
  afail) [ "\$1" = A ] && { echo "A: boom" >&2; exit 1; } ;;
  stray) echo oops > "\$2/labo/autre.md" ;;
  fix)   [ "\$1" = A ] && echo "corrected" >> "\$2/labo/\$3"
         mkdir -p "\$2/labo/nuit"; printf '# Incertitudes\n\n## x\n' > "\$2/labo/nuit/incertitudes.md" ;;
esac
echo "night: judged=40 sent=40 total=100 delta=3 batches=1 corrections=1 uncertain=1 round=0 traces=/x"
STUB
  chmod +x "$d/session.sh"
}

if want night; then
  say "local author: the fact and the uncertainty queue land, nothing else"
  fresh night
  night_stub fix
  run_driver night DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub"
  check "A committed through the local harness" 'A: current-state\.md reconciled.*corrections=1'
  check "the night's numbers reach the summary"  'uncertain=1'
  git -C "$HOME/remotes/labo.git" show cp-1:nuit/incertitudes.md 2>/dev/null | grep -q Incertitudes \
    && ok "the uncertainty queue reached the remote" || bad "the uncertainty queue reached the remote"
  git -C "$HOME/remotes/labo.git" log -1 --format=%B cp-1 | grep -q 'local qwen4' \
    && ok "the commit names the local model" || bad "the commit names the local model"
  grep -q '^C ' "$HOME/night-calls.log" && bad "retired C did not run" || ok "retired C did not run"
  grep -q '^wait 60 ' "$HOME/bail.log" && grep -q '^take [0-9]* docs-and-drawings:' "$HOME/bail.log" \
    && grep -q '^release docs-and-drawings:' "$HOME/bail.log" \
    && ok "the lease on bob is awaited, taken and given back" || bad "the lease on bob ($(paste -sd'|' "$HOME/bail.log"))"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  # a second night with NOTHING moved: the hosted sessions would skip, the local ones rotate
  : > "$HOME/night-calls.log"
  run_driver night2 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=night-next
  nocheck "a quiet night is not skipped whole" 'no input changed since last run'
  grep -q '^A current-state.md' "$HOME/night-calls.log" && ok "A rotated on a quiet night" \
    || bad "A rotated on a quiet night"
  # a third night, after a hand edit to the document (Opus's morning fix): a
  # full night, and the changed line still comes first (until 2026-12-10 a
  # full night computed no delta at all)
  : > "$HOME/night-calls.log"
  L="$HOME/git/ludorl82/labo"
  git -C "$L" pull -q --rebase origin cp-1 2>/dev/null
  printf 'a hand edit\n' >> "$L/current-state.md"
  git -C "$L" -c user.email=t@t -c user.name=t commit -qam "hand edit" && git -C "$L" push -q origin HEAD:cp-1 2>/dev/null
  run_driver night3 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=night-three
  grep -q '^A current-state.md mots=.*@ligne:[0-9]*-[0-9]*' "$HOME/night-calls.log" \
    && ok "a full night still hands A the document's changed lines" \
    || bad "a full night still hands A the document's changed lines ($(grep '^A ' "$HOME/night-calls.log"))"
  grep -q '^A .* p1=150$' "$HOME/night-calls.log" \
    && ok "A gets 150 min of pass 1" || bad "A gets 150 min of pass 1 ($(paste -sd'|' "$HOME/night-calls.log"))"
  # the weekly recall test: on its day, its one line reaches the summary; any other day, it does not run
  printf '#!/usr/bin/env bash\necho "recall: planted caught 7/10 (stub)"\n' > "$HOME/night-stub/recall.sh"
  chmod +x "$HOME/night-stub/recall.sh"
  run_driver nightrecall DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_RECALL_DAY="$(date +%u)"
  check "on its day, the recall test's line reaches the summary" 'recall: planted caught 7/10 \(stub\)'
  run_driver nightrecall2 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_RECALL_DAY=9
  nocheck "any other day, no recall test" 'recall:'

  say "local author, A's last full pass 20 days old: no catch-up ceiling, no catch-up line"
  fresh nightcatch
  night_stub fix
  st="$HOME/.local/state/nightly-diagram-sync"; mkdir -p "$st"
  printf 'full %s\n' "$(( $(date +%s) - 20 * 86400 ))" > "$st/seen-A"
  run_driver nightcatch DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub"
  nocheck "no 'catching up' under night" 'catching up'
  check "A still ran its night" 'A: current-state\.md reconciled'
fi

if want night-hosts; then
  say "generated host table: rewritten from its sources before A, committed alone, then left alone"
  fresh nighthosts
  night_stub fix
  cp "$SCRIPTS/night/tables.py" "$HOME/night-stub/"
  G="$HOME/git/ludorl82"
  gq() { git -C "$1" -c user.email=t@t -c user.name=t "${@:2}"; }
  # pfSense's DNS and DHCP, as pfsense-iac holds them
  git init -q --bare "$HOME/remotes/pfsense-iac.git"; git clone -q "$HOME/remotes/pfsense-iac.git" "$G/pfsense-iac" 2>/dev/null
  mkdir -p "$G/pfsense-iac/data"
  cat > "$G/pfsense-iac/data/dns.yaml" <<'YAML'
- host: "bob"
  domain: "lab.example"
  ip: ["192.0.2.129"]
- host: "bob"
  domain: "lab.example"
  ip: ["2001:db8:50:a::81"]
- host: "bob"
  domain: "ipmi.lab.example"
  ip: ["192.0.2.5"]
- host: "nas"
  domain: "lab.example"
  ip: ["192.0.2.65"]
- host: "argocd"
  domain: "lab.example"
  ip: ["192.0.2.150"]
YAML
  printf 'dhcp4.lan:\n- mac: "aa"\n  ipaddr: "203.0.113.65"\n  hostname: "nas"\n' > "$G/pfsense-iac/data/dhcp.yaml"
  gq "$G/pfsense-iac" add -A; gq "$G/pfsense-iac" commit -qm dns; gq "$G/pfsense-iac" push -q origin HEAD:cp-1
  # nixos-iac: bob is a NixOS host, dual-homed at .129
  mkdir -p "$G/nixos-iac/hosts/bob"
  echo '{ outputs = _: { nixosConfigurations.bob = x; }; }' > "$G/nixos-iac/flake.nix"
  printf '{\n  labo.dualHomed = {\n    enable = true;\n    octet = 129;\n  };\n}\n' > "$G/nixos-iac/hosts/bob/configuration.nix"
  gq "$G/nixos-iac" add -A; gq "$G/nixos-iac" commit -qm bob; gq "$G/nixos-iac" push -q
  # labo: a doc with the block (an old row for the NAS, its OS kept), bob in fleet.json
  python3 - "$G/labo" <<'PY'
import json, sys
d = sys.argv[1]
f = json.load(open(d + "/fleet.json"))
f["devices"].append({"name": "bob", "class": "server", "network": "vlan10", "iacDeclared": True, "role": "serveur",
                     "location": "not-racked", "model": "Supermicro X11SRA-RF",
                     "gpus": [{"model": "RTX 3060", "vram": "12 Go", "passthrough": False}] * 2})
json.dump(f, open(d + "/fleet.json", "w"), indent=1)
open(d + "/current-state.md", "w").write(
    "# current-state.md\n\n<!-- auto:hotes début : x -->\n| Host | VLAN 10 | VLAN 50 | IPv6 | Machine | OS |\n"
    "|---|---|---|---|---|---|\n| nas | .65 | — | — | QNAP TS-230 | QTS |\n"
    "<!-- auto:hotes fin sha256=000000000000 -->\n\nprose\n")
PY
  gq "$G/labo" add -A; gq "$G/labo" commit -qm bloc; gq "$G/labo" push -q
  printf '#!/usr/bin/env bash\necho "$*" >> "%s/read.log"; [ "$1" = bob ] && echo "27.05.20261127.78cc855 (Axolotl)"\n' "$HOME" > "$HOME/read-stub"
  chmod +x "$HOME/read-stub"
  run_driver hosts1 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/read-stub"
  check "the table was regenerated" 'hotes: regenerated \(2 hosts'
  t=$(git -C "$HOME/remotes/labo.git" show cp-1:current-state.md)
  grep -qF '| bob | .129 | .129 | `::81` | Supermicro X11SRA-RF · 2× RTX 3060 12 GB | NixOS 27.05 |' <<<"$t" \
    && ok "bob's row from DNS, dualHomed, fleet.json and nixos-version" || { bad "bob's row"; grep '| bob' <<<"$t"; }
  grep -qF '| nas | .65 | .65 | — | QNAP TS-230 | QTS |' <<<"$t" \
    && ok "the NAS: VLAN 50 from its DHCP lease, its hand-kept OS kept" || { bad "the NAS row"; grep nas <<<"$t"; }
  grep -q 'argocd\|| \.5 ' <<<"$t" && bad "no service name, no BMC address" || ok "no service name, no BMC address"
  git -C "$HOME/remotes/labo.git" log --format=%s cp-1 | grep -qx 'current-state.md: tables regenerated' \
    && ok "its own commit" || bad "its own commit"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
  grep -q '^bob nixos-version' "$HOME/read.log" && ! grep -q '^nas' "$HOME/read.log" \
    && ok "nixos-version asked of NixOS hosts only" || bad "nixos-version asked of NixOS hosts only"
  echo "$t" > "$HOME/nd-pushed.md"
  python3 -I "$SCRIPTS/night/tables.py" --doc "$HOME/nd-pushed.md" --check >/dev/null \
    && ok "the committed block verifies" || bad "the committed block verifies"
  grep -q '^A current-state.md' "$HOME/night-calls.log" && ok "A still ran after it" || bad "A still ran after it"
  before=$(git -C "$HOME/remotes/labo.git" rev-parse cp-1)
  run_driver hosts2 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/read-stub"
  check "the next night: unchanged" 'hotes: unchanged'
  [ "$(git -C "$HOME/remotes/labo.git" log --format=%s "$before"..cp-1 | grep -c 'tables regenerated')" = 0 ] \
    && ok "no empty commit" || bad "no empty commit"
fi

if want night-hardware; then
  say "the machines' say on fleet.json: its own monitor, never a letter's failure"
  fresh nighthw
  night_stub fix
  cp "$SCRIPTS/night/hardware.py" "$HOME/night-stub/"
  G="$HOME/git/ludorl82"
  python3 - "$G/labo" <<'PY'
import json, sys
d = sys.argv[1]
f = json.load(open(d + "/fleet.json"))
f["devices"].append({"name": "bob", "class": "server", "network": "vlan10", "iacDeclared": True, "role": "serveur",
                     "location": "rolling-rack", "rackOrder": 1, "model": "Supermicro X11SRA-RF",
                     "hardware": {"cpu": "Intel Xeon W-2135", "cores": 12, "memory": "64 GiB",
                                  "disks": ["Example SNVS1000G 931.5G"]}})
json.dump(f, open(d + "/fleet.json", "w"), indent=1)
PY
  git -C "$G/labo" -c user.email=t@t -c user.name=t commit -qam bob; git -C "$G/labo" push -q
  # bob is iacDeclared: emit-fleet wants its hosts/ directory
  mkdir -p "$G/nixos-iac/hosts/bob"; echo '{ }' > "$G/nixos-iac/hosts/bob/configuration.nix"
  git -C "$G/nixos-iac" -c user.email=t@t -c user.name=t add -A
  git -C "$G/nixos-iac" -c user.email=t@t -c user.name=t commit -qm bob; git -C "$G/nixos-iac" push -q
  cat > "$HOME/hw-stub" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$HOME/hw.log"
[ "$1" = bob ] || exit 1
case "${*:2}" in
  "uname -m") echo x86_64 ;;
  "cat /sys/class/dmi/id/board_vendor") echo Supermicro ;;
  "cat /sys/class/dmi/id/board_name") echo X11SRA-RF ;;
  lscpu) printf 'CPU(s): 12\nModel name: Intel(R) Xeon(R) W-2135 CPU @ 3.70GHz\n' ;;
  "cat /proc/meminfo") echo "MemTotal: ${HW_MEM:-49030304} kB" ;;
  lsblk*) echo 'NAME="nvme0n1" SIZE="931.5G" MODEL="Example SNVS1000G" TYPE="disk"' ;;
esac
SH
  chmod +x "$HOME/hw-stub"
  port=$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$KUMA_LOG" | head -1)
  echo "http://127.0.0.1:$port/push-hw" > "$HOME/.config/kuma-hardware-push"
  run_driver hw1 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/hw-stub"
  check "the memory disagreement is said" 'hardware: 1 of 1 machines read; 5 agree, 0 undeclared; DISAGREES: bob memory'
  grep -q "GET /push-hw?status=down" "$KUMA_LOG" && ok "its own monitor heard DOWN" || bad "its own monitor heard DOWN"
  grep -q "GET /push?status=down" "$KUMA_LOG" && bad "A's monitor stays up" || ok "A's monitor stays up"
  [ "$RC" = 0 ] && ok "the night is not red for it" || bad "the night is not red for it (got $RC)"
  P="$HOME/.local/state/nightly-diagram-sync/hardware-proposal.json"
  python3 -c 'import json,sys;d={x["name"]:x for x in json.load(open(sys.argv[1]))["devices"]};sys.exit(0 if d["bob"]["hardware"]["memory"]=="47 GiB" else 1)' "$P" \
    && ok "the proposal carries the measured memory" || bad "the proposal carries the measured memory"
  git -C "$HOME/remotes/labo.git" show cp-1:fleet.json | grep -q '"64 GiB"' \
    && ok "fleet.json itself is untouched" || bad "fleet.json itself is untouched"
  grep -q '^A current-state.md' "$HOME/night-calls.log" && ok "A still ran" || bad "A still ran"
  run_driver hw2 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/hw-stub" HW_MEM=67108864
  check "agreeing: nothing disagrees" 'hardware: 1 of 1 machines read; 6 agree, 0 undeclared; nothing disagrees'
  grep -q "GET /push-hw?status=up" "$KUMA_LOG" && ok "its monitor heard UP" || bad "its monitor heard UP"
  [ ! -e "$P" ] && ok "no proposal when nothing is to change" || bad "no proposal when nothing is to change"
  # a rerun of the SAME night still reports: the resume must not mute the monitor
  run_driver hw2b DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/hw-stub" HW_MEM=67108864 NIGHT_ID=hwsame
  : > "$KUMA_LOG"
  run_driver hw2c DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/hw-stub" HW_MEM=67108864 NIGHT_ID=hwsame
  grep -q "GET /push-hw?status=up" "$KUMA_LOG" && ok "a resumed night still beats its hardware monitor" || bad "a resumed night still beats its hardware monitor"
  run_driver hw3 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_OS_CMD="$HOME/hw-stub" DIAGRAM_SHADOW=1 NIGHT_SHADOW=1
  nocheck "not in the shadow run" '^.*hardware: 1 of'
fi

if want night-resume; then
  say "nights/<night>.json: a rerun resumes, a dead step is redone, NIGHT_RESUME=0 redoes all"
  fresh nightresume
  night_stub afail
  E="$HOME/.local/state/nightly-diagram-sync/nights/n1.json"
  run_driver resume1 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=n1
  [ "$RC" = 1 ] && ok "A failed, the night is red" || bad "A failed, the night is red (got $RC)"
  st() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["steps"][sys.argv[2]][sys.argv[3]])' "$E" "$1" "$2" 2>/dev/null; }
  [ "$(st A status)" = failed ] && ok "state: A failed" || bad "state: A failed (got $(st A status))"
  st A reason | grep -q 'session failed' && ok "state: A's reason is its summary line" || bad "state: A's reason ($(st A reason))"
  # the rerun of the same night: the failed A is redone
  : > "$HOME/night-calls.log"; night_stub fix
  run_driver resume2 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=n1
  grep -q '^A ' "$HOME/night-calls.log" && ok "A redone" || bad "A redone"
  [ "$(st A status)" = done ] && [ "$(st A tries)" = 2 ] && ok "state: A done, 2 tries" || bad "state: A done, 2 tries (got $(st A status) $(st A tries))"
  [ "$RC" = 0 ] && ok "the resumed night is green" || bad "the resumed night is green (got $RC)"
  # and once done, a third run of the same night leaves it alone
  : > "$HOME/night-calls.log"
  run_driver resume2b DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=n1
  check "A is reported as already done" 'A: already done this night \(resume'
  grep -q '^A ' "$HOME/night-calls.log" && bad "A not redone" || ok "A not redone"
  # a run that died in A: the next one says so and redoes A
  python3 - "$E" <<'PY'
import json, sys
e = json.load(open(sys.argv[1])); e["steps"]["A"]["status"] = "running"; json.dump(e, open(sys.argv[1], "w"))
PY
  : > "$HOME/night-calls.log"
  run_driver resume3 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=n1
  check "the dead step is named" 'died during: A — redoing it'
  grep -q '^A ' "$HOME/night-calls.log" && ok "the dead A is redone" || bad "the dead A is redone"
  # NIGHT_RESUME=0: everything again
  : > "$HOME/night-calls.log"
  run_driver resume4 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=n1 NIGHT_RESUME=0
  grep -q '^A ' "$HOME/night-calls.log" \
    && ok "NIGHT_RESUME=0 redoes A" || bad "NIGHT_RESUME=0 redoes A"
  # another night starts clean
  : > "$HOME/night-calls.log"
  run_driver resume5 DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub" NIGHT_ID=n2
  grep -q '^A ' "$HOME/night-calls.log" && ok "a new night does A again" || bad "a new night does A again"
fi

if want night-down; then
  say "local author, bob unreachable: skipped by name, red, no fallback"
  fresh nightdown
  night_stub down
  run_driver nightdown DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub"
  check "the skip is named" 'A: skipped — bob or qwen4 unreachable'
  [ "$RC" = 1 ] && ok "exit 1" || bad "exit 1 (got $RC)"
  kuma_was down && ok "Kuma pushed DOWN" || bad "Kuma pushed DOWN"
  grep -q '^=== A$' "$HOME/claude-prompts.log" 2>/dev/null \
    && bad "no hosted fallback for A" || ok "no hosted fallback for A"
fi

if want night-stray; then
  say "local author touching another file: nothing committed"
  fresh nightstray
  night_stub stray
  run_driver nightstray DIAGRAM_AUTHOR_PRIVATE=night NIGHT_DIR="$HOME/night-stub"
  check "the stray file is refused" 'A: FAILED \(unexpected files: autre\.md\)'
fi

if want night-shadow; then
  say "shadow run: A to night-shadow-A, cp-1 untouched, no drawings"
  fresh nightshadow
  night_stub fix
  before=$(git -C "$HOME/remotes/labo.git" rev-parse cp-1)
  run_driver nightshadow NIGHT_SHADOW=1 NIGHT_DIR="$HOME/night-stub"
  [ "$(git -C "$HOME/remotes/labo.git" rev-parse cp-1)" = "$before" ] \
    && ok "labo cp-1 untouched" || bad "labo cp-1 untouched"
  git -C "$HOME/remotes/labo.git" show night-shadow-A:current-state.md 2>/dev/null | grep -q corrected \
    && ok "A's shadow edit is on night-shadow-A" || bad "A's shadow edit is on night-shadow-A"
  git -C "$HOME/remotes/labo.git" rev-parse -q --verify night-shadow-C >/dev/null \
    && bad "retired C has no shadow branch" || ok "retired C has no shadow branch"
  check "no drawings in the shadow run" 'seed, B, D: not in the shadow run'
  nocheck "B never ran" 'B: architecture redrawn'
  [ -d "$HOME/.local/state/nightly-diagram-sync-shadow" ] && ok "its own state dir" || bad "its own state dir"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"
fi

if want bd-local; then
  say "everything local: B and D through OpenCode on qwen4 at bob, no hosted key fetched"
  fresh bdlocal
  night_stub fix
  # bob's /v1/models, served by the test's own listener; a fake OpenCode that
  # records the config the driver wrote, then plays the session through the
  # claude stub (the prompt is its last argument)
  port=$(sed -n 's#.*127.0.0.1:\([0-9]*\)/push#\1#p' "$HOME/.config/kuma-diagram-sync-push")
  mkdir -p "$HOME/v1"; echo '{"object":"list","data":[{"id":"qwen4:latest","object":"model"}]}' > "$HOME/v1/models"
  cat > "$HOME/.local/bin/opencode" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = --version ] && { echo 0.0.0-stub; exit 0; }
for a; do prompt="$a"; done
python3 - "$OPENCODE_CONFIG" "$prompt" >> "$REAL_HOME/opencode-calls.log" <<'PY'
import json, re, sys
c = json.load(open(sys.argv[1])); m = re.search(r"prompt ([a-z-]+)", sys.argv[2])
a = c["agent"]["drawing"]
print(m.group(1) if m else "?", c["provider"]["bob"]["options"]["baseURL"], c["model"],
      "steps=%s" % a["steps"], "bash=" + ",".join(k for k, v in a["permission"]["bash"].items() if v == "allow"),
      "default-bash=" + a["permission"]["bash"]["*"], "web=" + str(c["tools"]["webfetch"]), "snapshot=" + str(c.get("snapshot")),
      "raisonnement=" + c["provider"]["bob"]["models"]["qwen4"].get("options", {}).get("reasoningEffort", "oui"))
PY
HOME="$REAL_HOME" "$REAL_HOME/.local/bin/claude" -p "$prompt" >&2; rc=$?
echo '{"type":"text","part":{"type":"text","text":"[stub opencode] rien à signaler"}}'
exit $rc
STUB
  chmod +x "$HOME/.local/bin/opencode"
  run_driver bdlocal DIAGRAM_AUTHOR_PRIVATE=night DIAGRAM_AUTHOR_PUBLIC=local QWEN_API_KEY= \
    NIGHT_DIR="$HOME/night-stub" LOCAL_BASE="http://127.0.0.1:$port/v1" PROMPTS_DIR="$(dirname "$DRIVER")/prompts"
  check "B redrew"                            'B: architecture redrawn'
  check "the job log names OpenCode on bob"   'B: qwen4 on bob \(local\) via OpenCode'
  check "the model's closing words are logged" 'B says: \[stub opencode\]'
  check "the summary says nothing was hosted" 'hosted: none'
  nocheck "no Model Studio key was asked for" 'no Model Studio API key'
  grep -q "^arch http://127.0.0.1:$port/v1 bob/qwen4 steps=60 bash=npm --prefix site run build,git -C site diff,git -C site status,ls default-bash=deny web=False snapshot=False raisonnement=none$" "$HOME/opencode-calls.log" \
    && ok "B: bob, qwen4, 60 steps, only its four commands, no web" || { bad "B: bob, qwen4, 60 steps, only its four commands, no web"; cat "$HOME/opencode-calls.log"; }
  [ ! -s "$HOME/qwen-calls.log" ] && ok "Qwen Code never ran" || { bad "Qwen Code never ran"; cat "$HOME/qwen-calls.log"; }
  git -C "$HOME/remotes/labodeludo.dev.git" log -1 --format=%B dev | grep -q 'on bob (local) via OpenCode' \
    && ok "the site commit names OpenCode on bob" || bad "the site commit names OpenCode on bob"
  [ "$RC" = 0 ] && ok "exit 0" || bad "exit 0 (got $RC)"

  say "B and D local, bob down: B is skipped and says why, nothing hosted"
  fresh bddown
  night_stub fix
  port=$(sed -n 's#.*127.0.0.1:\([0-9]*\)/push#\1#p' "$HOME/.config/kuma-diagram-sync-push")
  run_driver bddown DIAGRAM_AUTHOR_PRIVATE=night DIAGRAM_AUTHOR_PUBLIC=local QWEN_API_KEY= \
    NIGHT_DIR="$HOME/night-stub" LOCAL_BASE="http://127.0.0.1:$port/v1" PROMPTS_DIR="$(dirname "$DRIVER")/prompts"
  check "B says bob is unreachable" 'B: bob or qwen4 unreachable'
  check "B is reported as failed"   'B: qwen session failed \(exit 4\)'
  [ ! -s "$HOME/qwen-calls.log" ] && ok "no hosted fallback" || bad "no hosted fallback"
  [ "$RC" != 0 ] && ok "the run is not green" || bad "the run is not green (got $RC)"
fi

printf '\n\033[1m%s passed, %s failed\033[0m\n' "$pass" "$failed"
[ "$failed" = 0 ]
