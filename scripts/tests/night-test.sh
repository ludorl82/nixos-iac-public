#!/usr/bin/env bash
# Offline tests of the local night harness (scripts/night/): the GUARDS, without a model.
# Every guard here is the answer to a mistake seen on the bench of 2026-12-07;
# the case is named in the message.
#
#   ./night-test.sh
set -uo pipefail
N="$(cd "$(dirname "${BASH_SOURCE[0]}")/../night" && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/night-test.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; failed=0
ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; failed=$((failed+1)); }
is()  { [ "$2" = "$3" ] && ok "$1" || { bad "$1"; printf '       wanted [%s] got [%s]\n' "$3" "$2"; }; }
has() { grep -qF -- "$3" <<<"$2" && ok "$1" || { bad "$1"; printf '       wanted [%s] in [%s]\n' "$3" "${2:0:300}"; }; }
nhas() { grep -qF -- "$3" <<<"$2" && { bad "$1"; printf '       unwanted [%s] in [%s]\n' "$3" "${2:0:300}"; } || ok "$1"; }

# --- a world: one document and two proof repos ---
mkdir -p "$T/view/labo" "$T/view/nixos-iac/modules" "$T/view/pfsense-iac"
cat > "$T/view/labo/doc.md" <<'DOC'
# Réseau

The lab runs one AWS instance (`aws`) in ca-central-1, joined by one WireGuard
tunnel. The tunnel is dialled out by `router` to `aws`'s static EIP.

| Host | OS | Role |
|---|---|---|
| coquille | NixOS 26.11 | VM (6 vCPU / 16 GiB / 100 G), always on and movable between the four vmHosts; lives on `bob` — the console since the split: `console` container SSH :2200 (where sessions run, `--memory=14g`), one checkout per repo. |
| kiosque | NixOS 26.11 | the kiosk |

Last verified 2026-12-01.
DOC
cat > "$T/view/nixos-iac/modules/console.nix" <<'NIX'
  # sshd on :2222 for the console container
  homelab.console.memoryLimit = "14g";
  ports = [ "2222:22" ];
  region = "ca-central-1";
NIX
echo '<listenport>51820</listenport>' > "$T/view/pfsense-iac/config.xml"
D="$T/view/labo/doc.md"

echo "== claims.py"
python3 -I "$N/claims.py" "$D" 1 "$(wc -l < "$D")" "$T/claims.json" >/dev/null
absent=$(python3 -c 'import json,sys; d=open(sys.argv[2]).read(); print(sum(a["text"] not in d for a in json.load(open(sys.argv[1]))))' "$T/claims.json" "$D")
is "every claim is an exact excerpt of the document" "$absent" 0
alone=$(python3 -c 'import json,sys; print(sum(":2200" in a["text"] and "16 GiB" not in a["text"] for a in json.load(open(sys.argv[1]))))' "$T/claims.json")
is "the port is split from the cell's other values (A4: a line of 12 facts judged on a single one)" "$alone" 1
lv=$(python3 -c 'import json,sys; print(sum("Last verified" in a["text"] for a in json.load(open(sys.argv[1]))))' "$T/claims.json")
is "the « Last verified » line is not a claim" "$lv" 0
printf '# d\n\n```mermaid\ngraph TD\n  direction TB\n  subgraph V10\n  a["bob"] --> b["luna"]\n  end\n  classDef x fill:#fff\n```\n' > "$T/m.md"
python3 -I "$N/claims.py" "$T/m.md" 1 20 "$T/m.json" >/dev/null
is "diagram: only the line that carries a fact remains (Mermaid syntax is skipped)" "$(python3 -c 'import json,sys; print([a["text"].strip() for a in json.load(open(sys.argv[1]))])' "$T/m.json")" "['a[\"bob\"] --> b[\"luna\"]']"
num_port=$(python3 -c 'import json,sys; print(next(a["num"] for a in json.load(open(sys.argv[1])) if ":2200" in a["text"]))' "$T/claims.json")
port_lines=$(python3 -c 'import json,sys; print(next(a["lines"] for a in json.load(open(sys.argv[1])) if ":2200" in a["text"]))' "$T/claims.json")

# 2026-12-11: a value generated INLINE; the night read the marker's sha256 as a fact
printf '%s\n' '# T' '' 'All ten nodes run **k3s <!-- auto:k3s début : nixos-iac pins.nix, chaque nuit -->1.37.2+k3s1<!-- auto:k3s fin sha256=dc7443a9645b -->** — one version from one definition, rolled out by comin.' > "$T/k.md"
python3 -I "$N/claims.py" "$T/k.md" 1 5 "$T/k.json" >/dev/null
r=$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); print(len(a)); [print(x["seen"]) for x in a]' "$T/k.json")
has "inline generated value: no cut inside the marker (the value stays with its sentence)" "$(sed -n 2p <<<"$r")" "All ten nodes run **k3s 1.37.2+k3s1**"
has "inline generated value: the model reads the value" "$r" "**k3s 1.37.2+k3s1**"
grep -q "sha256\|auto:" <<<"$r" && bad "inline generated value: neither marker nor sha256 in what the model reads" || ok "inline generated value: neither marker nor sha256 in what the model reads"

