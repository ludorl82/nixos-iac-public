#!/usr/bin/env bash
# RELAY (2026-12-12). audit-publication-opus.sh is now public-copies-audit.sh; coquille's forced-command key still
# names the old script until the keys are switched. Remove it then.
exec "$(cd "$(dirname "$0")" && pwd)/public-copies-audit.sh" "$@"
