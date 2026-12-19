#!/usr/bin/env bash
# Tests for scripts/vm-evacuate.sh (modules/vm-host.nix).
#
# vm-evacuate runs while its host shuts down, and what it decides is whether
# coquille and win11 stay up. Its exit status is the contract: 0 only when
# the VM is no longer here (the caller then skips the save), 1 whenever it
# is still here (the caller saves it). A wrong 0 loses the VM's state; a
# wrong 1 on a moved VM is harmless (the save finds nothing to save).
#
# virsh, ssh, upsc and vm-move are fakes driven by files under $ROOT.
set -uo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/vmevac-test.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT
pass=0; failed=0

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
ok()  { printf '  \033[32mok\033[0m   %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  \033[31mFAIL\033[0m %s\n' "$*"; failed=$((failed+1)); }
has() { case "$2" in *"$3"*) ok "$1";; *) bad "$1: output lacks '$3' — got: $2";; esac; }

mkdir -p "$ROOT/bin" "$ROOT/tools"
# Only the commands of the module's runtimeInputs (coreutils, gawk), plus the
# fakes: the same trap as vm-move-test.sh, where a missing `sed` killed the
# first real move.
ln -s "$(command -v bash)" "$ROOT/tools/bash"
for c in cat head tail tr date sort sleep timeout mkdir rm touch awk wc; do
  p=$(command -v "$c") && ln -sf "$p" "$ROOT/tools/$c"
done
# The cable and RAM sections: this host has a direct cable to luna, and all
# three peers have the same disk class (fast = 0), so only the cable and the
# free RAM decide.
printf 'luna 192.0.2.140 eno2 198.19.1.1 0\nvega 192.0.2.97 eno2 - 0\nstella 192.0.2.98 eno2 - 0\n' > "$ROOT/peers"
# The disk section: this host plays vega, as on 2026-10-23. stella is at the
# other end of its cable but on a Example A400; bob and luna are on NVMe.
printf 'stella 192.0.2.98 eno2 198.19.2.0 0\nbob 192.0.2.129 eno2 - 1\nluna 192.0.2.140 eno2 - 1\n' > "$ROOT/peers-vega"