echo "== selection.py"
printf 'coquille\nmodules\nnix\n' > "$T/words"
r=$(python3 -I "$N/selection.py" "$T/claims.json" "$D" "$T/words" "$T/cursor" "$T/sel.json")
has "the delta keeps the host name and drops the stop words" "$r" " coquille"
first=$(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(int(not s[0]["rotation"] and "coquille" in s[0]["seen"]))' "$T/sel.json")
is "the delta's claims come first" "$first" 1
tot=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$T/claims.json")
is "the cursor goes full round and says so" "$(python3 -I "$N/selection.py" advance "$T/cursor" "$tot" "$tot")" round
is "then starts again from the beginning" "$(cat "$T/cursor")" 0
l0=${port_lines%%-*}
printf '@ligne:%s-%s\n' "$l0" "$l0" > "$T/words-l"
r=$(python3 -I "$N/selection.py" "$T/claims.json" "$D" "$T/words-l" "$T/cursor" "$T/sel-l.json")
has "a changed line of the document is in the delta" "$r" "changed line(s)"
first=$(python3 -c '
import json,sys
s=json.load(open(sys.argv[1])); d=[x for x in s if not x["rotation"]]
print(int(bool(d) and s[:len(d)]==d and any(":2200" in x["text"] for x in d) and all(x["lines"].split("-")[0]==sys.argv[2] for x in d)))' "$T/sel-l.json" "$l0")
is "the claims of the changed line (and only they) come first" "$first" 1
printf '@ligne:x-y\n@ligne:\n' > "$T/words-x"
r=$(python3 -I "$N/selection.py" "$T/claims.json" "$D" "$T/words-x" "$T/cursor" "$T/sel-x.json")
is "an unreadable range is ignored, without an error" "${r%% *}" 0

echo "== night-mcp.py"
mcp() { # mcp <tools> <SA> <SB> <json-args-of-the-call>
  printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":$4}" \
  | NIGHT_DOC="$D" NIGHT_ROOT="$T/view" NIGHT_SA="$2" NIGHT_SB="$3" NIGHT_LOG="$T/log" \
    NIGHT_VERDICTS="$T/v.json" NIGHT_CLAIMS="${CLAIMS_FILE:-$T/claims.json}" NIGHT_TOOLS="$1" python3 -I "$N/night-mcp.py"
}
PROOF_MEM='"repo":"nixos-iac","path":"modules/console.nix","excerpt":"homelab.console.memoryLimit = \"14g\";"'
PROOF_CODE='"repo":"nixos-iac","path":"modules/console.nix","excerpt":"ports = [ \"2222:22\" ];"'
PROOF_PORT='"repo":"nixos-iac","path":"modules/console.nix","excerpt":"# sshd on :2222 for the console container"'
r=$(mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":$num_port,\"status\":\"confirmed\",$PROOF_MEM}}")
has "« confirmed » refused if a value has no proof (A4: 14g proven, 2200 not)" "$(grep -o 'Without proof: [^.]*' <<<"$r")" "2200"
r=$(mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":$num_port,\"status\":\"contradicted\",\"repo\":\"nixos-iac\",\"path\":\"modules/console.nix\",\"excerpt\":\"sshd on :2200\"}}")
has "« contradicted » refused with an invented proof" "$r" "AS IS in any"
r=$(mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":$num_port,\"status\":\"contradicted\",$PROOF_PORT}}")
has "« contradicted » accepted with a real proof" "$r" "recorded (contradicted)"
r=$(mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":9999,\"status\":\"unverifiable\"}}")
has "a number outside the list is refused" "$r" "is not in your list"
# 2026-12-09: 1,934 of the 2,348 refusals of « confirmed » were about a value the proof
# proved by its PLACE (repo, path) or up to whitespace, not by a line of text.
echo '  ups = "CyberPower 1500 VA";' >> "$T/view/nixos-iac/modules/console.nix"
cat > "$T/claims2.json" <<'CLAIMS2'
[{"num": 901, "lines": "1", "text": "the console memory is set in `nixos-iac` `modules/console.nix`", "seen": "x"},
 {"num": 902, "lines": "1", "text": "a CyberPower 1500VA UPS", "seen": "x"},
 {"num": 903, "lines": "1", "text": "the console memory is set on `vega`", "seen": "x"}]
CLAIMS2
r=$(CLAIMS_FILE="$T/claims2.json" mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":901,\"status\":\"confirmed\",$PROOF_MEM}}")
has "« confirmed »: the proof's repo and path prove nixos-iac and modules/console.nix" "$r" "recorded (confirmed)"
r=$(CLAIMS_FILE="$T/claims2.json" mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":902,\"status\":\"confirmed\",\"repo\":\"nixos-iac\",\"path\":\"modules/console.nix\",\"excerpt\":\"ups = \\\"CyberPower 1500 VA\\\";\"}}")
has "« confirmed »: 1500VA = 1500 VA" "$r" "recorded (confirmed)"
r=$(CLAIMS_FILE="$T/claims2.json" mcp verdict 1 99 "{\"name\":\"verdict\",\"arguments\":{\"num\":903,\"status\":\"confirmed\",$PROOF_MEM}}")
has "« confirmed »: a host that neither the text nor the place of the proof names stays refused" "$(grep -o 'Without proof: [^.]*' <<<"$r")" "vega"
has "replace (the write) keeps the strict rule: without the places" "$(grep -n 'missing = ' "$N/night-mcp.py")" "proven(t, ex)]"

r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"SSH :2200\",\"after\":\"SSH :2299\",$PROOF_CODE}}")
has "a replacement whose proof does not contain the new value is refused" "$r" "irrelevant proof"
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"NixOS 26.11 | VM\",\"after\":\"NixOS 26.05 | VM\",\"repo\":\"nixos-iac\",\"path\":\"modules/console.nix\",\"excerpt\":\"region = \\\"ca-central-1\\\";\"}}")
has "a replacement without a proof of the value (stateVersion read as the version) is refused" "$r" "26.05"
echo '  system.stateVersion = "26.05";' >> "$T/view/nixos-iac/modules/console.nix"
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"NixOS 26.11 | VM\",\"after\":\"NixOS 26.05 | VM\",\"repo\":\"nixos-iac\",\"path\":\"modules/console.nix\",\"excerpt\":\"system.stateVersion = \\\"26.05\\\";\"}}")
has "stateVersion is not a proof of version (bench #266)" "$r" "stateVersion"
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"SSH :2200\",\"after\":\"SSH :2222\",$PROOF_PORT}}")
has "a comment is not a proof for a write (flake.nix: arcade1 « on stella »)" "$r" "comment"
r=$(mcp replace 3 4 "{\"name\":\"replace\",\"arguments\":{\"before\":\"SSH :2200\",\"after\":\"SSH :2222\",$PROOF_PORT}}")
has "a replacement outside the claim's lines is refused" "$r" "appears 0 times in lines 3-4"
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"SSH :2200\",\"after\":\"SSH\\n:2222\",$PROOF_PORT}}")
has "a replacement that adds a line is refused" "$r" "same number of lines"
# 3rd trial on bob: two true names (DNS and EC2 tag), each taken for the other's error
echo '  dns = "coquille-vm.lab.example";' >> "$T/view/nixos-iac/modules/console.nix"
sed -i 's/one checkout per repo\./one checkout per repo, `coquille-vm.lab.example`./' "$D"
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"coquille-vm.lab.example\",\"after\":\"coquille.example.com\",\"repo\":\"nixos-iac\",\"path\":\"modules/console.nix\",\"excerpt\":\"name = coquille.example.com\"}}")
echo '  name = coquille.example.com' >> "$T/view/nixos-iac/modules/console.nix"
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"coquille-vm.lab.example\",\"after\":\"coquille.example.com\",\"repo\":\"nixos-iac\",\"path\":\"modules/console.nix\",\"excerpt\":\"name = coquille.example.com\"}}")
has "a current value that exists in the repos is not replaced (aws.lab.example → EC2 tag)" "$r" "exists in the repos"
# the case seen on bob: the right proof, but the DOCUMENT named as the proof file
r=$(mcp replace "${port_lines%-*}" "${port_lines#*-}" "{\"name\":\"replace\",\"arguments\":{\"before\":\"SSH :2200\",\"after\":\"SSH :2222\",\"repo\":\"labodeludo.dev\",\"path\":\"labo/doc.md\",\"excerpt\":\"ports = [ \\\"2222:22\\\" ];\"}}")
has "the right replacement passes, even with the wrong file named (the tool finds the excerpt)" "$r" "applied"
grep -q 'SSH :2222 (where' "$D" && ok "and it is written into the document" || bad "and it is written into the document"
r=$(mcp replace 1 99 "{\"name\":\"replace\",\"arguments\":{\"before\":\"Last verified 2026-12-01\",\"after\":\"Last verified 2026-12-08\",$PROOF_PORT}}")
has "the « Last verified » line is not touched" "$r" "forbidden"

# the 2nd trial on bob: 158 searches, zero verdicts
r=$(for i in 1 2 3 4 5 6; do printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$i,\"method\":\"tools/call\",\"params\":{\"name\":\"search\",\"arguments\":{\"pattern\":\"coquille\"}}}"; done \
  | NIGHT_DOC="$D" NIGHT_ROOT="$T/view" NIGHT_SA=1 NIGHT_SB=99 NIGHT_VERDICTS="$T/v3.json" NIGHT_CLAIMS="$T/claims.json" \
    NIGHT_TOOLS=search,read,verdict python3 -I "$N/night-mcp.py" | tail -1)
has "after 5 searches without a verdict, the 6th demands the verdict (2nd trial: 158 searches, 0 verdicts)" "$r" "return NOW the verdict"
r=$(for i in 1 2 3 4 5 6; do printf '%s\n' "{\"jsonrpc\":\"2.0\",\"id\":$i,\"method\":\"tools/call\",\"params\":{\"name\":\"search\",\"arguments\":{\"pattern\":\"coquille\"}}}"; done \
  | NIGHT_DOC="$D" NIGHT_ROOT="$T/view" NIGHT_SA=1 NIGHT_SB=99 NIGHT_CLAIMS="$T/claims.json" \
    NIGHT_TOOLS=read,search,replace python3 -I "$N/night-mcp.py" | tail -1)
has "in pass 2 (no verdict tool), no search limit" "$r" "\"isError\": false"

echo "== triage.py"
num_wg=$(python3 -c 'import json,sys; print(next(a["num"] for a in json.load(open(sys.argv[1])) if "dialled" in a["text"]))' "$T/claims.json")
num_reg=$(python3 -c 'import json,sys; print(next(a["num"] for a in json.load(open(sys.argv[1])) if "ca-central-1" in a["text"]))' "$T/claims.json")
python3 - "$T/v2.json" "$num_wg" "$num_reg" "$num_port" <<'PY'
import json, sys
c = {"status": "contradicted", "repo": "pfsense-iac", "path": "config.xml", "excerpt": "<listenport>51820</listenport>", "note": "n"}
json.dump({sys.argv[2]: c, sys.argv[3]: c, sys.argv[4]: c}, open(sys.argv[1], "w"))
PY
tf=$(python3 -I "$N/triage.py" to-fix "$T/claims.json" "$T/v2.json" | paste -sd' ')
has "a contradicted simple fact goes to pass 2" "$tf" "$num_reg"
case " $tf " in *" $num_wg "*) bad "a relation does NOT go to pass 2 (A5: tunnel direction reversed)";;
                *) ok "a relation does NOT go to pass 2 (A5: tunnel direction reversed)";; esac
mkdir -p "$T/p2"
echo '{"tool":"replace","ok":true,"answer":"applied"}' > "$T/p2/$num_port.log.jsonl"
echo '{"tool":"replace","ok":false,"answer":"REFUSED: irrelevant proof"}' > "$T/p2/$num_reg.log.jsonl"
n1=$(python3 -I "$N/triage.py" uncertain "$T/claims.json" "$T/v2.json" "$T/p2" "$T/view/labo/nuit/incertitudes.md" A doc.md)
is "the relation and the refused replacement go to the queue, not the written fix" "$n1" 2
q=$(cat "$T/view/labo/nuit/incertitudes.md")
has "the queue says why (relation)" "$q" "relation"
has "the queue says why (refusal)" "$q" "irrelevant proof"
n2=$(python3 -I "$N/triage.py" uncertain "$T/claims.json" "$T/v2.json" "$T/p2" "$T/view/labo/nuit/incertitudes.md" A doc.md)
is "an entry already in the queue is not repeated" "$n2" 0

