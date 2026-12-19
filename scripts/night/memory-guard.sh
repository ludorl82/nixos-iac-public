#!/usr/bin/env bash
# memory-guard.sh <max-MiB> <command...>: runs the command and kills it, with
# all its descendants, if their total resident memory (RSS) goes past <max-MiB>.
#
# Why (2026-12-08): OpenCode batches of the night swelled to 11.7 and
# 12.4 GiB in 90 s, after a normal answer from qwen4 and without asking it
# anything more. The console container is capped at 14 GiB: the kernel killed
# the biggest process, then one of Ludo's OpenCode sessions as collateral. A
# normal batch stays under 1.5 GiB. The guard kills the offending batch alone,
# BEFORE the kernel does, and says so in the log; the next batch starts fresh.
#
# Exit: the command's code, or 137 if the guard killed it. The
# "memory-guard:" message goes to stderr. No dependency beyond bash and /proc.
set -u
max="$1"; shift
"$@" &
pid=$!

tree() {  # the pid and all its descendants
  local p c
  for p in "$@"; do
    echo "$p"
    for c in $(pgrep -P "$p" 2>/dev/null); do tree "$c"; done
  done
}

while kill -0 "$pid" 2>/dev/null; do
  kib=0
  for p in $(tree "$pid"); do
    r=$(awk '/^VmRSS:/{print $2}' "/proc/$p/status" 2>/dev/null)
    kib=$(( kib + ${r:-0} ))
  done
  if [ $(( kib / 1024 )) -gt "$max" ]; then
    echo "memory-guard: $(( kib / 1024 )) MiB > $max MiB — session killed ($(date -u +%H:%M:%SZ))" >&2
    # shellcheck disable=SC2046  # a list of pids, to be split
    kill -9 $(tree "$pid") 2>/dev/null
    wait "$pid" 2>/dev/null
    exit 137
  fi
  sleep "${GUARD_STEP:-2}"
done
wait "$pid"
