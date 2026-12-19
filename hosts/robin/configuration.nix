## robin: Bob's phone line — Asterisk alone in a small NixOS VM, 2 vCPU /
## 2 GiB / 10 GiB (1 GiB until 2026-10-29: comin's flake evaluation was
## OOM-killed and the VM thrashed, Asterisk with it; a live change is
## `virsh setmaxmem/setmem/setvcpus --config` on the host that defines it,
## then a restart — this file does not reach a running domain), single-homed on VLAN10 (192.0.2.137). Created on
## 2026-10-29 on vega, at the owner's request: until then Asterisk lived on
## worker2, the jumphost (kp-get, the fleet's service keys), and a SIP line
## that now also receives texts from anyone had no business sharing that box.
##
## Not a k3s node. ALWAYS-ON and movable: host-model CPU, no hostdev, listed
## in every vmHost's `alwaysOn`, so a host shutdown moves it to a peer
## instead of cutting the line (modules/vm-host.nix).
##
## Asterisk and its secrets: modules/asterisk-bob.nix. There is no kp-get
## here: the secrets are seeded once, out of band, into /var/lib/asterisk-bob
## (from KeePass, by the jumphost, never displayed) — see that module.
##
## Install: the installer ISO (packages.installer-robin, static IP) in the
## domain's cdrom, then nixos-anywhere --flake .#robin onto /dev/vda, with
## /etc/comin/github-token placed out of band.
{ ... }:
{
  imports = [ ./hardware-configuration.nix ../../modules/private-ca.nix ../../modules/vm-guest.nix ../../modules/asterisk-bob.nix ../../modules/robin-log-shipping.nix ];

  networking.hostName = "robin";
  networking.useNetworkd = true;
  networking.useDHCP = false;

  systemd.network.networks."10-lan" = {
    matchConfig.MACAddress = "02:00:00:00:00:01";
    networkConfig = {
      # IPv4 only, like worker5 and the other macvtap guests: voip.ms and
      # Home Assistant are both reached over IPv4.
      Address = [ "192.0.2.137/23" ];
      Gateway = "192.0.2.254";
      DNS = [ "192.0.2.254" ];
    };
    # "~." sends every lookup to pfSense's Unbound (see worker4).
    domains = [ "lab.example" "example.com" "~." ];
  };
  networking.search = [ "lab.example" "example.com" ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  users.users.ludorl82 = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
    ];
  };
  security.sudo.wheelNeedsPassword = false;

  services.openssh.enable = true;

  system.stateVersion = "26.05";
}
