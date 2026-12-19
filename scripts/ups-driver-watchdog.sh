# ups-driver-watchdog — restart the NUT driver when it stops reading the UPS.
#
# WHY. usbhid-ups does not come back on its own after a USB error. On
# 2026-10-24 (19:47) and 2026-10-25 (06:50) bob's driver hit
# `nut_libusb_get_report: Input/Output Error` with the device still on the
# bus, then sat on "Data stale" until someone ran `systemctl restart upsdrv`;
# a re-plugged cable ("No such device") is the same story. Meanwhile upsmon
# fired COMMBAD/NOCOMM to ntfy and Kuma 79 went red, for a fault one restart
# fixes. `pollonly` (#248) did not prevent it: the error is on the poll path.
#
# WHAT. Run every 15 s. If `upsc` answers, forget any earlier failure. If it
# does not, note when that started; once it has lasted STALE_SECS, restart
# upsdrv — at most MAX_RESTARTS times per hour.
#
# FAST (2026-11-04). The first version waited 110 s on a one-minute timer,
# and the restart itself then hung 90 s on SIGTERM (usbhid-ups stuck in
# libusb): about four minutes without a reading, long enough for Kuma 79 to
# go red three times that day for a fault one restart fixes. Now: noticed
# within 15 s, restarted after 30 s, and upsdrv's stop timeout is 10 s
# (modules/ups-cp-1.nix), so a blip is over in well under a minute. A dead cable or a dead UPS
# therefore still ends red in Kuma and loud in ntfy, instead of being
# restarted forever in silence.
#
# Environment (set by the nix wrapper, overridden by the test):
#   UPS_NAME (qnapups), STATE_DIR (/run/ups-driver-watchdog),
#   STALE_SECS (30), MAX_RESTARTS (3)
UPS_NAME="${UPS_NAME:-qnapups}"
STATE_DIR="${STATE_DIR:-/run/ups-driver-watchdog}"
STALE_SECS="${STALE_SECS:-30}"
MAX_RESTARTS="${MAX_RESTARTS:-3}"
NOW="${NOW:-$(date +%s)}"

mkdir -p "$STATE_DIR"
since="$STATE_DIR/stale-since"
restarts="$STATE_DIR/restarts"

if out=$(upsc "$UPS_NAME" ups.status 2>&1) && [ -n "$out" ]; then
  [ -e "$since" ] && echo "ups-driver-watchdog: $UPS_NAME reads again ($out)"
  rm -f "$since"
  exit 0
fi

if [ ! -s "$since" ]; then
  echo "$NOW" > "$since"
  echo "ups-driver-watchdog: $UPS_NAME not read ($out); restart in ${STALE_SECS}s if it lasts"
  exit 0
fi

age=$(( NOW - $(cat "$since") ))
[ "$age" -ge "$STALE_SECS" ] || exit 0

# Restarts of the last hour only.
touch "$restarts"
recent=$(awk -v now="$NOW" 'now - $1 < 3600' "$restarts")
printf '%s\n' "$recent" | sed '/^$/d' > "$restarts"
n=$(wc -l < "$restarts")
if [ "$n" -ge "$MAX_RESTARTS" ]; then
  echo "ups-driver-watchdog: $UPS_NAME still not read after $n restarts this hour — giving up, a person has to look (cable, port, UPS)"
  exit 0
fi

echo "$NOW" >> "$restarts"
echo "ups-driver-watchdog: $UPS_NAME not read for ${age}s ($out) — restarting upsdrv ($((n + 1))/$MAX_RESTARTS this hour)"
# The clock starts again: the next restart waits another STALE_SECS, and the
# mark stays so that recovery is reported.
echo "$NOW" > "$since"
systemctl restart upsdrv.service