# WRITE OFF (the default since 2026-12-08): a contradicted simple fact, without
# pass 2, goes to the queue with its reason; and session.sh does not run pass 2
rm -f "$T/p2/$num_port.log.jsonl"; : > "$T/view/labo/nuit/incertitudes.md"
n3=$(python3 -I "$N/triage.py" uncertain "$T/claims.json" "$T/v2.json" "$T/p2" "$T/view/labo/nuit/incertitudes.md" A doc.md)
q=$(cat "$T/view/labo/nuit/incertitudes.md")
has "write off: the contradicted simple fact goes to the queue, with the reason" "$q" "écriture coupée la nuit"
is "write off: relation, refusal and simple fact, all three to the queue" "$n3" 3
loop=$(sed -n '/^for num in .*to-fix/,/^done/p' "$N/session.sh" | head -3)
has "session.sh: pass 2 stops dead without NIGHT_WRITE=1" "$loop" '[ "$WRITE" = 1 ] || break'
has "session.sh: writing is off by default" "$(grep '^WRITE=' "$N/session.sh")" 'WRITE="${NIGHT_WRITE:-0}"'

# the session's OpenCode config, as session.sh writes it: no snapshots (10.8 GiB
# over a big working tree, the console killed the session), autoupdate off
cfg=$(sed -n "/^cfg = {/,/^json.dump/p" "$N/session.sh" | head -6)
has "OpenCode takes no snapshot of the view" "$cfg" '"snapshot": False'
# llama-server reasons by default: 5 times more tokens, A at 80 claims
# instead of 360 (night of 2026-12-11). The model must ask for reasoning_effort none.
cfg=$(sed -n "/^cfg = {/,/^json.dump/p" "$N/session.sh")
has "OpenCode asks qwen4 not to reason" "$cfg" '"options": {"reasoningEffort": "none"}'

echo "== memory-guard.sh"
# 2026-12-08: OpenCode batches swelled to 12 GiB; the kernel killed one of Ludo's sessions.
G="$N/memory-guard.sh"
GUARD_STEP=0.2 "$G" 100 bash -c 'exit 3' 2>"$T/g0.err"; is "guard: the exit code of a well-behaved command passes as is" "$?" 3
is "guard: nothing to say about a well-behaved command" "$(cat "$T/g0.err")" ""
# a swelling GRANDCHILD (like opencode under timeout): the guard sees the whole tree
GUARD_STEP=0.2 "$G" 60 bash -c 'python3 -c "import time; b=bytearray(200*1024*1024); time.sleep(30)"; echo never' >"$T/g1.out" 2>"$T/g1.err"
is "guard: 137 when the tree exceeds the ceiling" "$?" 137
has "guard: the overrun is reported in the log" "$(cat "$T/g1.err")" "memory-guard: "
is "guard: the command does not go on afterwards" "$(cat "$T/g1.out")" ""
has "session.sh: every OpenCode batch goes through the guard" "$(sed -n '/^oc() {/,/^}/p' "$N/session.sh")" '"$HERE/memory-guard.sh" "$MEM_MAX"'

echo "== relay.py"
# 2026-12-09: a short answer from qwen4 makes OpenCode swell; the relay keeps its raw text.
mkdir -p "$T/upstream/v1" "$T/relay"
printf 'data: {"x":1}\n\ndata: [DONE]\n\n' > "$T/upstream/v1/stream"
echo '{"data":[{"id":"qwen4:latest"}]}' > "$T/upstream/v1/models"
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$T/upstream" > "$T/upstream.log" 2>&1 & UP=$!
for _ in $(seq 50); do up_port=$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$T/upstream.log" | head -1); [ -n "$up_port" ] && break; sleep 0.1; done
python3 -I "$N/relay.py" "http://127.0.0.1:$up_port/v1" "$T/relay" > "$T/relay/port" 2>/dev/null & RL=$!
for _ in $(seq 50); do [ -s "$T/relay/port" ] && break; sleep 0.1; done
rp=$(head -1 "$T/relay/port")
echo batch-7 > "$T/relay/current"
has "relay: a GET passes as is" "$(curl -fsS "http://127.0.0.1:$rp/v1/models")" '"qwen4:latest"'
# http.server refuses POST (501): the relay must return that code AND keep the request
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{"messages":["bonjour"]}' "http://127.0.0.1:$rp/v1/stream")
is "relay: the upstream's code comes back to the client" "$code" 501
has "relay: the request is kept, compressed, under the current batch" "$(zcat "$T/relay/batch-7/"*.req.json.gz)" '"bonjour"'
resps=("$T/relay/batch-7/"*.resp)
is "relay: a GET is not recorded" "${#resps[@]}" 1
kill "$RL" "$UP" 2>/dev/null
grep -q '"$URL_OC" "$MODEL"' "$N/session.sh" && ok "session.sh: the batches talk to the relay" || bad "session.sh: the batches talk to the relay"
has "session.sh: a batch that ended normally has its recording deleted" "$(sed -n '/^oc() {/,/^}/p' "$N/session.sh")" 'rm -rf "${R:?}/relay/${batch:?}"'

echo "== oc-template.sh"
# 2026-12-09: in an empty HOME, OpenCode installs its plugin in the background during the
# first batch, and swells to 4–12 GiB. The template gives it a ready-made install.
mkdir -p "$T/fbin" "$T/h1/.config/opencode/node_modules/@opencode-ai/plugin" "$T/h2" "$T/h3"
printf '#!/bin/sh\necho "${OC_V:-1.2.3}"\n' > "$T/fbin/opencode"; chmod +x "$T/fbin/opencode"
OCT="$N/oc-template.sh"; TPL="$T/state/opencode-config"
PATH="$T/fbin:$PATH" "$OCT" keep "$TPL" "$T/h1"
[ ! -e "$TPL" ] && ok "template: an install without package-lock (incomplete) is not kept" || bad "template: incomplete install kept"
echo '{}' > "$T/h1/.config/opencode/package-lock.json"
PATH="$T/fbin:$PATH" "$OCT" keep "$TPL" "$T/h1"
is "template: a complete install is kept, with the OpenCode version" "$(cat "$TPL/version" 2>/dev/null)" 1.2.3
PATH="$T/fbin:$PATH" "$OCT" seed "$TPL" "$T/h2"
[ -s "$T/h2/.config/opencode/package-lock.json" ] && [ ! -e "$T/h2/.config/opencode/version" ] \
  && ok "template: seeded into a fresh HOME (without the version file)" || bad "template: seeded into a fresh HOME"
OC_V=9.9.9 PATH="$T/fbin:$PATH" "$OCT" seed "$TPL" "$T/h3"
[ ! -e "$T/h3/.config" ] && ok "template: not seeded if OpenCode changed version" || bad "template: seeded despite another version"
has "session.sh: the session's HOME is seeded" "$(cat "$N/session.sh")" '"$HERE/oc-template.sh" seed "$OC_TEMPLATE" "$R/home"'

echo "== recall.py"
# measure what the night MISSES: planted errors, controls, one line
echo '{"planted_list": [1, 2, 3], "controls": [4, 5], "detail": [{"num": 1, "kind": "digit", "planted": "a1"}, {"num": 2, "kind": "host", "planted": "vega"}, {"num": 3, "kind": "digit", "planted": "X15SRA"}]}' > "$T/key.json"
echo '{"1": {"status": "contradicted"}, "2": {"status": "confirmed"}, "4": {"status": "contradicted"}, "5": {"status": "confirmed"}}' > "$T/vr.json"
echo "- Vérification mécanique (sans modèle) : « X15SRA » n'existe dans aucun dépôt, mais « X11SRA » oui" > "$T/inc-r.md"
is "recall: caught per kind, wrongly confirmed, caught by the mechanical check, false alarms" \
  "$(python3 -I "$N/recall.py" score "$T/key.json" "$T/vr.json" "$T/inc-r.md")" \
  "recall: planted caught 1/3 (digit 1/2, host 0/1), wrongly CONFIRMED 1, unverifiable 0, no verdict 1 ; caught by the mechanical check 1 ; controls: false alarms 1/2, confirmed 1"
