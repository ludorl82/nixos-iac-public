#!/bin/sh
# Plex watchdog on the QNAP (nas), cron every 5 min. NOT deployed by Nix:
# the NAS is not managed by this repo's hosts. Install by hand:
#   /share/CACHEDEV1_DATA/scripts/plex_watchdog.sh       this file (0755)
#   /share/CACHEDEV1_DATA/scripts/plex_watchdog.url      the Kuma push URL, one line (0600)
#
# Three cases:
#   app enabled                      restart it if dead; up, or down if it stays dead
#   disabled, marker present         the Home Assistant switch turned it off
#                                    (power-ctl plex off): up, "disabled on purpose"
#   disabled, no marker              someone else did (App Center, Malware
#                                    Remover…): down — that one must be seen
DIR=${PLEX_WD_DIR:-/share/CACHEDEV1_DATA/scripts}
QPKG_CONF=${QPKG_CONF:-/etc/config/qpkg.conf}
GETCFG=${GETCFG:-/sbin/getcfg}
CURL=${CURL:-/sbin/curl}
PLEX_INIT=${PLEX_INIT:-/etc/init.d/plex.sh}
WAIT=${PLEX_WD_WAIT:-15}
MARKER="$DIR/plex.off"
PUSH_URL=$(cat "$DIR/plex_watchdog.url")
# kuma.lab.example DNS was decommissioned (Technitium removed); reach Kuma
# directly by IP to avoid depending on lab.example resolution.
CURL_OPTS="-s --cacert $DIR/pki-example-root.crt --max-time 10 --resolve kuma.lab.example:443:198.51.100.7"

push() {
  err=/tmp/plex_watchdog_curl_err
  http_code=$($CURL $CURL_OPTS -o /dev/null -w '%{http_code}' -G "$PUSH_URL" --data-urlencode "status=$1" --data-urlencode "msg=$2" 2>$err)
  rc=$?
  if [ "$rc" -ne 0 ] || [ "$http_code" != '200' ]; then
    logger -t plex_watchdog "push failed: curl_rc=$rc http_code=$http_code status=$1 stderr=$(cat $err)"
  fi
  rm -f $err
}

running() { ps -ef | grep "Plex Media Serv" | grep -v grep >/dev/null; }

if [ "$($GETCFG PlexMediaServer Enable -u -d FALSE -f "$QPKG_CONF")" != TRUE ]; then
  if [ -f "$MARKER" ]; then
    push up "Plex disabled on purpose (Home Assistant switch)"
  else
    push down "Plex disabled outside the switch (App Center / Malware Remover?)"
  fi
  exit 0
fi

# Enabled: a leftover marker would later hide a disable we did not ask for.
rm -f "$MARKER"

if ! running; then
  "$PLEX_INIT" start >/dev/null 2>&1
  sleep "$WAIT"
fi

if running; then
  push up "Plex running"
else
  push down "Plex not running, restart attempt failed"
fi
