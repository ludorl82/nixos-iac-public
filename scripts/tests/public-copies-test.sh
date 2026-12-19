#!/usr/bin/env bash
# Tests of public-copies.sh, public-copies-qwen.py and public-copies-audit.sh
# (2026-12-11): the nightly publication of the public copies, reviewed by qwen4
# before, by Opus after. Nothing leaves the machine: private and public repos are
# local, a fake qwen4 (local HTTP server), a fake `claude`.
#
# What must hold:
#   * nothing changed -> nothing republished, green probe;
#   * an innocent change -> published, exactly the reviewed tree, and its diff kept
#     for the Sunday audit;
#   * a change qwen4 flags -> the repo is NOT published (the others are), the
#     refusal is kept (diff + verdict) and the probe turns red;
#   * the same passage, accepted by Opus (acceptes.json) -> published the next night;
#   * qwen4 down or answering garbage -> REFUSED, never published;
#   * PUBLIC_COPIES_PUSH=0 -> nothing is pushed;
#   * the audit: a leak -> red; a false alarm is accepted only if its key appears
#     in a refusal; an unreadable verdict -> red, never "nothing".
# The expected Kuma messages ("inchangé", "REFUSÉ par qwen4"…) are French on purpose.
set -uo pipefail
S="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/public-copies-test.XXXXXX")
pass=0; failed=0
ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; failed=$((failed+1)); }
has() { grep -qF -- "$3" <<<"$2" && ok "$1" || { bad "$1"; printf "       wanted [%s] in:\n%s\n" "$3" "$2" | tail -25; }; }
REPOS=$(sed -n 's/^REPOS=(\(.*\))$/\1/p' "$S/publish-snapshots.sh")

# ---- a fake qwen4: flags every line containing SECRET-TEST; "panne" (down) = garbage
cat > "$ROOT/qwen.py" <<'PY'
import json, re, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
mode = lambda: open(sys.argv[1]).read().strip()
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b'{"data":[{"id":"qwen4"}]}')
    def do_POST(self):
        corps = json.loads(self.rfile.read(int(self.headers["content-length"])))
        texte = corps["messages"][0]["content"]
        if mode() == "panne":
            rep = "I do not know"
        else:
            ps = [{"file": "x", "excerpt": l[1:], "reason": "secret : test"}
                  for l in texte.split("\n") if l.startswith("+") and "SECRET-TEST" in l]
            rep = json.dumps({"sensitive": bool(ps), "passages": ps})
        out = json.dumps({"choices": [{"message": {"content": rep}}]}).encode()
        self.send_response(200); self.send_header("content-type", "application/json"); self.end_headers()
        self.wfile.write(out)
s = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[2], "w").write(str(s.server_port))
s.serve_forever()
PY
echo normal > "$ROOT/mode"
python3 "$ROOT/qwen.py" "$ROOT/mode" "$ROOT/port" & QPID=$!
trap 'kill $QPID 2>/dev/null; rm -rf "$ROOT"' EXIT
for _ in $(seq 50); do [ -s "$ROOT/port" ] && break; sleep 0.1; done

# ---- private repos (bare, "GitHub") with a stub sanitizer, and their public copies
mkdir -p "$ROOT/gh" "$ROOT/pub" "$ROOT/w"
for r in $REPOS; do
  git init -q --bare "$ROOT/gh/$r.git"
  w="$ROOT/w/$r"; git init -q "$w"; git -C "$w" config user.email t@t; git -C "$w" config user.name t
  mkdir -p "$w/scripts"
  printf '#!/usr/bin/env bash\nmkdir -p "$1"; cd "$(dirname "$0")/.." && cp README.md "$1/"\n' > "$w/scripts/sanitize-public.sh"
  chmod +x "$w/scripts/sanitize-public.sh"
  echo "content of $r" > "$w/README.md"
  git -C "$w" add -A; git -C "$w" commit -qm base; git -C "$w" branch -M cp-1
  git -C "$w" remote add origin "$ROOT/gh/$r.git"; git -C "$w" push -q origin cp-1 2>/dev/null
  git -C "$ROOT/gh/$r.git" symbolic-ref HEAD refs/heads/cp-1
  # today's public copy = the same README
  git init -q --bare "$ROOT/pub/$r-public.git"; git -C "$ROOT/pub/$r-public.git" symbolic-ref HEAD refs/heads/main
  p="$ROOT/w/$r-public"; mkdir -p "$p"; cp "$w/README.md" "$p/"
  ( cd "$p" && git init -q -b main && git add -A && git -c user.email=t@t -c user.name=t commit -qm pub && git push -q "$ROOT/pub/$r-public.git" main )