cp "$D" "$T/planted.md"
python3 -I "$N/recall.py" plant "$T/planted.md" "$T/view" 1 1 "$T/pl" >/dev/null
v=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["detail"]; print(d[0]["truth"], d[0]["planted"] if d else "")' "$T/pl/key.json" 2>/dev/null)
grep -qF -- "${v#* }" "$T/planted.md" && ! grep -rqF -- "${v#* }" "$T/view/nixos-iac" \
  && ok "recall: the planted value is in the copy, and nowhere in the repos ($v)" || bad "recall: planting ($v)"
cmp -s "$D" "$T/planted.md" && bad "recall: the copy changed, not the original" || ok "recall: the copy changed, not the original"
has "session.sh: a forced selection replaces the rotation" "$(cat "$N/session.sh")" 'cp "$NIGHT_SELECTION" "$R/sel.json"'

echo "== traps.py"
# the traps that touch the batch, not the first 6,000 characters of the file
# (the fixture stays French, like the real labo/nuit/pieges.md)
{ echo "# Pièges"; echo; for k in $(seq 1 40); do printf -- '- **Piège banal numéro %s.** Une lecture sans rapport avec quoi que ce soit ici,\n  remplie de mots quelconques pour occuper de la place dans le fichier.\n' "$k"; done
  printf -- '- **pfsense-iac : `disabled: ""` désactive.** La règle OpenVPN UDP 1194 est coupée.\n'; } > "$T/traps.md"
echo '[{"text": "OpenVPN UDP 1194 is open on the WAN"}]' > "$T/batch-p.json"
p=$(python3 -I "$N/traps.py" "$T/traps.md" "$T/batch-p.json" 2000)
has "traps: the batch's one is given, even at the end of the file" "$p" 'disabled: ""'
nhas "traps: the unrelated ones are not" "$p" 'Piège banal'
is "traps: a small file is given whole" "$(python3 -I "$N/traps.py" "$T/traps.md" "$T/batch-p.json" 99999 | grep -c '^- ')" 41
nhas "session.sh: no more truncation at 6,000 characters" "$(cat "$N/session.sh")" 'head -c 6000'

echo "== triage.py neighbours"
# a value not found, one character away from a value in the repos, goes to the queue, once
echo '  board = "X11SRA"; gpu = "RTX 3050";' >> "$T/view/nixos-iac/modules/console.nix"
echo '[{"num": 1, "lines": "5", "text": "luna · X15SRA · RTX 3050"}, {"num": 2, "lines": "6", "text": "carte X17SRA"}, {"num": 3, "lines": "7", "text": "durée 23s, X18SRA"}]' > "$T/sel-n.json"
echo '{"1": {"status": "unverifiable", "note": "nothing"}, "2": {"status": "confirmed"}}' > "$T/ver-n.json"
rm -f "$T/inc-n.md" "$T/seen-n"
is "neighbours: two entries (the confirmed one is spared)" "$(python3 -I "$N/triage.py" neighbours "$T/sel-n.json" "$T/ver-n.json" "$T/view" "$T/inc-n.md" A doc.md "$T/seen-n")" 2
has "neighbours: the neighbour is named" "$(cat "$T/inc-n.md")" "« X15SRA » n'existe dans aucun dépôt, mais « X11SRA » oui"
nhas "neighbours: a value from the repos is not reported" "$(cat "$T/inc-n.md")" "« 3050 »"
nhas "neighbours: a duration is not reported (noise)" "$(cat "$T/inc-n.md")" "« 23s »"
is "neighbours: a value already reported does not come back" "$(python3 -I "$N/triage.py" neighbours "$T/sel-n.json" "$T/ver-n.json" "$T/view" "$T/inc-n.md" A doc.md "$T/seen-n")" 0

echo "== bob-lease.sh"
# the night's lease on bob, with a fake ssh that runs the command here (separate HOME)
mkdir -p "$T/bob-home" "$T/fbin"
printf '#!/usr/bin/env bash\nHOME="%s" bash -c "${@: -1}"\n' "$T/bob-home" > "$T/fbin/ssh"; chmod +x "$T/fbin/ssh"
PATH="$T/fbin:$PATH" "$N/bob-lease.sh" take 10 "night:1"
read -r end who < "$T/bob-home/.local/state/bail-bob"
[ "$who" = "night:1" ] && [ "$end" -gt "$(date +%s)" ] && ok "lease: set, with its end" || bad "lease: set ($end $who)"
PATH="$T/fbin:$PATH" "$N/bob-lease.sh" release "night:2"
[ -s "$T/bob-home/.local/state/bail-bob" ] && ok "lease: someone else's is not removed" || bad "lease: someone else's is not removed"
PATH="$T/fbin:$PATH" "$N/bob-lease.sh" release "night:1"
[ -e "$T/bob-home/.local/state/bail-bob" ] && bad "lease: released" || ok "lease: released"
LEASE_STEP=1 "$N/bob-lease.sh" wait 0 "http://127.0.0.1:9/v1" && bad "lease: wait fails without Ollama" || ok "lease: wait fails without Ollama"

echo "== tables.py (the hosts table, generated without a model)"
H="$T/hosts"; mkdir -p "$H/nixos/hosts/luna"
cat > "$H/dns.yaml" <<'YAML'
# a comment
- host: "luna"
  domain: "lab.example"
  ip:
  - "192.0.2.140"
  descr: "renamed: stella -> luna"
  aliases:
  - host: "ludotheque"
    domain: "lab.example"
    description: "legacy name"
- host: "luna"
  domain: "lab.example"
  ip: ["2001:db8:50:a::8c"]
- host: luna
  domain: ipmi.lab.example
  ip:
  - 192.0.2.6
YAML
printf 'dhcp4.lan:\n- mac: "aa"\n  ipaddr: "203.0.113.65"\n  hostname: "nas"\ndhcp6.lan: []\n' > "$H/dhcp.yaml"
echo '{ nixosConfigurations.luna = x; }' > "$H/nixos/flake.nix"
printf '  labo.dualHomed = {\n    octet = 140;\n  };\n' > "$H/nixos/hosts/luna/configuration.nix"
echo '{"devices":[{"name":"luna","class":"server","model":"X11SRA-F","gpus":[{"model":"GTX 1650","vram":"4 Go","passthrough":true}]}]}' > "$H/fleet.json"
printf '# doc\n\n<!-- auto:hotes début -->\n| Host | VLAN 10 | VLAN 50 | IPv6 | Machine | OS |\n|---|---|---|---|---|---|\n<!-- auto:hotes fin sha256=000000000000 -->\n\nluna is a host.\n' > "$H/doc.md"
printf '#!/usr/bin/env bash\necho "27.05.20261127.78cc855 (Axolotl)"\n' > "$H/read-os"; chmod +x "$H/read-os"
TH() { python3 -I "$N/tables.py" --doc "$H/doc.md" --dns "$H/dns.yaml" --dhcp "$H/dhcp.yaml" --nixos "$H/nixos" --fleet "$H/fleet.json" "$@"; }
out=$(TH --os-cmd "$H/read-os" --write 2>&1)
has "hotes: regenerated" "$out" "hotes: regenerated (1 hosts"
has "hotes: luna's row (nested list read, BMC left out)" "$(cat "$H/doc.md")" '| luna | .140 | .140 | `::8c` | X11SRA-F · GTX 1650 4 GB (passthrough) | NixOS 27.05 |'
is "hotes: without the live OS, the value is kept" "$(TH --write 2>&1)" "hotes: unchanged"
is "hotes: block intact" "$(python3 -I "$N/tables.py" --doc "$H/doc.md" --check)" "hotes: block intact"
sed -i 's/| luna | .140 |/| luna | .141 |/' "$H/doc.md"
python3 -I "$N/tables.py" --doc "$H/doc.md" --check >/dev/null; is "hotes: a hand edit is seen (code 3)" "$?" 3
python3 -I "$N/claims.py" "$H/doc.md" 1 20 "$H/claims.json" >/dev/null
claims=$(python3 -c 'import json,sys;print("\n".join(a["text"] for a in json.load(open(sys.argv[1]))))' "$H/claims.json")
nhas "claims: the generated block is not judged" "$claims" ".141"
nhas "claims: nor its markers" "$claims" "auto:hotes"
has "claims: the prose around it is" "$claims" "luna is a host."
printf -- '- host: &a "x"\n' > "$H/dns.yaml"
has "hotes: an unknown YAML form stops everything" "$(TH 2>&1)" "unsupported YAML form"

echo "== tables.py: the BMC table"
B="$T/bmc"; mkdir -p "$B/nixos"; echo '{ }' > "$B/nixos/flake.nix"
cat > "$B/dns.yaml" <<'YAML'
- host: "bob"
  domain: "ipmi.lab.example"
  ip: ["192.0.2.5"]
