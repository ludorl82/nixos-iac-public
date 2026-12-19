#!/usr/bin/env bash
# RELAY (2026-12-12). fil-de-bob.sh is now bob-thread.sh; coquille's forced-command key still
# names the old script until the keys are switched. Remove it then.
exec "$(cd "$(dirname "$0")" && pwd)/bob-thread.sh" "$@"
