## Headless installer for the robin VM. VLAN10 has NO DHCP server and the
## VM sits on it via macvtap (untagged to the guest), so the installer pins
## robin's final address on its single virtio NIC: reachable at
## 192.0.2.137 over SSH the moment it boots, then nixos-anywhere
## --flake .#robin installs the real system onto /dev/vda.
{ lib, ... }:
{
  networking.networkmanager.enable = lib.mkForce false;
  networking.wireless.enable = lib.mkForce false;
  networking.useNetworkd = true;
  networking.useDHCP = false;

  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Type = "ether";
      networkConfig = {
        Address = "192.0.2.137/23";
        Gateway = "192.0.2.254";
        DNS = "192.0.2.254";
      };
      linkConfig.RequiredForOnline = "no";
    };
  };

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
  ];
}
