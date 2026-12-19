## Minimal, networked, SSH-reachable base for vega's NixOS
## conversion (2026-07-24). The md RAID5 media array + data-vg came back
## on 2026-09-16 (see the "Ubuntu-era media RAID" block below), and the
## two NTFS media disks and backup-vg the same day. Still deliberately
## NOT covered: MakeMKV + Blu-ray ripping tooling, and the alloy log-shipping
## container that ran under docker on the old Ubuntu install - a
## follow-up phase, tracked separately, not silently dropped.
##
## hardware-configuration.nix (imported below) carries the initrd
## storage-controller modules (ahci/sd_mod/etc.) - omitting those the
## first time made the install unbootable (initrd couldn't mount root).
##
## Networking uses systemd-networkd with the exact VLAN10 config already
## proven to reach 192.0.2.97 in the kexec installer, rather than the
## scripted-networking form used in the first (never-booted, untested)
## attempt - lower risk of coming up unreachable on a box we can't see
## the console of.
{ config, pkgs, ... }:
{
  imports = [ ./hardware-configuration.nix ../../modules/k3s-agent.nix ../../modules/private-ca.nix ../../modules/ups-client.nix ../../modules/caps-ctrl.nix ../../modules/vm-host.nix ../../modules/frigate-host.nix ../../modules/bob-livekit-host.nix ];
  ## gpu=nvidia since 2026-10-24, for Frigate (k3s-iac frigate/ prefers
  ## luna, stella and vega over bob, whose cards are Ollama's). --node-label
  ## only takes effect at first registration: vega was registered without
  ## it, so it was applied once by hand (`kubectl label node vega
  ## gpu=nvidia`); the flag keeps a reinstall labelled.
  services.k3s.extraFlags = [ "--node-ip=192.0.2.97" "--node-label=gpu=nvidia" ];

  networking.hostName = "vega";
  # Routage par source pour la patte VLAN50 : voir modules/dual-homed-routing.nix.
  # RTX 3050 6 Go (GA107, 10de:2584), put in on 2026-10-19: the 6 Go one that
  # left luna, not luna's 8 Go GA106 2507 — same name, different card (see
  # scripts/gpu-discovery.py). Held by the host, not passed through. Found by
  # the gpu-discovery drift check the next morning. On nouveau until
  # 2026-10-24, the NVIDIA driver since, for k3s (Frigate).
  labo.gpus = [
    { slot = "65:00.0"; id = "10de:2584"; audioId = "10de:2291"; model = "RTX 3050"; die = "GA107"; vram = "6 Go"; }
  ];

  ## Same NVIDIA + container-toolkit setup as stella (see the comments there
  ## for the two PATH traps): the driver, the CDI spec the pod's
  ## `runtimeClassName: nvidia-cdi` consumes, and the runtime binaries on the
  ## k3s unit's PATH so k3s registers its nvidia runtimes.
  nixpkgs.config.allowUnfree = true;
  hardware.graphics.enable = true;
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    package = import ../../modules/nvidia-driver.nix {
      inherit (config.boot.kernelPackages) nvidiaPackages;
    };
    open = false;
    modesetting.enable = true;
    nvidiaSettings = false;
  };
  hardware.nvidia-container-toolkit.enable = true;
  systemd.services.k3s.path = [
    pkgs.nvidia-container-toolkit.tools
    pkgs.nvidia-container-toolkit
    pkgs.runc
  ];

  labo.dualHomed = {
    enable = true;
    octet = 97;
    vlan10Network = "30-mvhost";
    vlan50Network = "25-mvhost50";
  };
  networking.useNetworkd = true;
  networking.useDHCP = false;

  systemd.network = {
    enable = true;
    netdevs."10-vlan10" = {
      netdevConfig = { Name = "vlan10"; Kind = "vlan"; };
      vlanConfig.Id = 10;
    };
    ## macvtap host<->guest fix, mirroring bob (which hosts worker3 the same
    ## way this host hosts worker4). A macvtap guest CANNOT talk to the host
    ## stack on its own parent interface - that's a kernel-level property of
    ## macvtap, not a firewall or routing problem, so no rule fixes it. The
    ## workaround is to move the host's own address onto a MACVLAN over the
    ## same parent, which joins the same L2 domain the guest is on.
    ##
    ## Symptom without this: worker4 cannot ping vega (either address),
    ## vega cannot ping worker4, and - the part that actually hurts -
    ## flannel traffic between the two k3s nodes is silently dropped, so pods
    ## on vega (cronicle, traefik svclb, metrics-server) can't reach
    ## pods on worker4.
    ##
    ## Both VLANs need it, because worker4 has a macvtap on EACH parent:
    ## net0 on `vlan10`, net1 on the untagged `eno2`. bob originally only got
    ## the vlan10 half, which left worker3 unable to reach bob on VLAN50.
    netdevs."15-mvhost" = {
      netdevConfig = { Name = "mvhost"; Kind = "macvlan"; };
      macvlanConfig.Mode = "bridge";
    };
    netdevs."16-mvhost50" = {
      netdevConfig = { Name = "mvhost50"; Kind = "macvlan"; };
      macvlanConfig.Mode = "bridge";
    };
    # Untagged = VLAN50. Parents both the tagged vlan10 netdev and the
    # VLAN50 macvlan; carries no address itself (it moved to mvhost50).
    # The uplink is eno2 (Intel I219-LM) since 2026-10-20, as on bob and luna:
    # eno1, the Aquantia AQC108, is freed for a direct 5 G cable to stella
    # (modules/direct-link.nix).
    networks."10-eno2" = {
      matchConfig.Name = "eno2";
      vlan = [ "vlan10" ];
      macvlan = [ "mvhost50" ];
      networkConfig.DHCP = "no";
      linkConfig.RequiredForOnline = "no";
    };
    # vlan10 now just parents the macvlan + brings the link up - no IP here.
    networks."20-vlan10" = {
      matchConfig.Name = "vlan10";
      macvlan = [ "mvhost" ];
      networkConfig.DHCP = "no";
      linkConfig.RequiredForOnline = "no";
    };
    # vega's VLAN50 address, on the macvlan. Secondary: address only,
    # deliberately NO gateway, so the default route stays exclusively on
    # VLAN10 - that's also what keeps aws reachable over the WireGuard
    # tunnel (a VLAN50 default route would send tunnel replies out the
    # wrong interface).
    networks."25-mvhost50" = {
      matchConfig.Name = "mvhost50";
      address = [ "203.0.113.97/23" ];
      networkConfig.DHCP = "no";
      linkConfig.RequiredForOnline = "no";
    };
    # vega's actual VLAN10 address, on the macvlan. The only interface
    # with a gateway. IPv6 follows the hex(last-octet) convention (97 ->
    # 0x61); the v6 default route comes from pfSense's RA.
    networks."30-mvhost" = {
      matchConfig.Name = "mvhost";
      address = [
        "192.0.2.97/23"
        "2001:db8:50:a::61/64"
      ];
      routes = [ { Gateway = "192.0.2.254"; } ];
      networkConfig = { DHCP = "no"; DNS = "192.0.2.254"; IPv6AcceptRA = true; };
      # "~." makes pfSense's Unbound the resolver for *everything*. Without
      # it systemd-resolved falls back to its built-in public servers
      # (1.1.1.1 & co.), which cannot resolve the internal lab.example zone:
      # public names work, every homelab name is NXDOMAIN. Same trap as
      # worker5 and encodeur.
      domains = [ "lab.example" "example.com" "~." ];
    };
  };
  networking.search = [ "lab.example" "example.com" ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  users.users.ludorl82 = {
    isNormalUser = true;
    # Console password (iKVM, rack screen) = KeePass entry "Linux", asked for
    # on 2026-10-09. Only its sha-512 HASH, seeded by hand on the host (root
    # 600, never in git: the repo is published sanitized and a published hash
    # can be cracked offline). sudo does not ask for it (wheelNeedsPassword =
    # false) and SSH stays key-only. Missing file = the account stays locked.
    hashedPasswordFile = "/var/lib/secrets/ludorl82.hash";
    extraGroups = [ "wheel" "libvirtd" "kvm" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
    ];
  };
  security.sudo.wheelNeedsPassword = false;

  services.openssh.enable = true;

  # libvirt/qemu-kvm host - vega hosts the worker4 NixOS VM (macvtap
  # on the vlan10 interface), same role it had under Ubuntu. virt-manager
  # provides the virt-install CLI for defining domains imperatively (virsh
  # comes from libvirtd itself; OVMF/UEFI firmware ships by default now).
  virtualisation.libvirtd.enable = true;
  # On host power-off, gracefully ACPI-shut-down guests (worker4), and cold-start
  # them on boot. worker4 is a k3s node: a clean shutdown + cold rejoin is
  # correct — suspend/resume would leave it with a stale clock, dead API-server
  # watches and etcd-lease churn. Its HA "off" is a `systemctl poweroff` over SSH
  # (vega has no BMC since its move to an X11SRA), so this hook runs. See the fleet HA power-switch work.
  virtualisation.libvirtd.onShutdown = "shutdown";
  virtualisation.libvirtd.onBoot = "start";
  environment.systemPackages = with pkgs; [ virt-manager ];
  # vmHost since 2026-10-19 (modules/vm-host.nix): worker4 can leave, and
  # coquille, win11, worker3 and worker5 can come. alwaysOn follows bob and luna.
  labo.vmHost = { enable = true; alwaysOn = [ "coquille" "win11" "robin" ]; evacuate = [ "worker3" "worker4" "worker5" ]; vncProxies.win11 = 5903; };
  ## VM images on the WD SN730 NVMe since 2026-10-23 (#236). The root
  ## Example A400 sustained ~35 MiB/s of writes here, and a live migration
  ## into vega was bound by that, not by the 5 G cable to stella (labo
  ## history.md, 2026-10-21). Measured on the NVMe: 1289 MiB/s; worker4 from
  ## stella went from 7 min 28 to 56 s.
  labo.vmHost.imagesLabel = "vm-images";

  ## --- Ubuntu-era media RAID (adopted 2026-09-16) -----------------------
  ##
  ## Found dormant while hunting for lost voice clips: the old install's
  ## RAID5 `eventreur.lab.example:0` (sdg+sdh+sdj, 3x2.7T) is one PV of
  ## `data-vg`, together with sde+sdf which serve as a dm-cache
  ## (writethrough) in front of the single LV `media` (5.46T ext4: 1.4T of
  ## 3D Blu-ray ISOs + TV3D). Last written 2026-07-24, the eve of the
  ## reimage; nothing here has touched it since, and the user wants it kept.
  ##
  ## Three things the stock config lacked, each found by trying to read it:
  ##  - no mdadm in the closure (`boot.swraid`), so the array never assembled;
  ##  - no dm-cache module loaded ("cache target support missing from
  ##    kernel?"), so lvm refused to activate the cached LV;
  ##  - no cache_check binary, which lvm only warns about - `boot.thin` is
  ##    the NixOS knob that wires thin-provisioning-tools into lvm.conf for
  ##    both thin AND cache LVs, hence its otherwise odd presence here.
  ## Assembly is by array UUID, not by /dev/sdX: the letters shuffle at boot.
  ## `nofail`: a media shelf must never keep the k3s node from booting.
  boot.swraid.enable = true;
  boot.swraid.mdadmConf = ''
    ARRAY /dev/md/eventreur:0 metadata=1.2 UUID=df21479c:50d2bc25:fe2369f2:4ca93dd0
    MAILADDR root
  '';
  ## dm-cache is loaded in the INITRD, not with boot.kernelModules. Loaded in
  ## stage 2 it races udev: md0 assembles, LVM's event autoactivation fires
  ## (`vgchange -aay --autoactivation event data-vg`) before
  ## systemd-modules-load has inserted the module, fails with "cache target
  ## support missing from kernel?", and never retries — so /mnt/media stayed
  ## unmounted after every boot from 2026-09-27 to 2026-10-19 until someone
  ## ran vgchange by hand. Present from stage 1, it is there before any event.
  boot.initrd.kernelModules = [ "dm-cache" "dm-cache-smq" ];
  services.lvm.boot.thin.enable = true;
  fileSystems."/mnt/media" = {
    device = "/dev/disk/by-uuid/00000000-0000-0000-0000-000000000000";
    fsType = "ext4";
    options = [ "nofail" "x-systemd.device-timeout=90s" ];
  };

  ## The two 7.3 TB NTFS disks from the same era, labelled ISO1 (sda1:
  ## `tvs`, 3.7 TB) and ISO2 (sdc2: `mvs` 2.5 TB + `tvs` 3.8 TB) - the old
  ## Plex library, ripped on Windows back in the day, which is why they are
  ## NTFS. Kernel `ntfs3` driver (no ntfs-3g/FUSE): read-write, and it is
  ## what worked when they were first read back. Ownership is mapped to
  ## ludorl82 since NTFS carries no POSIX ids; same `nofail` rule as above.
  fileSystems."/mnt/iso1" = {
    device = "/dev/disk/by-uuid/1EBAC174BAC148CB";
    fsType = "ntfs3";
    options = [ "nofail" "uid=1000" "gid=100" "umask=002" "x-systemd.device-timeout=30s" ];
  };
  fileSystems."/mnt/iso2" = {
    device = "/dev/disk/by-uuid/1698E31098E2ECE5";
    fsType = "ntfs3";
    options = [ "nofail" "uid=1000" "gid=100" "umask=002" "x-systemd.device-timeout=30s" ];
  };

  ## backup-vg/backup-lv, 128 GB ext4 on the sdb2 SSD: the Blu-ray scratch
  ## space (`2d_temp`, `3d_temp`, `BD3D2MK3D`) - the same layout bob and
  ## encodeur carry on their own SATA SSDs. Plain LVM, activated by the
  ## default lvm udev rules; nothing exotic, unlike data-vg above.
  fileSystems."/mnt/backup" = {
    device = "/dev/disk/by-uuid/00000000-0000-0000-0000-000000000000";
    fsType = "ext4";
    options = [ "nofail" "x-systemd.device-timeout=30s" ];
  };

  ## The three media shelves above, shared with stella over the direct 5 G
  ## cable (2026-10-23, modules/direct-link.nix): stella has the Blu-ray
  ## drives and the encoding scratch, vega the shelves. Exported to stella's
  ## cable address only, and reachable nowhere else: eno1 is the only
  ## interface the firewall trusts for it (no openFirewall). `mp` exports a
  ## shelf only while it is a mount point, so a shelf that failed to mount
  ## (nofail, like /mnt/media on 2026-10-23 with a RAID disk unplugged) is
  ## refused instead of letting stella write into the bare directory on the
  ## root SSD. Explicit fsid: ntfs3 has no UUID that nfsd can use.
  ## Same uid on both hosts (ludorl82 = 1000), so plain sys security.
  services.nfs.server = {
    enable = true;
    exports = let stella = config.labo.directLink.stella; in ''
      /mnt/media ${stella}(rw,sync,no_subtree_check,mp,fsid=101)
      /mnt/iso1  ${stella}(rw,sync,no_subtree_check,mp,fsid=102)
      /mnt/iso2  ${stella}(rw,sync,no_subtree_check,mp,fsid=103)
    '';
  };

  system.stateVersion = "26.05";
}