done
commit() { # commit <repo> <line added to the README>
  echo "$2" >> "$ROOT/w/$1/README.md"
  git -C "$ROOT/w/$1" commit -qam "$2"; git -C "$ROOT/w/$1" push -q origin cp-1 2>/dev/null; }
published() { git -C "$ROOT/pub/$1-public.git" show main:README.md 2>/dev/null; }

QPORT=$(cat "$ROOT/port")
export GH_BASE="file://$ROOT/gh" PUBLISH_CLONE_BASE="file://$ROOT/pub" PUBLISH_PUSH_BASE="$ROOT/pub" \
  PUBLIC_COPIES_STATE="$ROOT/state" BOB_V1="http://127.0.0.1:$QPORT/v1" \
  LEASE_BOB_CMD=true KUMA_PUSH_URL="" HOME="$ROOT/home"
mkdir -p "$HOME"
run() { bash "$S/public-copies.sh" 2>&1; }

echo "== public-copies.sh"
out=$(run); rc=$?
has "nothing changed: everything is \"inchangé\"" "$out" "nixos-iac: inchangé"
[ "$rc" = 0 ] && ok "...and the night is green" || bad "...and the night is green (rc=$rc)"

commit nixos-iac "an innocent line"
commit k3s-iac "password SECRET-TEST"
out=$(run); rc=$?
has "an innocent change is reviewed" "$out" "nixos-iac: relu, 1 ligne(s)"
has "...and published" "$(published nixos-iac)" "an innocent line"
[ -s "$ROOT/state/publies/$(date +%F)-nixos-iac.diff" ] && ok "...and its diff is kept for the audit" || bad "...and its diff is kept for the audit"
has "a flagged passage: the repo is REFUSED" "$out" "k3s-iac: REFUSÉ par qwen4"
grep -q SECRET-TEST <<<"$(published k3s-iac)" && bad "...and NOT published" || ok "...and NOT published"
[ -s "$ROOT/state/refus/$(date +%F)-k3s-iac.json" ] && ok "...the refusal is kept (verdict + diff)" || bad "...the refusal is kept"
[ "$rc" = 1 ] && ok "...and the night is red" || bad "...and the night is red (rc=$rc)"

key=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["passages"][0]["cle"])' "$ROOT/state/refus/$(date +%F)-k3s-iac.json")
echo "[\"$key\"]" > "$ROOT/state/acceptes.json"
out=$(run); rc=$?
has "accepted by Opus: published the next night" "$(published k3s-iac)" "SECRET-TEST"
has "...and nixos-iac, already published, is unchanged" "$out" "nixos-iac: inchangé"

commit aws-iac "one more line"
echo panne > "$ROOT/mode"
out=$(run); rc=$?
has "qwen4 down: REFUSED" "$out" "aws-iac: REFUSÉ par qwen4 (qwen4 n'a pas rendu de verdict valide"
grep -q "one more line" <<<"$(published aws-iac)" && bad "...and nothing published" || ok "...and nothing published"
echo normal > "$ROOT/mode"

out=$(PUBLIC_COPIES_PUSH=0 run); rc=$?
has "PUBLIC_COPIES_PUSH=0: approved, not pushed" "$out" "approved, not pushed: aws-iac"
grep -q "one more line" <<<"$(published aws-iac)" && bad "...really nothing pushed" || ok "...really nothing pushed"