cat > "$ROOT/bin/virsh" <<'EOF'
#!/usr/bin/env bash
[ "$3" = domstate ] || { echo "fake virsh: unhandled $*" >&2; exit 2; }
[ -f "$ROOT/running" ] && echo running || echo "shut off"
EOF
# Fake ssh to a peer: $ROOT/peer-<addr> holds "<state> <avail KiB>"; no file
# = the peer does not answer.
cat > "$ROOT/bin/ssh" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in vmmove@*) addr=${a#vmmove@} ;; esac; done
[ -f "$ROOT/peer-$addr" ] || exit 255
read -r state avail < "$ROOT/peer-$addr"
echo "$state"; echo "MemTotal: 50000000 kB"; echo "MemAvailable:   $avail kB"
EOF
# Fake ping: the cable peer answers unless $ROOT/cable-out.
cat > "$ROOT/bin/ping" <<'EOF'
#!/usr/bin/env bash
echo "ping $*" >> "$ROOT/pings"
[ ! -f "$ROOT/cable-out" ]
EOF
cat > "$ROOT/bin/upsc" <<'EOF'
#!/usr/bin/env bash
cat "$ROOT/ups"
EOF
# Fake vm-move: refuses a target listed in $ROOT/refuse-<target>; with
# $ROOT/gone-anyway, the VM leaves even though the move reports a failure.
cat > "$ROOT/bin/vm-move" <<'EOF'
#!/usr/bin/env bash
echo "vm-move $* detached=${VM_MOVE_DETACHED:-}" >> "$ROOT/calls"
if [ -f "$ROOT/refuse-$2" ]; then
  [ -f "$ROOT/gone-anyway" ] && rm -f "$ROOT/running"
  echo "vm-move: FAILED: refused"; exit 1
fi
rm -f "$ROOT/running"; echo "vm-move: OK: $1 runs on $2"
EOF
chmod +x "$ROOT/bin/"*

reset() {
  rm -f "$ROOT/calls" "$ROOT/pings" "$ROOT/refuse-"* "$ROOT/peer-"* "$ROOT/skip" "$ROOT/gone-anyway"
  # The RAM order is tested with the cable out; the cable has its own section.
  touch "$ROOT/cable-out"
  touch "$ROOT/running"
  echo "running 20000000" > "$ROOT/peer-192.0.2.140"   # luna
  echo "running 38000000" > "$ROOT/peer-192.0.2.97"   # vega, most RAM
  echo "running 30000000" > "$ROOT/peer-192.0.2.98"    # stella
  echo "OL" > "$ROOT/ups"
}
run() {
  ROOT="$ROOT" PATH="$ROOT/bin:$ROOT/tools" VM_MOVE_PEERS="${PEERS:-$ROOT/peers}" VM_MOVE_KEY=/nonexistent \
    VM_EVAC_UPS=qnapups@test VM_EVAC_SKIP="$ROOT/skip" VM_EVAC_DEADLINE="${DEADLINE:-$(( $(date +%s) + 1380 ))}" \
    "$BASH" -euo pipefail "$SCRIPTS/vm-evacuate.sh" "$@" 2>&1
}
moves() { cat "$ROOT/calls" 2>/dev/null; }

say "the cable peer first, even with the least free RAM (5 Gb/s)"
reset; rm "$ROOT/cable-out"; out=$(run coquille); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ "$(moves)" = "vm-move coquille luna detached=1" ] && ok "to luna, over the cable" || bad "moves: $(moves)"
[ "$(cat "$ROOT/pings")" = "ping -c1 -W1 198.19.1.1" ] && ok "only the cable address pinged" || bad "pings: $(cat "$ROOT/pings")"
reset; rm "$ROOT/cable-out"; touch "$ROOT/refuse-luna"; out=$(run coquille)
[ "$(moves | tail -n 1)" = "vm-move coquille vega detached=1" ] && ok "cable peer refuses: then by RAM" || bad "moves: $(moves)"
reset; rm "$ROOT/cable-out"; echo "stopping 20000000" > "$ROOT/peer-192.0.2.140"; out=$(run coquille)
[ "$(moves)" = "vm-move coquille vega detached=1" ] && ok "cable peer going down: skipped" || bad "moves: $(moves)"

say "the disk before the cable: an NVMe over the switch beats an A400 over the cable"
reset_vega() {
  reset; rm "$ROOT/cable-out"
  echo "running 42000000" > "$ROOT/peer-192.0.2.98"    # stella, most RAM, cable
  echo "running 38000000" > "$ROOT/peer-192.0.2.129"   # bob, NVMe
  echo "running 23000000" > "$ROOT/peer-192.0.2.140"   # luna, NVMe
}
reset_vega; out=$(PEERS="$ROOT/peers-vega" run win11); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ "$(moves)" = "vm-move win11 bob detached=1" ] && ok "to bob (NVMe, more RAM than luna), not stella" || bad "moves: $(moves)"
reset_vega; touch "$ROOT/refuse-bob"; out=$(PEERS="$ROOT/peers-vega" run win11)
[ "$(moves | tail -n 1)" = "vm-move win11 luna detached=1" ] && ok "bob refuses: luna, the other NVMe" || bad "moves: $(moves)"
reset_vega; touch "$ROOT/refuse-bob" "$ROOT/refuse-luna"; out=$(PEERS="$ROOT/peers-vega" run win11)
[ "$(moves | tail -n 1)" = "vm-move win11 stella detached=1" ] && ok "both NVMe refuse: stella over the cable" || bad "moves: $(moves)"
reset_vega; rm "$ROOT/peer-192.0.2.129" "$ROOT/peer-192.0.2.140"; touch "$ROOT/cable-out"
out=$(PEERS="$ROOT/peers-vega" run win11)
[ "$(moves)" = "vm-move win11 stella detached=1" ] && ok "only stella up, cable out: still stella" || bad "moves: $(moves)"

