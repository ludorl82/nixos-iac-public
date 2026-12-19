#!/usr/bin/env bash
# Offline tests of the night's three tiers (scripts/night/tiers.py, casefile.py):
# a fake qwen4 (HTTP), no real model. Each case names what it protects.
#
#   ./tiers-test.sh
set -uo pipefail
N="$(cd "$(dirname "${BASH_SOURCE[0]}")/../night" && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/tiers-test.XXXXXX"); trap 'kill "${SRV:-}" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; failed=0
ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; failed=$((failed+1)); }
is()  { [ "$2" = "$3" ] && ok "$1" || { bad "$1"; printf '       wanted [%s] got [%s]\n' "$3" "$2"; }; }
has() { grep -qF -- "$3" <<<"$2" && ok "$1" || { bad "$1"; printf '       wanted [%s] in [%s]\n' "$3" "${2:0:300}"; }; }
J() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print($2)" "$1"; }

# --- a world: two proof repos (git, like the real ones) and a document ---
V="$T/view"; mkdir -p "$V/labo" "$V/nixos-iac/hosts/bob" "$V/nixos-iac/modules" "$V/k3s-iac/apps"
cat > "$V/nixos-iac/hosts/bob/configuration.nix" <<'NIX'
{ ... }: {
  networking.hostName = "bob";
  services.llama.port = 11434;
  services.nut.cp-1 = true;
}
NIX
echo '  ports = [ "2222:22" ];' > "$V/nixos-iac/modules/console.nix"
echo 'replicas: 2   # cloudflared, two nodes' > "$V/k3s-iac/apps/cloudflared.yaml"
for d in nixos-iac k3s-iac; do git -C "$V/$d" init -q && git -C "$V/$d" add -A && git -C "$V/$d" -c user.email=t@t -c user.name=t commit -qm i; done
echo "# doc" > "$V/labo/doc.md"; D="$V/labo/doc.md"

claim() { # claim <num> <text> <rotation>
  python3 -c "import json,sys; print(json.dumps({'num':int(sys.argv[1]),'lines':sys.argv[1],'text':sys.argv[2],'seen':sys.argv[2],'rotation':sys.argv[3]=='1'}))" "$1" "$2" "$3"
}
# the claims stay French: they stand for lines of the French documents the night judges
A1=$(claim 1 'llama-server écoute sur `11434`' 1)
A2=$(claim 2 'la console expose `2222`' 1)
A3=$(claim 3 'cloudflared a `2` réplicas' 0)         # delta: never renewed without a model
A4=$(claim 4 'bob est le maître NUT' 1)
echo "[$A1,$A2,$A3,$A4]" > "$T/sel.json"
export NIGHT_TODAY=2026-12-12

echo "== tier 1: mechanical"
cat > "$T/memory.json" <<'JSON'
{}
JSON
python3 - "$T" <<'PY'
import hashlib, json, re, sys
T = sys.argv[1]
sel = json.load(open(f"{T}/sel.json"))
key = lambda a: hashlib.sha256(re.sub(r"\s+", " ", a["text"]).strip().encode()).hexdigest()[:16]
P = lambda d, c, e: {"repo": d, "path": c, "excerpt": e}
mem = {
  key(sel[0]): {"date": "2026-12-05", "proofs": [P("nixos-iac", "hosts/bob/configuration.nix", "services.llama.port = 11434;")]},
  key(sel[1]): {"date": "2026-12-05", "proofs": [P("nixos-iac", "modules/console.nix", 'ports = [ "2200:22" ];')]},   # the excerpt has changed
  key(sel[2]): {"date": "2026-12-05", "proofs": [P("k3s-iac", "apps/cloudflared.yaml", "replicas: 2")]},
  key(sel[3]): {"date": "2026-10-01", "proofs": [P("nixos-iac", "hosts/bob/configuration.nix", "services.nut.cp-1 = true;")]},   # too old
}
json.dump(mem, open(f"{T}/memory.json", "w"))
PY
out=$(python3 -I "$N/tiers.py" mechanical "$T/sel.json" "$T/memory.json" "$V" "$D" "$T/v.json" "$T/rest.json" "$T/m.json")
is "1 renewed out of 4 (one live proof)" "$out" "1 1"
is "the renewed one is #1" "$(J "$T/m.json" "[a['num'] for a in d]")" "[1]"
is "left: 2 (excerpt changed), 3 (delta), 4 (too old)" "$(J "$T/rest.json" "[a['num'] for a in d]")" "[2, 3, 4]"
has "the renewed verdict says it is mechanical" "$(J "$T/v.json" "d['1']['note']")" "checked mechanically"
is "and it keeps its proofs for tomorrow" "$(J "$T/v.json" "len(d['1']['proofs'])")" "1"
out=$(NIGHT_TODAY=2026-12-30 python3 -I "$N/tiers.py" mechanical "$T/sel.json" "$T/memory.json" "$V" "$D" "$T/v.json" "$T/rest.json" "$T/m.json")
is "beyond NIGHT_TTL_DAYS (21 days), nothing is renewed any more: the safety net" "$out" "0 0"
python3 - "$T" <<'PY'
import hashlib, json, re, sys
T = sys.argv[1]; sel = json.load(open(f"{T}/sel.json"))
key = lambda a: hashlib.sha256(re.sub(r"\s+", " ", a["text"]).strip().encode()).hexdigest()[:16]
mem = json.load(open(f"{T}/memory.json"))
# claim 1 now asserts a value its proof does not carry
sel[0]["text"] = sel[0]["seen"] = "llama-server écoute sur `11434` et `9999`"
json.dump(sel, open(f"{T}/sel2.json", "w"))
mem[key(sel[0])] = mem[key(json.load(open(f"{T}/sel.json"))[0])]
json.dump(mem, open(f"{T}/memory2.json", "w"))
PY
out=$(python3 -I "$N/tiers.py" mechanical "$T/sel2.json" "$T/memory2.json" "$V" "$D" "$T/v2.json" "$T/rest2.json" "$T/m2.json")
is "a CHANGED claim (new value 9999) is not renewed by an old proof" "$out" "0 0"

