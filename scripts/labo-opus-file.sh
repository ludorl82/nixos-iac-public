#!/usr/bin/env bash
# RELAY (2026-12-12). labo-opus-file.sh is now night-queue.sh; coquille's forced-command
# key still names the old script until the keys are switched. Remove it then.
exec "$(cd "$(dirname "$0")" && pwd)/night-queue.sh" "$@"