say "cable out: moves to the peer with the most free RAM"
reset; out=$(run coquille); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ "$(moves)" = "vm-move coquille vega detached=1" ] && ok "one move, to vega, back half" || bad "moves: $(moves)"

say "a refusing peer: the next one, by free RAM"
reset; touch "$ROOT/refuse-vega"; out=$(run coquille); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ "$(moves | tail -n 1)" = "vm-move coquille stella detached=1" ] && ok "then stella" || bad "moves: $(moves)"
has "says so" "$out" "vega did not take coquille"
reset; out=$(run coquille)
has "cable out is said" "$out" "luna does not answer on the direct cable (198.19.1.1)"

say "nobody takes it: exit 1, the caller saves it"
reset; touch "$ROOT/refuse-vega" "$ROOT/refuse-stella" "$ROOT/refuse-luna"; out=$(run coquille); rc=$?
[ $rc = 1 ] && ok "exit 1" || bad "exit $rc: $out"
[ "$(moves | wc -l)" = 3 ] && ok "all three tried" || bad "moves: $(moves)"

say "a failed move that moved it anyway is not saved here"
reset; touch "$ROOT/refuse-vega" "$ROOT/gone-anyway"; out=$(run coquille); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ "$(moves | wc -l)" = 1 ] && ok "no second move" || bad "moves: $(moves)"

say "peers going down or silent are skipped"
reset; echo "stopping 38000000" > "$ROOT/peer-192.0.2.97"; rm "$ROOT/peer-192.0.2.98"
out=$(run coquille); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ "$(moves)" = "vm-move coquille luna detached=1" ] && ok "luna, the only one up" || bad "moves: $(moves)"
has "vega skipped" "$out" "skipping vega (stopping)"
has "stella skipped" "$out" "skipping stella (no answer)"
reset; echo "degraded 10000000" > "$ROOT/peer-192.0.2.140"; rm "$ROOT/peer-192.0.2.97" "$ROOT/peer-192.0.2.98"
out=$(run coquille)
[ "$(moves)" = "vm-move coquille luna detached=1" ] && ok "degraded still takes it" || bad "moves: $(moves)"
reset; rm "$ROOT/peer-"*; out=$(run coquille); rc=$?
[ $rc = 1 ] && ok "no peer: exit 1" || bad "exit $rc: $out"
[ -z "$(moves)" ] && ok "no move" || bad "moves: $(moves)"

say "not running here: nothing to do"
reset; rm "$ROOT/running"; out=$(run win11); rc=$?
[ $rc = 0 ] && ok "exit 0" || bad "exit $rc: $out"
[ -z "$(moves)" ] && ok "no move" || bad "moves: $(moves)"

say "stays (exit 1, no move) when asked, on battery, or out of time"
reset; touch "$ROOT/skip"; out=$(run coquille); rc=$?
[ $rc = 1 ] && [ -z "$(moves)" ] && ok "skip file" || bad "skip file: exit $rc, moves: $(moves)"
for st in "OB DISCHRG" "OB LB" "FSD OB LB" "FSD OL"; do
  reset; echo "$st" > "$ROOT/ups"; out=$(run coquille); rc=$?
  [ $rc = 1 ] && [ -z "$(moves)" ] && ok "UPS '$st'" || bad "UPS '$st': exit $rc, moves: $(moves)"
done
reset; echo "OL CHRG" > "$ROOT/ups"; out=$(run coquille); rc=$?
[ $rc = 0 ] && ok "UPS 'OL CHRG' (charging) still moves" || bad "UPS 'OL CHRG': exit $rc: $out"
reset; DEADLINE=$(( $(date +%s) + 150 )) out=$(run coquille); rc=$?; unset DEADLINE
[ $rc = 1 ] && [ -z "$(moves)" ] && ok "deadline too close" || bad "deadline: exit $rc, moves: $(moves)"
has "says so" "$out" "out of time"

say "refuses a bad name"
reset; out=$(run 'coq;rm'); rc=$?
[ $rc = 1 ] && [ -z "$(moves)" ] && ok "bad name" || bad "bad name: exit $rc"

printf '\n%d passed, %d failed\n' "$pass" "$failed"
[ "$failed" = 0 ]