echo "== public-copies-qwen.py"
printf 'diff -ruN pub/x-public/a.txt prep/x-public/a.txt\n--- pub/x-public/a.txt\t2026\n+++ prep/x-public/a.txt\t2026\n@@ -1 +0,0 @@\n-SECRET-TEST removed\n' > "$ROOT/removed.diff"
r=$(python3 -I "$S/public-copies-qwen.py" x "$ROOT/removed.diff" /dev/null 2>/dev/null); rc=$?
has "a REMOVED line publishes nothing: not reviewed, published" "$r" '"verdict": "publier"'
printf 'Binary files pub/x-public/img.png and prep/x-public/img.png differ\n' > "$ROOT/bin.diff"
r=$(python3 -I "$S/public-copies-qwen.py" x "$ROOT/bin.diff" /dev/null 2>/dev/null); rc=$?
has "a changed binary file: refused (nobody reviews it)" "$r" "binaire : non relu"

r=$(python3 -I - "$S/public-copies-qwen.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("pq", sys.argv[1]); pq = importlib.util.module_from_spec(spec); spec.loader.exec_module(pq)
chunk = "=== a/b.nix ===\n@@ -1 +1 @@\n+  # the real added line, with some text\n"
added = pq.added_lines(chunk)
real = pq.key("d", "a/b.nix", "# the real added line, with some text")
for quote in ("the real added   line", "  # the real added line, with some text  and more"):
    p = pq.anchor({"fichier": "x", "extrait": quote}, added)
    print("ok" if pq.key("d", p["fichier"], p["extrait"]) == real else "KO " + repr(p))
PY
)
[ "$(sort -u <<<"$r")" = ok ] && ok "a partial or badly spaced quote gives the key of the real line" || bad "anchoring: $r"

echo "== public-copies-audit.sh"
# a fake claude: returns the content of $ROOT/verdict as "result"
cat > "$ROOT/claude" <<EOF2
#!/usr/bin/env bash
python3 -c 'import json,sys; print(json.dumps({"result": open(sys.argv[1]).read(), "num_turns": 3}))' "$ROOT/verdict"
EOF2
chmod +x "$ROOT/claude"
audit() { CLAUDE_CMD="$ROOT/claude" bash "$S/public-copies-audit.sh" 2>&1; }

printf 'Report.\n{"leaks": [], "false_positives": ["%s", "invented0000000"], "summary": "nothing"}\n' "$key" > "$ROOT/verdict"
echo '[]' > "$ROOT/state/acceptes.json"
out=$(audit); rc=$?
[ "$rc" = 0 ] && ok "nothing private: audit green" || bad "nothing private: audit green (rc=$rc) $out"
has "a known false alarm is accepted" "$(cat "$ROOT/state/acceptes.json")" "$key"
grep -q invented "$ROOT/state/acceptes.json" && bad "...an invented key is not" || ok "...an invented key is not"
out=$(audit); rc=$?
has "nothing new since the last audit: nothing to review" "$out" "nothing published or refused"
commit pfsense-iac "another line"; run >/dev/null
printf '{"leaks": [{"repo": "pfsense-iac", "file": "README.md", "excerpt": "x", "reason": "personne : test"}], "false_positives": [], "summary": "leak"}\n' > "$ROOT/verdict"
out=$(audit); rc=$?
[ "$rc" = 1 ] && has "a leak: audit RED, with the place" "$out" "1 possible leak(s)" || bad "a leak: audit RED (rc=$rc)"
commit ha-iac "and another one"; run >/dev/null
echo "I have no JSON" > "$ROOT/verdict"
out=$(audit); rc=$?
[ "$rc" = 1 ] && has "unreadable verdict: RED, never \"nothing\"" "$out" "illisible" || bad "unreadable verdict: RED (rc=$rc)"

printf '\n%d passed, %d failed\n' "$pass" "$failed"
[ "$failed" -eq 0 ]
