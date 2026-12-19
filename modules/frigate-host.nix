## What a node needs to be able to run the Frigate pod (k3s-iac frigate/).
## Imported on the gpu=nvidia nodes since 2026-10-24: the pod keeps no data on
## the node any more (its data is on the QNAP's `frigate` share) and may land on
## any of them. Not luna, which has had no card of its own since its RTX 3050
## left for bob.
##
## Until 2026-10-24 this module also carried Frigate's host side-cars: the
## low-res feed (frigate-lowres-feed.service), the recording and low-res
## watchdogs, backup_to_nas.sh and the low-res prune (host cron), and aws's
## key to pull the low-res segments off the Frigate host. All of it moved
## into the pod and k3s CronJobs (k3s-iac frigate/), and aws pulls from the
## NAS now. Imported on exactly one host then (luna 2026-10-17, encodeur
## before), the one the pod's nodeSelector named.
_:
{
  ## Frigate runs with hostNetwork, so its ports are bound on the node's own
  ## VLAN10 address and every consumer reaches them over the LAN, NOT through
  ## the pod network - the k3s-agent module's trustedInterfaces (cni0,
  ## flannel.1) do NOT cover this. That includes Traefik: the frigate Service
  ## endpoint resolves to the node's IP:5000, off-cluster as far as routing
  ## is concerned, so frigate.lab.example just hangs unless 5000 is open here.
  ##   5000 api/UI, 1984 go2rtc, 8554 RTSP (HA + the low-res feed),
  ##   8555 WebRTC (tcp+udp).
  networking.firewall = {
    allowedTCPPorts = [ 5000 1984 8554 8555 ];
    allowedUDPPorts = [ 8555 ];
  };
}
