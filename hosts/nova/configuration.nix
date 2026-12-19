## nova: Bob's speaker since 2026-11-04, a Raspberry Pi 5 (4 GB) with the
## ReSpeaker 2-Mics HAT V2.0 and the Jabra Speak2 40 on USB. It takes over
## from aria (Pi 4), which goes to the basement wall rack as a plain host.
## The name is Ludo's pick of 2026-11-04 (a neutral FR/EN first name).
##
## WHY A PI 5. The Jabra crackled on aria: a full-speed USB audio device on
## the Pi 4's VL805 controller, whatever the rate, port, supply or
## snd_usb_audio option; hubs fixed it only sometimes. The same file played
## by the same aplay on worker1 (Pi 5, RP1's USB) was clean (2026-11-03).
## So nova does NOT carry aria's `snd_usb_audio lowlatency=0` (#314): the
## clean test ran without it, and it only added latency.
##
## SAME STACK AS worker1/worker2: nvmd's nixos-raspberrypi (vendor kernel and
## firmware), built into a bootable SD image by its nixosInstaller
## (nixosConfigurations.nova.config.system.build.sdImage, built on bob, aarch64
## via binfmt). The flashed image IS the running system. Unlike aria (2 GB),
## 4 GB evaluates the flake: nova runs comin like the workers, so it follows
## cp-1 on its own (needs /etc/comin/github-token, seeded by hand, like
## every comin host). No k3s: a speaker.
##
## WI-FI, LIKE ARIA. 2-Maison lands on VLAN 50: 203.0.113.42, static
## here. The PSK is never in git: wpa_supplicant reads it from
## /var/lib/secrets/wifi.env (root:wpa_supplicant 640). On a fresh card it
## must be on the root partition BEFORE the first boot, or nova only comes up
## wired. Seeded from KeePass ("Wifi") by the jumphost, never displayed:
##   ssh worker2 'kp-get "Wifi"' | sed 's/^/psk_maison=/' | ...
## The installer image enables iwd; this host uses wpa_supplicant (aria's
## proven setup, and its secretsFile), so iwd is forced off.
##
## THE CABLE STAYS A WAY BACK IN, as on aria: end0 tagged VLAN 10 at
## 192.0.2.36, address only, never the way out.
{ config, pkgs, lib, nixos-raspberrypi, ... }:
{
  imports = (with nixos-raspberrypi.nixosModules; [
    raspberry-pi-5.base
  ]) ++ [
    ../../modules/private-ca.nix
    ../../modules/journal-loki.nix
    ../../modules/wifi-veille.nix
    ./respeaker.nix
    ./bob
  ];

  networking.hostName = "nova";
  networking.useNetworkd = true;
  networking.useDHCP = false;
  # nvmd's installer image turns NetworkManager on: one manager only.
  networking.networkmanager.enable = lib.mkForce false;
  networking.wireless.iwd.enable = lib.mkForce false;

  # 4 GB with no disk swap: zram, same rationale as the Pi 5 workers (comin's
  # eval of the weekly lock bump SIGBUS'd worker1 under memory pressure).
  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  # --- Wi-Fi: the onboard CYW43455 (brcmfmac) -------------------------------
  # wpa_supplicant runs as its own user, with the secrets file bind-mounted
  # read-only: root:wpa_supplicant 0640, in a directory it can traverse but
  # not list (aria, 2026-10-31: root 600 gave "Permission denied").
  systemd.tmpfiles.rules = [
    "d /var/lib/secrets 0711 root root -"
    "z /var/lib/secrets/wifi.env 0640 root wpa_supplicant -"
  ];

  networking.wireless = {
    enable = lib.mkForce true;
    userControlled = lib.mkForce false;
    secretsFile = "/var/lib/secrets/wifi.env";
    networks."2-Maison".pskRaw = "ext:psk_maison";
    extraConfig = "country=CA";
  };

  # brcmfmac's power save adds tens to hundreds of ms of latency on received
  # packets: wrong for a voice client. Off whenever the interface appears.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="net", KERNEL=="wl*", RUN+="${pkgs.iw}/bin/iw dev %k set power_save off"
  '';

  systemd.network.networks."10-wifi" = {
    matchConfig.Type = "wlan";
    address = [ "203.0.113.42/23" ];
    routes = [ { Gateway = "203.0.113.254"; } ];
    networkConfig = {
      DHCP = "no";
      DNS = "203.0.113.254";
      IPv6AcceptRA = true;
    };
    # "~.": pfSense's Unbound answers everything, or resolved falls back to
    # public servers that cannot see lab.example.
    domains = [ "lab.example" "example.com" "~." ];
  };
  networking.search = [ "lab.example" "example.com" ];

  # --- the cable: a way back in, never the way out --------------------------
  systemd.network.netdevs."20-vlan10" = {
    netdevConfig = { Name = "vlan10"; Kind = "vlan"; };
    vlanConfig.Id = 10;
  };
  systemd.network.networks."20-wired" = {
    matchConfig.Name = "end0";
    vlan = [ "vlan10" ];
    networkConfig = { DHCP = "no"; LinkLocalAddressing = "no"; IPv6AcceptRA = false; };
    linkConfig.RequiredForOnline = "no";
  };
  systemd.network.networks."21-vlan10" = {
    matchConfig.Name = "vlan10";
    address = [ "192.0.2.36/23" ];
    networkConfig = { DHCP = "no"; IPv6AcceptRA = false; };
    linkConfig.RequiredForOnline = "no";
  };
  # Online = the Wi-Fi is up; a missing cable must not hold boot.
  systemd.network.wait-online.anyInterface = true;

  users.users.ludorl82 = {
    isNormalUser = true;
    # Console password = KeePass entry "Linux": only its sha-512 hash, seeded
    # by hand (root 600, never in git). Missing file = the account stays
    # locked; SSH is key-only either way.
    hashedPasswordFile = "/var/lib/secrets/ludorl82.hash";
    extraGroups = [ "wheel" "audio" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
    ];
  };
  security.sudo.wheelNeedsPassword = false;
  services.openssh.enable = true;

  # mkForce: nvmd's installer-image builder also sets stateVersion.
  system.stateVersion = lib.mkForce "26.05";
}
