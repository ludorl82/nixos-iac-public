#!/bin/bash
# Daily encrypted backup of coquille's service-critical state to S3.
set -uo pipefail

BUCKET="homelab-backups-example-com"
HOST="$(hostname -s)"
DATE="$(date +%F)"
AWS=/run/current-system/sw/bin/aws  # was ~/.local/bin/aws: a Debian CLI from the Pi 4, unrunnable on NixOS (exit 127)
# One push monitor per host — a shared URL would let one host's green mask
# the other's absence. worker2 = Kuma "Homelab Backup (worker2)", coquille =
# "Homelab Backup (coquille VM)".
# The URL is an agenix secret, a different file on each host under the same
# name (modules/jumphost.nix, hosts/coquille). Unreadable = no push, and the
# monitor goes red by itself.
KUMA_PUSH_URL=$(cat /run/agenix/kuma-homelab-backup 2>/dev/null || true)
CRONTMP="/tmp/.homelab-backup-crontab.$$"

cleanup() { rm -f "$CRONTMP"; }
trap cleanup EXIT

cd "$HOME" || exit 1
crontab -l > "$CRONTMP" 2>/dev/null || true

PASSPHRASE="$(/usr/local/bin/kp-get "Homelab Backup Passphrase")"
if [ -z "$PASSPHRASE" ]; then
  echo "$(date -Is) backup FAILED: could not fetch passphrase from KeePass" >&2
  [ -n "$KUMA_PUSH_URL" ] && curl -fsS -m 10 "${KUMA_PUSH_URL}?status=down&msg=passphrase+fetch+failed&ping=" >/dev/null 2>&1
  exit 1
fi

# Note: /opt/scripts is stored with its full path (tar strips the leading
# "/" per GNU tar default), so on restore it lands back at opt/scripts/...
# relative to the extraction root -- extract with `tar -C / ...` to put it
# back at /opt/scripts directly.
#
# The list is a superset across the two hosts that run this (worker2 the
# jumphost, coquille the console VM) -- /opt/scripts is jumphost-only, for
# example. Prune what this host doesn't have, LOUDLY: with pipefail a
# missing member fails the whole run, and silence would hide a real loss.
WANT=".claude .claude.json
.aws .ssh .kube
.config/onedrive .config/gh
OneDrive
.keepass_password .keepass_family_password
.forwardemail_api_key
.keepass_gmail_filters.json
.keepass_family_gmail_filters.json .keepass_family_gmail_filters_player-01.json
.keepass_family_regex_aliases.json .keepass_regex_aliases.json
.keepass_short_urls.json
.gmail_token_ludorl82.json .gmail_token_personal.json .gmail_token_player-01.json
.cf-pages-ci-token .cf-pages-setup-token
.shell-scripts alloy numeriseur-docker logs
scripts /opt/scripts"
MEMBERS=""
for m in $WANT; do
  if [ -e "$m" ]; then MEMBERS="$MEMBERS $m"; else echo "$(date -Is) skipping absent member: $m" >&2; fi
done

# shellcheck disable=SC2086
tar --sort=name -czf - $MEMBERS "$CRONTMP" \
  | gpg --batch --yes --symmetric --cipher-algo AES256 --passphrase-fd 3 3<<<"$PASSPHRASE" \
  | "$AWS" s3 cp - "s3://${BUCKET}/${HOST}/${DATE}.tar.gz.gpg"

# PIPESTATUS, not $?: GNU tar exits 1 when a member changed while it was being
# read ("file changed as we read it"), and ~/.claude does whenever a session is
# writing at 02:45. That is a warning and the archive is complete — 2026-09-30
# uploaded 232 MB and still reported FAILED. tar's exit 2 stays fatal, and so
# does any failure of gpg or of the upload.
PS=("${PIPESTATUS[@]}")
TAR_RC=${PS[0]}
if [ "$TAR_RC" -eq 1 ]; then
  echo "$(date -Is) tar: some files changed while being read (exit 1), archive kept" >&2
  TAR_RC=0
fi
STATUS=$TAR_RC
[ "${PS[1]}" -ne 0 ] && STATUS=${PS[1]}
[ "${PS[2]}" -ne 0 ] && STATUS=${PS[2]}

# Size floor: the worker2/ prefix holds 4.8 KB "successes" from 2026-07 --
# a tar that lost its inputs still uploads and reports OK. Anything under
# 1 MB cannot be a real backup of this home; treat it as a failure.
if [ "$STATUS" -eq 0 ]; then
  SIZE=$("$AWS" s3api head-object --bucket "$BUCKET" --key "${HOST}/${DATE}.tar.gz.gpg" --query ContentLength --output text 2>/dev/null || echo 0)
  if [ "${SIZE:-0}" -lt 1048576 ]; then
    echo "$(date -Is) backup FAILED size floor: object is ${SIZE} bytes (< 1 MB)" >&2
    [ -n "$KUMA_PUSH_URL" ] && curl -fsS -m 10 "${KUMA_PUSH_URL}?status=down&msg=size+floor+${SIZE}+bytes&ping=" >/dev/null 2>&1
    exit 1
  fi
fi

if [ "$STATUS" -eq 0 ]; then
  echo "$(date -Is) backup OK -> s3://${BUCKET}/${HOST}/${DATE}.tar.gz.gpg"
  [ -n "$KUMA_PUSH_URL" ] && curl -fsS -m 10 "${KUMA_PUSH_URL}?status=up&msg=OK&ping=" >/dev/null 2>&1
else
  echo "$(date -Is) backup FAILED (exit $STATUS)" >&2
  [ -n "$KUMA_PUSH_URL" ] && curl -fsS -m 10 "${KUMA_PUSH_URL}?status=down&msg=backup+failed&ping=" >/dev/null 2>&1
fi
exit "$STATUS"