echo "== proof memory"
echo '{"1":{"status":"confirmed","repo":"nixos-iac","path":"modules/console.nix","excerpt":"x","proofs":[{"repo":"nixos-iac","path":"modules/console.nix","excerpt":"ports = [ \"2222:22\" ];"}]},
 "2":{"status":"contradicted"}, "3":{"status":"confirmed","mechanical":true,"proofs":[{"repo":"a","path":"b","excerpt":"c"}]}}' > "$T/vv.json"
python3 - "$T" <<'PY'
import hashlib, json, re, sys
T = sys.argv[1]; sel = json.load(open(f"{T}/sel.json"))
key = lambda a: hashlib.sha256(re.sub(r"\s+", " ", a["text"]).strip().encode()).hexdigest()[:16]
mem = {key(sel[1]): {"date": "2026-12-05", "proofs": []}, key(sel[2]): {"date": "2026-12-01", "proofs": [{"repo": "a", "path": "b", "excerpt": "c"}]}}
json.dump(mem, open(f"{T}/mem3.json", "w"))
PY
out=$(python3 -I "$N/tiers.py" memorize "$T/mem3.json" "$T/vv.json" "$V" "$T/sel.json")
is "1 kept (the « contradicted » without a proof is forgotten, the mechanical one ignored)" "${out%% *}" "1"
python3 - "$T" <<'PY'
import hashlib, json, re, sys
T = sys.argv[1]; sel = json.load(open(f"{T}/sel.json")); m = json.load(open(f"{T}/mem3.json"))
key = lambda a: hashlib.sha256(re.sub(r"\s+", " ", a["text"]).strip().encode()).hexdigest()[:16]
print("mem:", key(sel[0]) in m, key(sel[1]) in m, m[key(sel[2])]["date"])
PY
has "#1 is in the memory, #2 is not; the mechanically renewed one KEEPS its date (the TTL counts a model's last judgement)" "$(python3 - "$T" <<'PY'
import hashlib, json, re, sys
T = sys.argv[1]; sel = json.load(open(f"{T}/sel.json")); m = json.load(open(f"{T}/mem3.json"))
key = lambda a: hashlib.sha256(re.sub(r"\s+", " ", a["text"]).strip().encode()).hexdigest()[:16]
print("mem:", key(sel[0]) in m, key(sel[1]) in m, m[key(sel[2])]["date"])
PY
)" "mem: True False 2026-12-01"

echo "== tier 1: the « unverifiable » and the « contradicted » too"
B1=$(claim 11 'le nœud foobarbaz expose le port `7777`' 1)
B2=$(claim 12 'la console expose `2200`' 1)
echo "[$B1,$B2]" > "$T/selb.json"
cat > "$T/vb.json" <<'JSON'
{"11":{"status":"unverifiable","note":"nothing"},
 "12":{"status":"contradicted","repo":"nixos-iac","path":"modules/console.nix","excerpt":"ports = [ \"2222:22\" ];","note":"it is 2222","proofs":[{"repo":"nixos-iac","path":"modules/console.nix","excerpt":"ports = [ \"2222:22\" ];"}]}}