- host: "bob"
  domain: "ipmi.example.com"
  ip: ["192.0.2.5"]
- host: "eventreur"
  domain: "ipmi.lab.example"
  ip: ["192.0.2.7"]
YAML
printf 'dhcp4.lan: []\n' > "$B/dhcp.yaml"
echo '{"devices":[{"name":"bmc-bob","class":"bmc","model":"Supermicro X11SRA-RF","hostedBy":"bob"},{"name":"bmc-luna","class":"bmc","model":"Supermicro X11SRA-F","hostedBy":"luna"}]}' > "$B/fleet.json"
printf '# doc\n\n<!-- auto:bmc début -->\n| BMC | VLAN 10 | Board | Web UI |\n|---|---|---|---|\n| luna | .6 | Supermicro X11SRA-RF | x |\n<!-- auto:bmc fin sha256=000000000000 -->\n' > "$B/doc.md"
out=$(python3 -I "$N/tables.py" --doc "$B/doc.md" --dns "$B/dns.yaml" --dhcp "$B/dhcp.yaml" --nixos "$B/nixos" --fleet "$B/fleet.json" --write 2>&1)
has "bmc: regenerated" "$out" "bmc: regenerated (2 BMC"
has "bmc: bob's row (ipmi.lab.example, board from fleet.json)" "$(cat "$B/doc.md")" '| bob | .5 | Supermicro X11SRA-RF | `https://bob.ipmi.lab.example` |'
has "bmc: luna's board fixed by fleet.json, its address missing from the DNS shown" "$(cat "$B/doc.md")" '| luna | — | Supermicro X11SRA-F | — |'
has "bmc: an ipmi name with no BMC in fleet.json is reported" "$out" "in the DNS with no BMC in fleet.json: eventreur (.7)"
nhas "bmc: and not added to the table" "$(cat "$B/doc.md")" "eventreur"
is "bmc: block intact" "$(python3 -I "$N/tables.py" --doc "$B/doc.md" --check)" "bmc: block intact"

echo "== tables.py: the physical layout (fleet.json)"
P="$T/layout"; mkdir -p "$P/nixos"; echo '{ }' > "$P/nixos/flake.nix"
printf -- '- host: "x"\n  domain: "lab.example"\n  ip: ["198.18.10.1"]\n' > "$P/dns.yaml"
printf 'dhcp4.lan: []\n' > "$P/dhcp.yaml"
cat > "$P/fleet.json" <<'JSON'
{"devices":[
 {"name":"ups-01","class":"ups","model":"CyberPower OR700","location":"wall-rack","rackOrder":2,"spec":"700 VA | 1U"},
 {"name":"worker2","class":"sbc","model":"Raspberry Pi 5","location":"wall-rack","rackOrder":1,"spec":"arm64","power":"ups-01"},
 {"name":"bob","class":"server","model":"X11SRA-RF","location":"rolling-rack","rackOrder":1},
 {"name":"bmc-bob","class":"bmc","model":"X11SRA-RF","location":"rolling-rack","hostedBy":"bob"},
 {"name":"coquille","class":"vm","hostedBy":"bob"},
 {"name":"stray","class":"server","location":"rolling-rack"},
 {"name":"prises","class":"domotique","model":"Kasa","location":"not-racked","count":6},
 {"name":"aria","class":"sbc","model":"Raspberry Pi 4","location":"not-racked","spec":"2 Go"}
]}
JSON
{ printf '# doc\n\n'
  for b in baie-murale baie-roulante hors-baie hors-site; do
    printf '<!-- auto:%s début : test -->\n<!-- auto:%s fin sha256=000000000000 -->\n\n' "$b" "$b"
  done; } > "$P/doc.md"
TP() { python3 -I "$N/tables.py" --doc "$P/doc.md" --dns "$P/dns.yaml" --dhcp "$P/dhcp.yaml" --nixos "$P/nixos" --fleet "$P/fleet.json" "$@"; }
out=$(TP --write 2>&1)
has "layout: wall rack regenerated" "$out" "baie-murale: regenerated (2 devices"
has "layout: in stacking order, the UPS it is on" "$(grep -A3 'auto:baie-murale début' "$P/doc.md")" '| `worker2` | 1 | sbc | Raspberry Pi 5 | arm64 | ups-01 |'
has "layout: a | in a value does not break the table" "$(cat "$P/doc.md")" '| `ups-01` | 2 | ups | CyberPower OR700 | 700 VA / 1U | — |'
nhas "layout: no row for a BMC" "$(cat "$P/doc.md")" 'bmc-bob'
nhas "layout: nor for a VM" "$(cat "$P/doc.md")" 'coquille'
has "layout: a racked device with no order is said" "$out" "stray: in rolling-rack with no rackOrder"
has "layout: and comes last" "$(grep -A5 'auto:baie-roulante début' "$P/doc.md" | sed -n 5p)" '| `stray` | — | server |'
has "layout: a group reads ×N" "$(cat "$P/doc.md")" '| `prises` | domotique | Kasa ×6 | — |'
has "layout: off the racks, by name, French units in English" "$(grep -A3 'auto:hors-baie début' "$P/doc.md" | sed -n 4p)" '| `aria` | sbc | Raspberry Pi 4 | 2 GB |'
has "layout: an empty place keeps its block" "$out" "hors-site: unchanged (no device in fleet.json at off-site)"
is "layout: a second run changes nothing" "$(TP --write 2>&1)" "baie-murale: unchanged; baie-roulante: unchanged (stray: in rolling-rack with no rackOrder); hors-baie: unchanged; hors-site: unchanged (no device in fleet.json at off-site)"
has "layout: blocks intact" "$(python3 -I "$N/tables.py" --doc "$P/doc.md" --check)" "baie-murale: block intact; baie-roulante: block intact; hors-baie: block intact"

echo "== hardware.py (the machines' say on fleet.json)"
W="$T/hw"; mkdir -p "$W"
cat > "$W/read" <<'SH'
#!/usr/bin/env bash
# a fake labo-lire: <host> <command> [args…]
h=$1; shift
case "$h:$*" in
  srv:uname\ -m|pi:uname\ -m|vm1:uname\ -m) echo x86_64 ;;
  armsrv:uname\ -m) echo aarch64 ;;
  srv:cat\ /sys/class/dmi/id/board_vendor) echo Supermicro ;;
  srv:cat\ /sys/class/dmi/id/board_name) echo X11SRA-F ;;
  srv:lscpu) printf 'Architecture: x86_64\nCPU(s):  12\nModel name:  Intel(R) Xeon(R) W-2135 CPU @ 3.70GHz\n' ;;
  srv:cat\ /proc/meminfo) printf 'MemTotal:       49029912 kB\nMemFree: 1 kB\n' ;;
  srv:lsblk*) printf 'NAME="sda" SIZE="223.6G" MODEL="Example SA400S37240G" TYPE="disk"\nNAME="sr0" SIZE="1024M" MODEL="BD-RE" TYPE="rom"\nNAME="zram0" SIZE="2G" MODEL="" TYPE="disk"\nNAME="nvme0n1" SIZE="931.5G" MODEL="Example SNVS1000G" TYPE="disk"\n' ;;
  armsrv:cat\ /proc/device-tree/model) printf 'Raspberry Pi 5 Model B Rev 1.1\0' ;;
  armsrv:lscpu) printf 'CPU(s): 4\nModel name: Cortex-A76\n' ;;
  armsrv:cat\ /proc/meminfo) echo 'MemTotal: 4127472 kB' ;;
  armsrv:lsblk*) printf 'NAME="nvme0n1" SIZE="119.2G" MODEL="Patriot M.2 P320 128GB" TYPE="disk"\nNAME="mmcblk0" SIZE="29.5G" MODEL="" TYPE="disk"\n' ;;
  srv:upsc\ -l) echo u1 ;;
  srv:upsc\ u1@localhost) printf 'device.mfr: CPS\ndevice.model: LX1500GU\ndevice.serial: S1\nups.load: 9\n' ;;
  armsrv:upsc\ -l) echo q ;;
  armsrv:upsc\ q@localhost) printf 'device.model: UPS OR700\nups.model: UPS OR700\n' ;;
  vm1:*) echo "vm1 was asked: $*" >> "$(dirname "$0")/vm-asked"; echo x ;;
  off:*) echo "ssh: connect to host off port 22: No route to host" >&2; exit 255 ;;
  *) exit 1 ;;
