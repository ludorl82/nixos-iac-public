# mots-eveil-repas-host (2026-11-04) — le son des repas, du Voice PE de la
# salle à manger (203.0.113.100, réservation Kea) au pod « repas » de
# k3s-iac mots-eveil (hostNetwork, épinglé sur bob), qui l'écrit sur le NAS.
# Accord de Ludo et de sa conjointe : de HH h à HH h et de HH h à HH h, du
# 2026-11-05 au 2026-11-18, gardé 60 jours après la fin. L'horaire est dans
# HA (ha-iac), et le récepteur le revérifie ; ce port n'est ouvert qu'à ce
# Voice PE. Le flux arrive par le VLAN 50 (mvhost50) et n'attend pas de
# réponse : rien à router pour labo.dualHomed.
#
# Retirer cet import quand la conservation est finie (2027-01-18) : le pod
# n'a plus rien à recevoir.
{ ... }:
let
  voicePeSalleAManger = "203.0.113.100";
in
{
  networking.firewall.extraCommands = ''
    iptables -A nixos-fw -p udp -s ${voicePeSalleAManger} --dport 7051 -j nixos-fw-accept
  '';
}