JSON
echo '{}' > "$T/memb.json"
out=$(python3 -I "$N/tiers.py" memorize "$T/memb.json" "$T/vb.json" "$V" "$T/selb.json")
is "the memory keeps the « unverifiable » (with its fingerprint) and the « contradicted » (with its proofs)" "$out" "2 2"
echo '{}' > "$T/vb2.json"
out=$(python3 -I "$N/tiers.py" mechanical "$T/selb.json" "$T/memb.json" "$V" "$D" "$T/vb2.json" "$T/rb.json" "$T/mb.json")
is "both are renewed without a model" "$out" "2 2"
is "the « unverifiable » is among the judged, the « contradicted » is NOT (already in Opus's queue)" "$(J "$T/mb.json" "[a['num'] for a in d]")" "[11]"
is "their statuses are kept" "$(J "$T/vb2.json" "[d['11']['status'], d['12']['status']]")" "['unverifiable', 'contradicted']"
echo 'the node foobarbaz has arrived' > "$V/k3s-iac/apps/new.txt"; git -C "$V/k3s-iac" add -A; git -C "$V/k3s-iac" -c user.email=t@t -c user.name=t commit -qm n
echo '{}' > "$T/vb3.json"
out=$(python3 -I "$N/tiers.py" mechanical "$T/selb.json" "$T/memb.json" "$V" "$D" "$T/vb3.json" "$T/rb3.json" "$T/mb3.json")
is "a NEW file that names foobarbaz: the « unverifiable » goes back to the model, the « contradicted » stays renewed" "$(J "$T/rb3.json" "[a['num'] for a in d]") $out" "[11] 1 1"
sed -i 's/ports = \[ "2222:22" \];/ports = [ "3333:22" ];/' "$V/nixos-iac/modules/console.nix"
echo '{}' > "$T/vb4.json"
out=$(python3 -I "$N/tiers.py" mechanical "$T/selb.json" "$T/memb.json" "$V" "$D" "$T/vb4.json" "$T/rb4.json" "$T/mb4.json")
is "the « contradicted »'s proof has gone from the file: it goes back to the model" "$(J "$T/rb4.json" "[a['num'] for a in d]")" "[11, 12]"
sed -i 's/ports = \[ "3333:22" \];/ports = [ "2222:22" ];/' "$V/nixos-iac/modules/console.nix"

echo "== tier 2: the grouped shot, fake qwen4"
cat > "$T/srv.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
mode = sys.argv[2]
REP = {"verdicts": [
  {"num": 1, "status": "confirmed", "repo": "nixos-iac", "path": "hosts/bob/configuration.nix", "excerpt": "services.llama.port = 11434;", "proofs": [], "note": "ok"},
  {"num": 2, "status": "confirmed", "repo": "nixos-iac", "path": "modules/console.nix", "excerpt": 'ports = [ "2200:22" ];', "proofs": [], "note": "invented excerpt"},
  {"num": 3, "status": "contradicted", "repo": "k3s-iac", "path": "apps/cloudflared.yaml", "excerpt": "replicas: 2", "proofs": [], "note": "wrong"},
  {"num": 4, "status": "confirmed", "repo": "nixos-iac", "path": "hosts/bob/configuration.nix", "excerpt": "services.nut.cp-1 = true;", "proofs": [], "note": "ok"}]}
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if mode == "down":
            self.send_response(500); self.end_headers(); return
        body = json.dumps({"choices": [{"message": {"content": json.dumps(REP)}}]}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 "$T/srv.py" 18431 ok & SRV=$!; sleep 0.5
echo '{}' > "$T/vg.json"
out=$(python3 -I "$N/tiers.py" grouped "$T/sel.json" "$V" "$D" "$T/vg.json" "$T/rg.json" "http://127.0.0.1:18431/v1" qwen4 2>/dev/null)
is "2 « confirmed » accepted (1 and 4), 1 refused by the guard (2: invented excerpt)" "$out" "2 1"
is "left for the loop: 2 (refused), 3 (a « contradicted » from the shot: never a verdict)" "$(J "$T/rg.json" "[a['num'] for a in d]")" "[2, 3]"
is "only the proven « confirmed » are written" "$(J "$T/vg.json" "sorted(d)")" "['1', '4']"
is "and they keep their proof for tomorrow's tier 1" "$(J "$T/vg.json" "len(d['1']['proofs'])")" "1"
kill $SRV; python3 "$T/srv.py" 18432 down & SRV=$!; sleep 0.5
echo '{}' > "$T/vp.json"
out=$(python3 -I "$N/tiers.py" grouped "$T/sel.json" "$V" "$D" "$T/vp.json" "$T/rp.json" "http://127.0.0.1:18432/v1" qwen4 2>/dev/null)
is "bob down: 0 accepted, and the WHOLE batch goes back to the loop (as before the tiers)" "$out" "0 0"
is "the whole batch remains" "$(J "$T/rp.json" "len(d)")" "4"

echo "== casefile.py"
python3 -I "$N/casefile.py" "$V" "$T/sel.json" 100000 "$T/casefile.txt" >/dev/null
has "the casefile holds the host's line, numbered" "$(cat "$T/casefile.txt")" "3:   services.llama.port = 11434;"
has "and the replicas one (another repo)" "$(cat "$T/casefile.txt")" "=== k3s-iac/apps/cloudflared.yaml"
python3 -I "$N/casefile.py" "$V" "$T/sel.json" 100 "$T/casefile2.txt" >/dev/null
is "the budget is kept" "$([ "$(wc -c < "$T/casefile2.txt")" -le 100 ] && echo yes)" "yes"

printf '\n\033[1m%s passed, %s failed\033[0m\n' "$pass" "$failed"
[ "$failed" = 0 ]