esac
SH
chmod +x "$W/read"
cat > "$W/fleet.json" <<'JSON'
{"devices":[
 {"name":"srv","class":"server","iacDeclared":true,"model":"Supermicro X11SRA-F",
  "hardware":{"cpu":"Intel Xeon W-2135","cores":12,"memory":"47 GiB","disks":["Example SNVS1000G 931.5G","Example SA400S37240G 223.6G"]}},
 {"name":"armsrv","class":"sbc","iacDeclared":true,"model":"Raspberry Pi 5","spec":"arm64"},
 {"name":"off","class":"server","iacDeclared":true,"model":"X"},
 {"name":"vm1","class":"vm","iacDeclared":true,"hostedBy":"srv"},
 {"name":"sw","class":"switch","iacDeclared":false,"model":"GS348"}
]}
JSON
cp "$W/fleet.json" "$W/fleet.orig"
HW() { python3 -I "$N/hardware.py" --fleet "$W/fleet.json" --read-cmd "$W/read" "$@"; }
out=$(HW --propose "$W/prop.json"); rc=$?
is "hardware: nothing disagrees, exit 0" "$rc" 0
has "hardware: the summary" "$out" "hardware: 2 of 3 machines read; 8 agree, 6 undeclared, unverified: off; nothing disagrees; proposal: $W/prop.json"
nhas "hardware: srv agrees on everything (marks, clock, zram, optical drive, disk order)" "$out" "  srv:"
has "hardware: a Pi's « Rev » is not part of the model" "$out" "armsrv: cpu undeclared: fleet.json —, the machine Cortex-A76"
has "hardware: a silent host is unverified, not a failure" "$out" "off: unverified (no answer)"
[ -e "$W/vm-asked" ] && bad "hardware: a VM is not asked" || ok "hardware: a VM is not asked"
nhas "hardware: nor a switch" "$out" "  sw:"
is "hardware: fleet.json itself is never written" "$(cmp -s "$W/fleet.json" "$W/fleet.orig" && echo same)" same
is "hardware: the proposal fills the undeclared" "$(python3 -c 'import json,sys;d={x["name"]:x for x in json.load(open(sys.argv[1]))["devices"]};print(d["armsrv"]["hardware"])' "$W/prop.json")" "{'cpu': 'Cortex-A76', 'cores': 4, 'memory': '4 GiB', 'disks': ['Patriot M.2 P320 128GB 119.2G', 'SD/eMMC 29.5G']}"
sed -i 's/"Supermicro X11SRA-F"/"Supermicro X11SRA"/; s/"memory":"47 GiB"/"memory":"64 GiB"/; s/"spec":"arm64"/"spec":"x"/' "$W/fleet.json"
out=$(HW); rc=$?
is "hardware: a disagreement exits 1" "$rc" 1
has "hardware: X11SRA is not X11SRA-F (whole words)" "$out" "srv: model DISAGREES: fleet.json Supermicro X11SRA, the machine Supermicro X11SRA-F"
has "hardware: memory" "$out" "srv: memory DISAGREES: fleet.json 64 GiB, the machine 47 GiB"
has "hardware: an arm64 board not said arm64" "$out" "armsrv: arch DISAGREES: fleet.json not arm64, the machine aarch64"
has "hardware: the summary names them" "$out" "DISAGREES: srv model, srv memory, armsrv arch"
is "hardware: --only" "$(HW --only armsrv | head -1)" "hardware: 1 of 1 machines read; 1 agree, 5 undeclared; DISAGREES: armsrv arch"

echo "== hardware.py: the UPSes, through NUT"
cat > "$W/ups.json" <<'JSON'
{"devices":[
 {"name":"srv","class":"server","iacDeclared":true,"model":"Supermicro X11SRA-F"},
 {"name":"armsrv","class":"sbc","iacDeclared":true,"model":"Raspberry Pi 5","spec":"arm64"},
 {"name":"ups-big","class":"ups","model":"CyberPower LX1500GU","hardware":{"nut":"srv/u1","model":"LX1500GU","serial":"S1"}},
 {"name":"ups-a","class":"ups","model":"CyberPower OR700LCDRM1U"},
 {"name":"ups-b","class":"ups","model":"CyberPower OR700LCDRM1U"}
]}
JSON
HU() { python3 -I "$N/hardware.py" --fleet "$W/ups.json" --read-cmd "$W/read" "$@"; }
out=$(HU --propose "$W/ups-prop.json"); rc=$?
is "ups: a declared UPS that agrees, exit 0" "$rc" 0
nhas "ups: model and serial agree, nothing said of ups-big" "$out" "ups-big"
has "ups: « UPS OR700 » fits both OR700 units, a person says which" "$out" "armsrv/q: a UPS served by armsrv (UPS OR700) that no device claims: 2 devices could be it (ups-a, ups-b), a person says which"
python3 - "$W/ups.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["devices"][2]["hardware"]["serial"] = "S2"
d["devices"][3]["hardware"] = {"nut": "armsrv/q"}
json.dump(d, open(sys.argv[1], "w"))
PY
out=$(HU --propose "$W/ups-prop.json"); rc=$?
is "ups: a swapped UPS exits 1" "$rc" 1
has "ups: its serial disagrees" "$out" "ups-big: serial DISAGREES: fleet.json S2, the UPS S1"
has "ups: a UPS without a serial is unverified on it" "$out" "ups-a: serial unverified: fleet.json —, the UPS not reported by the UPS"
is "ups: what the UPS says goes to the private object, never to model" "$(python3 -c 'import json,sys;d={x["name"]:x for x in json.load(open(sys.argv[1]))["devices"]};print(d["ups-a"]["model"], d["ups-a"]["hardware"])' "$W/ups-prop.json")" "CyberPower OR700LCDRM1U {'nut': 'armsrv/q', 'model': 'UPS OR700'}"
python3 - "$W/ups.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["devices"][3]["hardware"] = {"nut": "gone/q"}
json.dump(d, open(sys.argv[1], "w"))
PY
has "ups: a UPS whose host serves nothing tonight is unverified" "$(HU)" "ups-a: nut unverified: fleet.json gone/q, the UPS no UPS served there tonight"

echo "== tables.py: the LAN reservations"
L="$T/lan"; mkdir -p "$L/nixos/hosts/bob"; echo '{ nixosConfigurations.bob = x; }' > "$L/nixos/flake.nix"
printf '  labo.dualHomed = {\n    octet = 129;\n  };\n' > "$L/nixos/hosts/bob/configuration.nix"
printf -- '- host: "x"\n  domain: "lab.example"\n  ip: ["198.18.10.1"]\n' > "$L/dns.yaml"
cat > "$L/dhcp.yaml" <<'YAML'
dhcp4.lan:
- mac: "02:00:00:00:00:01"
  cid: "imprimante"
  ipaddr: "203.0.113.193"
  hostname: "imprimante"
- mac: "02:00:00:00:00:01"
  cid: "dp750"
  ipaddr: "203.0.113.34"
- mac: "02:00:00:00:00:01"
  ipaddr: "203.0.113.129"
  descr: "bob"
- mac: "02:00:00:00:00:01"
  ipaddr: "203.0.113.131"
  descr: "worker1"
YAML
echo '{"devices":[]}' > "$L/fleet.json"
printf '# doc\n\n<!-- auto:lan début -->\n| Host | IP | MAC |\n|---|---|---|\n<!-- auto:lan fin sha256=000000000000 -->\n' > "$L/doc.md"
out=$(python3 -I "$N/tables.py" --doc "$L/doc.md" --dns "$L/dns.yaml" --dhcp "$L/dhcp.yaml" --nixos "$L/nixos" --fleet "$L/fleet.json" --write 2>&1)
has "lan: regenerated" "$out" "lan: regenerated (3 reservations"
d=$(cat "$L/doc.md")
has "lan: the name comes from hostname" "$d" '| imprimante | .193 | `02:00:00:00:00:01` |'
has "lan: else from cid, and the order is the addresses'" "$(grep -A1 '^|---' <<<"$d")" '| dp750 | .34 |'
has "lan: else from descr" "$d" '| worker1 | .131 |'
nhas "lan: a dual-homed host's VLAN 50 leg is in the hosts table, not here" "$d" "| bob |"

