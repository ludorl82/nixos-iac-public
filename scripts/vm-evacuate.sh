# vm-evacuate <vm> — on host shutdown, move a VM to another vmHost while it
# runs, instead of it going down with this host. Asked for on 2026-10-23:
# coquille and win11 must never be unavailable, and the k3s workers should
# not take their pods down either. Called by vm-always-on's ExecStop
# (modules/vm-host.nix), once per VM.
#
# exit 0 : the VM is not running here any more (moved, or was not running)
# exit 1 : it is still here; the caller saves it to disk (coquille, win11)
#          or lets libvirt-guests shut it down (the workers), as before
#
# It gives up (exit 1) without trying when:
#   - /run/vm-evacuate.skip exists: a quick reboot where resuming in place
#     is wanted (`sudo touch /run/vm-evacuate.skip && sudo reboot`);
#   - the UPS is on battery: every host is about to go down, and a disk copy
#     would only eat the battery the saves need;
#   - no peer is up, running (not shutting down itself) and reachable.
# Which peer: the one whose DISK takes the copy fastest, then the faster
# path to it, then free RAM. Measured on 2026-10-23 (16 GiB written in one
# go): the NVMe of bob and luna holds ~280 MB/s, the Example A400 of
# stella and vega falls to ~55 MB/s once its cache is full — slower than the
# switch. So, in order:
#   3  NVMe at the other end of the direct cable (bob <-> luna, 5 Gb/s)
#   2  NVMe over the switch (1 Gb/s, ~90 MB/s)
#   1  A400 at the other end of the cable (the disk limits)
#   0  A400 over the switch
# Since the evening of 2026-10-23 stella and vega keep their images on a
# WD SN730 NVMe too (~1.3 GB/s), so all four hosts are "fast": the cable
# decides, then free RAM. Classes 1 and 0 wait for the next slow host.
# The cable counts only when the peer answers on it. vm-move does every
# refusal before its copy (RAM headroom, a definition already there, a
# passed-through device), so a refused peer costs seconds and the next one
# is tried.
#
# Fixed inputs from the environment (set by the nix wrapper, overridden by
# scripts/tests/vm-evacuate-test.sh):
#   VM_MOVE_PEERS      as vm-move: "name address uplink direct fast" lines;
#                      fast = 1 when the peer's images are on NVMe
#   VM_MOVE_KEY        this host's private key for vmmove@<peer>
#   VM_EVAC_UPS        upsc target (qnapups@...), empty = no UPS check
#   VM_EVAC_DEADLINE   epoch seconds by which this must be done; the stop
#                      timeout is behind it, and the saves need what is left
#   VM_EVAC_SKIP       the skip file (default /run/vm-evacuate.skip)

vm="${1:-}"
log() { echo "vm-evacuate: $*"; }

case "$vm" in ""|*[!A-Za-z0-9_-]*) log "bad vm name: '$vm'"; exit 1 ;; esac
V=(virsh -c qemu:///system)
[ "$("${V[@]}" domstate "$vm" 2>/dev/null)" = running ] || exit 0

if [ -e "${VM_EVAC_SKIP:-/run/vm-evacuate.skip}" ]; then
  log "$vm stays: ${VM_EVAC_SKIP:-/run/vm-evacuate.skip} asks for a save in place"
  exit 1
fi
if [ -n "${VM_EVAC_UPS:-}" ]; then
  ups=$(upsc "$VM_EVAC_UPS" ups.status 2>/dev/null || true)
  case " $ups " in
    *" OB "*|*" LB "*|*FSD*) log "$vm stays: the UPS says '$ups' (on battery)"; exit 1 ;;
  esac
fi

# Peers that are up and not going down themselves, ranked as above.
candidates=$(
  while read -r name addr _ direct fast; do
    [ -n "$name" ] || continue
    out=$(ssh -i "$VM_MOVE_KEY" -o BatchMode=yes -o ConnectTimeout=5 "vmmove@$addr" \
      'systemctl is-system-running; cat /proc/meminfo' </dev/null 2>/dev/null) || true
    state=$(head -n 1 <<<"$out")
    avail=$(awk '/^MemAvailable:/ { print $2 }' <<<"$out")
    if [ -n "$avail" ] && { [ "$state" = running ] || [ "$state" = degraded ]; }; then
      cable=0
      if [ -n "$direct" ] && [ "$direct" != - ]; then
        if ping -c1 -W1 "$direct" >/dev/null 2>&1; then
          cable=1
        else
          log "$name does not answer on the direct cable ($direct)" >&2
        fi
      fi
      if [ "$fast" = 1 ]; then fast=2; else fast=0; fi
      echo "$((fast + cable)) $avail $name"
    else
      log "skipping $name (${state:-no answer})" >&2
    fi
  done < "$VM_MOVE_PEERS" | sort -k1,1nr -k2,2nr | awk '{ print $3 }'
) || true
[ -n "$candidates" ] || { log "$vm stays: no peer can take it"; exit 1; }

for target in $candidates; do
  # Keep two minutes for the saves that may still have to follow.
  left=$(( ${VM_EVAC_DEADLINE:-$(( $(date +%s) + 1320 ))} - $(date +%s) - 120 ))
  if [ "$left" -lt 60 ]; then
    log "$vm stays: out of time"
    exit 1
  fi
  log "moving $vm to $target (at most ${left}s)"
  # The back half of vm-move, run here: systemd-run cannot start a unit
  # while the host is shutting down. SIGINT on timeout makes virsh abort the
  # migration job, and vm-move removes the volumes it created.
  if VM_MOVE_DETACHED=1 timeout -s INT "$left" vm-move "$vm" "$target"; then
    exit 0
  fi
  # A move can fail after the switch-over (a check that follows it): if the
  # VM is no longer here, it is not ours to save.
  [ "$("${V[@]}" domstate "$vm" 2>/dev/null)" = running ] || exit 0
  log "$target did not take $vm"
done
log "$vm stays: no peer took it"
exit 1
