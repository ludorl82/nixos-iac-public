# Direct cables between pairs of X11SRA hosts, Aquantia AQC108 to AQC108
# (5GBASE-T; the switch only does 1 Gb/s). Asked for on 2026-10-20: VM moves
# for bob <-> luna, VM moves + NFS for stella <-> vega.
#
# A host listed in `links` gets a /31 on its Aquantia port, jumbo frames, and
# trusts that port: the only thing at the other end of the cable is its peer.
# No gateway, no DNS: only traffic addressed to the peer's link address goes
# over the cable; everything else stays on the VLAN10 uplink.
#
# The link is optional at runtime (RequiredForOnline = no): a host boots and
# serves the same with the cable unplugged. Users of the link (vm-move) check
# that the peer answers on it and fall back to VLAN10 when it does not.
#
# eno1 is the Aquantia on all four, and none of them uses it for anything else:
# stella and vega moved their uplink to eno2 on 2026-10-20 (nixos-iac #211).
# A host listed here TRUSTS eno1, so the cable must go to the peer, never to
# the switch.
{ config, lib, ... }:
let
  self = config.networking.hostName;
  iface = "eno1";

  # One /31 per cable: `a` takes .0, `b` takes .1.
  links = [
    { a = "bob"; b = "luna"; net = "198.19.1"; }
    { a = "stella"; b = "vega"; net = "198.19.2"; }
  ];

  ends = lib.concatMap (l: [
    { host = l.a; peer = l.b; address = "${l.net}.0"; peerAddress = "${l.net}.1"; }
    { host = l.b; peer = l.a; address = "${l.net}.1"; peerAddress = "${l.net}.0"; }
  ]) links;
  mine = lib.findFirst (e: e.host == self) null ends;
in
{
  options.labo.directLink = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    readOnly = true;
    default = lib.listToAttrs (map (e: lib.nameValuePair e.peer e.peerAddress)
      (lib.filter (e: e.host == self) ends));
    description = "Peer -> its address on the direct cable from this host (empty if none).";
  };

  config = lib.mkIf (mine != null) {
    systemd.network.networks."40-direct" = {
      matchConfig.Name = iface;
      address = [ "${mine.address}/31" ];
      networkConfig = { DHCP = "no"; LinkLocalAddressing = "no"; IPv6AcceptRA = false; };
      linkConfig = { MTUBytes = "9000"; RequiredForOnline = "no"; };
    };
    networking.firewall.trustedInterfaces = [ iface ];
  };
}