echo "== tables.py: the k3s nodes"
K="$T/nodes"; mkdir -p "$K/nixos"; echo '{ }' > "$K/nixos/flake.nix"
printf -- '- host: "x"\n  domain: "lab.example"\n  ip: ["198.18.10.1"]\n' > "$K/dns.yaml"; printf 'dhcp4.lan: []\n' > "$K/dhcp.yaml"
echo '{"devices":[{"name":"worker3","class":"vm","hostedBy":"bob"},{"name":"aws","class":"cloud-vm"}]}' > "$K/fleet.json"
cat > "$K/kubectl" <<'STUB'
#!/usr/bin/env bash
cat <<'JSON'
{"items":[
 {"metadata":{"name":"worker3","labels":{"kubernetes.io/arch":"amd64"}},"spec":{"unschedulable":true,"taints":[{"key":"node.kubernetes.io/unschedulable","effect":"NoSchedule"}]},
  "status":{"addresses":[{"type":"InternalIP","address":"192.0.2.133"}],"nodeInfo":{"kubeletVersion":"v1.37.2+k3s1"}}},
 {"metadata":{"name":"aws","labels":{"kubernetes.io/arch":"amd64","node-role.kubernetes.io/control-plane":"true","node-role.kubernetes.io/etcd":"true"}},
  "spec":{"taints":[{"key":"dedicated","value":"controlplane","effect":"NoSchedule"}]},
  "status":{"addresses":[{"type":"InternalIP","address":"198.51.100.7"}],"nodeInfo":{"kubeletVersion":"v1.37.2+k3s1"}}}
]}
JSON
STUB
chmod +x "$K/kubectl"
printf '#!/usr/bin/env bash\nexit 1\n' > "$K/kubectl-dead"; chmod +x "$K/kubectl-dead"
printf '# doc\n\n<!-- auto:noeuds début -->\n| Node | Role |\n|---|---|\n| `vieux` | agent |\n<!-- auto:noeuds fin sha256=000000000000 -->\n' > "$K/doc.md"
TK() { python3 -I "$N/tables.py" --doc "$K/doc.md" --dns "$K/dns.yaml" --dhcp "$K/dhcp.yaml" --nixos "$K/nixos" --fleet "$K/fleet.json" "$@"; }
out=$(TK --k8s-cmd "$K/kubectl-dead" --write 2>&1)
has "noeuds: cluster unreachable, table kept" "$out" "noeuds: unchanged (cluster unreachable, table kept)"
has "noeuds: nothing written without the cluster" "$(cat "$K/doc.md")" '| `vieux` | agent |'
out=$(TK --k8s-cmd "$K/kubectl" --write 2>&1)
has "noeuds: regenerated, a departed node removed" "$out" "removed: vieux"
d=$(cat "$K/doc.md")
has "noeuds: the control plane, its taint, cloud VM" "$d" '| `aws` | control-plane, etcd | `dedicated=controlplane:NoSchedule` | — | cloud VM | `198.51.100.7` | amd64 | v1.37.2+k3s1 |'
has "noeuds: a cordoned agent does not show its transient state" "$d" '| `worker3` | agent | — | — | VM on `bob` | `192.0.2.133` | amd64 | v1.37.2+k3s1 |'

echo "== placement.py: where the VMs are tonight (2026-12-13)"
P="$T/place"; mkdir -p "$P/nixos/hosts/hA" "$P/nixos/hosts/hB" "$P/nixos/hosts/pi"
echo '{ labo.vmHost.enable = true; }' > "$P/nixos/hosts/hA/configuration.nix"
echo '{ labo.vmHost = { enable = true; }; }' > "$P/nixos/hosts/hB/configuration.nix"
echo '{ # labo.vmHost is not for a Pi
}' > "$P/nixos/hosts/pi/configuration.nix"
cat > "$P/fleet.json" <<'J'
{"devices":[{"name":"roam1","class":"vm","movable":true},{"name":"roam2","class":"vm","movable":true},
 {"name":"game","class":"vm","hostedBy":"hA"},{"name":"hA","class":"server"}]}
J
cat > "$P/read" <<'STUB'
#!/usr/bin/env bash
# read <host> virsh list --all ; DEAD=<host> makes it silent
[ "$1" = "pi" ] && { echo "unexpected host pi" >&2; exit 9; }
[ "$1" = "${DEAD:-}" ] && exit 255
printf ' Id   Name    State\n----------------------\n'
case "$1" in
  hA) printf ' 1    roam1   running\n -    game    shut off\n -    roam2   shut off\n' ;;
  hB) printf ' 2    roam2   running\n 3    scratch running\n' ;;
esac
STUB
chmod +x "$P/read"
TP() { python3 -I "$N/placement.py" --fleet "$P/fleet.json" --nixos "$P/nixos" --out "$P/out.json" --read-cmd "$P/read"; }
out=$(TP); rc=$?
is "placement: a domain on two hosts is a problem" "$rc" 1
has "placement: named" "$out" "roam2 is defined on hA and hB"
has "placement: placed where it runs" "$(python3 -c "import json;print(json.load(open('$P/out.json'))['vms']['roam2']['host'])")" "hB"
has "placement: an unknown domain is said, not a problem" "$out" "not in fleet.json: scratch"
nhas "placement: only vmHosts are asked (a comment is not the option)" "$out" "pi"
sed -i 's/ -    roam2   shut off//' "$P/read"
out=$(TP); is "placement: all agree" "$?" 0
has "placement: the summary" "$out" "roam1 on hA, roam2 on hB"
out=$(DEAD=hB TP); rc=$?
is "placement: a silent host is no problem" "$rc" 0
has "placement: it is named" "$out" "silent: hB"
has "placement: its VMs keep their last place" "$(python3 -c "import json;print(json.load(open('$P/out.json'))['vms']['roam2']['host'])")" "hB"
sed -i 's/ 1    roam1   running/ 1    game    running/; s/ -    game    shut off//' "$P/read"
out=$(DEAD=hB TP); is "placement: a movable VM missing while a host is silent is not yet a problem" "$?" 0
out=$(TP); rc=$?
has "placement: a movable VM defined nowhere" "$out" "roam1 (movable) is defined on no vmHost"
sed -i 's/ 1    game    running/ 1    roam1   running/; s/ 2    roam2   running/ 2    roam2   running\n 4    game    running/' "$P/read"
sed -i 's/^  hA) printf .*/  hA) printf " 1    roam1   running\\n" ;;/' "$P/read"
out=$(TP); has "placement: a pinned VM off its host" "$out" "game runs on hB, fleet.json pins it to hA"
printf '#!/usr/bin/env bash\nexit 255\n' > "$P/dead"; chmod +x "$P/dead"
out=$(python3 -I "$N/placement.py" --fleet "$P/fleet.json" --nixos "$P/nixos" --out "$P/out.json" --read-cmd "$P/dead"); rc=$?
is "placement: nobody answered = not measured (code 2)" "$rc" 2

echo "== tables.py: a movable VM says where it was found"
echo '{"devices":[{"name":"worker3","class":"vm","movable":true},{"name":"aws","class":"cloud-vm"}]}' > "$K/fleet.json"
echo '{"vms":{"worker3":{"host":"stella","state":"running"}}}' > "$K/placement.json"
TK --k8s-cmd "$K/kubectl" --placement "$K/placement.json" --write >/dev/null 2>&1
has "noeuds: movable, on its measured host" "$(cat "$K/doc.md")" '| `worker3` | agent | — | — | VM, movable · on `stella` |'
TK --k8s-cmd "$K/kubectl" --write >/dev/null 2>&1
has "noeuds: movable, no measurement, no guess" "$(cat "$K/doc.md")" '| `worker3` | agent | — | — | VM, movable |'

