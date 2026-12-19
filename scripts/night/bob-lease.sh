#!/usr/bin/env bash
# bob-lease.sh: the night's lease on bob (2026-12-09).
#
#   bob-lease.sh wait <minutes> <openai-url>   waits until bob's Ollama answers
#   bob-lease.sh take <minutes> <who>          sets the lease: ~/.local/state/bail-bob on bob
#   bob-lease.sh release <who>                 removes it, if it still belongs to <who>
#
# The model bench (k3s-iac banc-modeles) stops bob's Ollama to measure. At 03:30
# it finishes well before the night (at most 34 min over two weeks), but a night
# started by hand in the evening ran into it: on 2026-12-07 the bench had to be
# disabled for the night. With the lease, `banc-ctl pause` refuses to stop
# Ollama (code 3) and the bench retries later; the other way round, the night
# waits until the bench has given Ollama back. The lease expires on its own:
# a killed night never blocks the bench for longer than <minutes>.
set -uo pipefail
HOST="${LEASE_HOST:-bob}"
s() { ssh -n -o BatchMode=yes -o ConnectTimeout=10 "$HOST" "$1"; }
case "${1:-}" in
  wait)
    end=$(( $(date +%s) + ${2:?minutes} * 60 ))
    until curl -fsS --max-time 10 "${3:?url}/models" >/dev/null 2>&1; do
      [ "$(date +%s)" -ge "$end" ] && exit 1
      sleep "${LEASE_STEP:-30}"
    done ;;
  take)
    end=$(( $(date +%s) + ${2:?minutes} * 60 ))
    s "mkdir -p ~/.local/state && printf '%s %s\n' $end '${3:?who}' > ~/.local/state/bail-bob.n && mv ~/.local/state/bail-bob.n ~/.local/state/bail-bob" ;;
  release)
    s "f=~/.local/state/bail-bob; if [ -s \$f ] && [ \"\$(cut -d' ' -f2- \$f)\" = '${2:?who}' ]; then rm -f \$f; fi" ;;
  *) echo "wait | take | release" >&2; exit 2 ;;
esac
