# bob-livekit-host (2026-10-29) — the nodes that may run k3s-iac's
# bob-livekit pod (hostNetwork): Bob on the phone through LiveKit. Since
# 2026-10-29 the pod may run on bob, luna, stella or vega (the lab's VMs
# migrate, robin included; LiveKit must not depend on one host): each of
# them imports this module, and Asterisk calls all four (asterisk-bob.nix).
#
# Reached from outside the host:
#   - the SIP bridge (livekit-sip), by robin only, the Asterisk VM
#     (modules/asterisk-bob.nix): SIP on 5070 and its RTP range. robin lives
#     on vega but may be moved to a peer on a host shutdown: the rule is by
#     its address, so it holds wherever it runs;
#   - since 2026-11-01, LiveKit itself, for Bob's Pi speaker on VLAN 50: its
#     signalling (7880/tcp) through Traefik at livekit.lab.example, whose
#     Service endpoint is this node's address, so open to VLAN 10 (Traefik's
#     hops arrive from the nodes) and the pod network. The direct media rules
#     (7881/tcp, 7882/udp) were for aria's address only and went with aria
#     (retired 2026-11-08); no rule here names nova's address.
# Redis (6390) and the agent stay on the host.
#
# The nodes are dual-homed (labo.dualHomed): LiveKit keeps its media on the
# VLAN 10 address only (k3s-iac bob-livekit/livekit.yaml, rtc.ips), so its
# replies to the speaker are sourced from it and rule 102 routes them back through
# VLAN 10. (A routing rule for UDP 7882, nixos-iac #298, did not help: the
# source was fixed by a socket bound to the VLAN 50 address. Removed.)
{ ... }:
let
  robin = "192.0.2.137";
in
{
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -p udp -s ${robin} --dport 5070 -j nixos-fw-accept
    iptables -A nixos-fw -p udp -s ${robin} --dport 20200:20299 -j nixos-fw-accept
    iptables -A nixos-fw -p tcp -s 192.0.2.0/23 --dport 7880 -j nixos-fw-accept
    iptables -A nixos-fw -p tcp -s 198.18.42.0/24 --dport 7880 -j nixos-fw-accept
  '';
}