echo "== paths.py (the delta's words: what a commit can change in the document)"
R="$T/paths"; git init -q -b cp-1 "$R"
g() { git -C "$R" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$R/apps/frigate" "$R/hosts/bob" "$R/scripts/tests" "$R/.github/workflows"
printf 'spec:\n  replicas: 1\n  containers:\n    - name: frigate\n      image: ghcr.io/blakeblackshear/frigate:0.16.1\n' > "$R/apps/frigate/deployment.yaml"
printf '{ ... }:\n{\n  # the console\n  networking.hostName = "bob";\n  virtualisation.oci-containers.containers.x.image = "nginx:1.27";\n}\n' > "$R/hosts/bob/configuration.nix"
printf 'memoryLimit: 14g\n' > "$R/apps/frigate/values.yaml"
echo "# readme" > "$R/README.md"; echo '{}' > "$R/flake.lock"; echo 'x' > "$R/scripts/tests/vm-move-test.sh"
echo 'on: push' > "$R/.github/workflows/check.yml"; echo 'old' > "$R/apps/frigate/retired.yaml"
g add -A; g commit -qm base; A0=$(git -C "$R" rev-parse HEAD)
sed -i 's/0.16.1/0.16.2/' "$R/apps/frigate/deployment.yaml"                       # Renovate
sed -i 's/# the console/# the console, since the split/; s/nginx:1.27/nginx:1.28/' "$R/hosts/bob/configuration.nix"  # comment + image
sed -i 's/14g/16g/' "$R/apps/frigate/values.yaml"                                   # a real fact
echo "# readme 2" > "$R/README.md"; echo '{"a":1}' > "$R/flake.lock"; echo y > "$R/scripts/tests/vm-move-test.sh"
echo 'on: pull_request' > "$R/.github/workflows/check.yml"
git -C "$R" rm -q apps/frigate/retired.yaml; mkdir -p "$R/hosts/robin"; echo '{ }' > "$R/hosts/robin/default.nix"
g add -A; g commit -qm evening; A1=$(git -C "$R" rev-parse HEAD)
out=$(python3 -I "$N/paths.py" "$R" "$A0" "$A1" 2>"$T/paths.err"); err=$(cat "$T/paths.err")
is "paths: a real change and the files' existence keep their words" \
   "$(sort <<<"$out" | paste -sd' ')" "apps/frigate/retired.yaml apps/frigate/values.yaml hosts/robin/default.nix"
has "paths: Renovate's tag bump is dropped, and says why" "$err" "dropped apps/frigate/deployment.yaml (image or comment only)"
has "paths: comment + Nix image, dropped" "$err" "dropped hosts/bob/configuration.nix (image or comment only)"
for f in README.md flake.lock scripts/tests/vm-move-test.sh .github/workflows/check.yml; do
  has "paths: $f dropped by its path" "$err" "dropped $f (path)"
done
sed -i 's/networking.hostName = "bob"/networking.hostName = "bobby"/' "$R/hosts/bob/configuration.nix"
g commit -qam "a real rename"; A2=$(git -C "$R" rev-parse HEAD)
is "paths: a real line in the same file keeps it" "$(python3 -I "$N/paths.py" "$R" "$A1" "$A2" 2>/dev/null)" "hosts/bob/configuration.nix"
python3 -I "$N/paths.py" "$R" "$A0" 0000000 >/dev/null 2>&1
is "paths: an unreadable diff fails (the driver falls back to all the files)" "$?" 1
echo "== tables.py: an inline value (auto:k3s, from pins.nix)"
V="$T/val"; mkdir -p "$V"
printf '{\n  k3s = {\n    version = "1.38.0+k3s1";\n    sha256 = { };\n  };\n  nvidia = { version = "595.1"; };\n}\n' > "$V/pins.nix"
printf 'All ten nodes run **k3s <!-- auto:k3s début : nixos-iac pins.nix, chaque nuit -->1.37.2+k3s1<!-- auto:k3s fin sha256=000000000000 -->** — one version.\n' > "$V/doc.md"
out=$(python3 -I "$N/tables.py" --doc "$V/doc.md" --pins "$V/pins.nix" --write 2>&1)
has "k3s: the new pin replaces the old one, and says so" "$out" "k3s: regenerated (1.37.2+k3s1 → 1.38.0+k3s1)"
has "k3s: the sentence stays a sentence (no line break)" "$(cat "$V/doc.md")" '**k3s <!-- auto:k3s début : nixos-iac pins.nix, chaque nuit -->1.38.0+k3s1<!-- auto:k3s fin sha256='
nhas "k3s: not nvidia's version" "$(cat "$V/doc.md")" "595.1"
is "k3s: a single line, always" "$(wc -l < "$V/doc.md")" 1
is "k3s: the inline block passes --check" "$(python3 -I "$N/tables.py" --doc "$V/doc.md" --check >/dev/null; echo $?)" 0
out=$(python3 -I "$N/tables.py" --doc "$V/doc.md" --pins "$V/pins.nix" --write 2>&1)
is "k3s: the next night, unchanged" "$out" "k3s: unchanged"
cp "$V/doc.md" "$V/before.md"
out=$(python3 -I "$N/tables.py" --doc "$V/doc.md" --pins "$V/absent.nix" --write 2>&1)
has "k3s: without pins.nix, the written value is kept" "$out" "k3s: unchanged (pins.nix unreadable"
is "k3s: and the document did not move" "$(cmp -s "$V/doc.md" "$V/before.md"; echo $?)" 0
sed -i 's/1.38.0+k3s1<!--/1.38.9+k3s1<!--/' "$V/doc.md"
is "k3s: a hand edit is seen by --check" "$(python3 -I "$N/tables.py" --doc "$V/doc.md" --check >/dev/null; echo $?)" 3

echo "== tables.py: the Cronicle events (k3s-iac cronicle/evenements)"
C="$T/cronicle"; mkdir -p "$C/nixos" "$C/ev"; echo '{ }' > "$C/nixos/flake.nix"
printf -- '- host: "x"\n  domain: "lab.example"\n  ip: ["198.18.10.1"]\n' > "$C/dns.yaml"; printf 'dhcp4.lan: []\n' > "$C/dhcp.yaml"
echo '{"devices":[]}' > "$C/fleet.json"
cat > "$C/ev/a.yaml" <<'YAML'
# Événement Cronicle. LA SOURCE EST ICI
id: ev1
title: "Nightly Diagram Sync"
category: "Diagram pipeline"
enabled: 1
timing:
  hours:
  - 4
  minutes:
  - 45
timezone: "America/Toronto"
plugin: shellplug
chain: ev2
notes: |-
  Kuma push monitor 57.
  # not a comment: text
params:
  script: |
    #!/bin/sh
    # a comment of the script
    ssh -i /keys/x -o BatchMode=yes \
      ludorl82@coquille.lab.example true | tee /dev/null
  annotate: 0
YAML
cat > "$C/ev/b.yaml" <<'YAML'
id: ev2
title: "Architecture Refresh (prod)"
category: "Diagram pipeline"
enabled: 1
timing: false
plugin: shellplug
params:
  script: "kubectl create job x --from=cronjob/x -n y\n"
YAML
cat > "$C/ev/c.yaml" <<'YAML'
id: ev3
title: "Kuma Backup"
category: Backups
enabled: 1
timing:
  weekdays:
  - 0
  hours:
  - 7
  minutes:
  - 0
timezone: UTC
plugin: shellplug
notes: "Kuma 30 \"backup\" été"
params:
  script: "kubectl create job k --from=cronjob/kuma-backup -n kuma\n"
YAML
cat > "$C/ev/d.yaml" <<'YAML'
id: ev4
title: "Plex Watchdog (nas)"
category: "Runs elsewhere"
enabled: 0
plugin: shellplug
params:
  script: |-
    #!/bin/sh
    echo "Placeholder only -- actual schedule: cron on the NAS"
YAML
printf '# doc\n\n<!-- auto:cronicle début -->\n| Event | Category | When | Runs | Then | Kuma |\n|---|---|---|---|---|---|\n<!-- auto:cronicle fin sha256=000000000000 -->\n' > "$C/doc.md"
TC() { python3 -I "$N/tables.py" --doc "$C/doc.md" --dns "$C/dns.yaml" --dhcp "$C/dhcp.yaml" --nixos "$C/nixos" --fleet "$C/fleet.json" "$@"; }
out=$(TC --write 2>&1)
has "cronicle: without --cronicle, the table is kept" "$out" "cronicle: unchanged (--cronicle missing"
out=$(TC --cronicle "$C/ev" --write 2>&1)
has "cronicle: regenerated" "$out" "cronicle: regenerated (4 events"
d=$(cat "$C/doc.md")
has "cronicle: ssh to coquille (continued line), the chained one named, the probe from the notes" "$d" '| Nightly Diagram Sync | Diagram pipeline | daily 04:45 | ssh → `coquille` | Architecture Refresh (prod) | 57 |'
has "cronicle: on demand, a k3s Job" "$d" '| Architecture Refresh (prod) | Diagram pipeline | on demand | k3s Job | — | — |'
has "cronicle: weekday, non-local time zone shown, JSON string decoded" "$d" '| Kuma Backup | Backups | Sun 07:00 UTC | k3s Job | — | 30 |'
has "cronicle: disabled, last, a mere reminder" "$(tail -2 <<<"$d" | head -1)" '| Plex Watchdog (nas) | Runs elsewhere | disabled | elsewhere (placeholder) | — | — |'
is "cronicle: block intact" "$(python3 -I "$N/tables.py" --doc "$C/doc.md" --check)" "cronicle: block intact"
printf 'id: ev5\ntitle: &anchor "x"\n' > "$C/ev/e.yaml"
TC --cronicle "$C/ev" --write >/dev/null 2>&1; is "cronicle: a non-canonical form stops everything (code 1)" "$?" 1
has "cronicle: and the written table stays" "$(cat "$C/doc.md")" "| Kuma Backup |"

printf '\n\033[1m%s passed, %s failed\033[0m\n' "$pass" "$failed"
[ "$failed" = 0 ]
