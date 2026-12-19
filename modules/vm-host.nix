# labo.vmHost — a libvirt host whose VMs can be moved, by hand, to another
# vmHost while they run. First slice of "Migrer les VM entre les X11SRA"
# (labo/backlog.md), asked for on 2026-10-08 so that bob or stella can be
# powered off without taking the console (coquille) or win11 down with it.
#
#   ssh bob sudo vm-move coquille vega
#
# No shared storage: `virsh migrate --live --copy-storage-all` streams the
# disk over NBD while the guest runs (the QNAP was ruled out as shared
# storage — it reboots on its own after a firmware update, and a wedged NFS
# mount freezes a host). All four vmHosts (bob, luna, stella, vega) are X11SRA + W-2135, so `host-model`
# guests migrate either way.
#
# DEFINED IN ONE PLACE = THE LOCK. `--persistent --undefinesource` moves the
# definition with the guest; nothing is ever defined on two hosts, so the
# per-host autostart below can never start a second copy.
#
# Trust: each host has its own key in /var/lib/vm-move (generated on the host
# by vm-move-keygen, never in git) and accepts its peers' public keys for the
# `vmmove` user, from their VLAN10 address only. vmmove is in libvirtd (the
# qemu+ssh control connection) and may sudo exactly one thing:
# vm-move-receive, which writes a UEFI vars file for a domain this host does
# NOT define. The migration data itself goes over plain TCP between the two
# VLAN10 addresses, on qemu's 49152-49215 range, opened to the peers only —
# or over the direct cable, when the target is at the other end of one
# (modules/direct-link.nix) and answers there.
{ config, lib, pkgs, ... }:
let
  cfg = config.labo.vmHost;
  self = config.networking.hostName;

  # The fleet's vmHosts. `moveKey` is the host's /var/lib/vm-move/id_ed25519.pub,
  # filled in AFTER the first deploy has generated it (null = not trusted yet).
  # `fastDisk`: its images live on NVMe (~280 MB/s sustained), not on a
  # Example A400 (~55 MB/s once its cache is full; measured 2026-10-23).
  # vm-evacuate ranks peers by it before the cable. stella and vega got a
  # WD SN730 NVMe for their images the same evening (labo.vmHost.imagesLabel,
  # ~1.3 GB/s written), so all four are fast now; the field stays for the
  # next host that is not.
  hosts = {
    bob = {
      address = "192.0.2.129";
      uplink = "eno2";
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      moveKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      fastDisk = true;
    };
    # stella until 2026-10-16 (same machine, same keys; the moveKey comment
    # still says vm-move@stella, it is only a label).
    luna = {
      address = "192.0.2.140";
      uplink = "eno2";
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      moveKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      fastDisk = true;
    };
    # stella and vega joined on 2026-10-19 (same X11SRA + W-2135). Their
    # uplink was eno1 until 2026-10-20, then eno2 like everyone (eno1, the
    # Aquantia, became a direct cable). vm-move still rewrites a guest's
    # untagged macvtap NIC to the target's uplink, should they ever differ.
    stella = {
      address = "192.0.2.98";
      uplink = "eno2";
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      moveKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      fastDisk = true;
    };
    vega = {
      address = "192.0.2.97";
      uplink = "eno2";
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      moveKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
      fastDisk = true;
    };
  };
  peers = lib.filterAttrs (n: _: n != self) hosts;

  virsh = "${pkgs.libvirt}/bin/virsh -c qemu:///system";

  # Peer table for the scripts: "name address uplink direct fast" lines.
  # `direct` is the peer's address on a direct cable from this host
  # (modules/direct-link.nix), "-" when there is none; `fast` is 1 for an
  # NVMe peer (vm-evacuate only; vm-move reads the first four).
  peerTable = pkgs.writeText "vm-move-peers"
    (lib.concatStrings (lib.mapAttrsToList (n: h:
      "${n} ${h.address} ${h.uplink} ${config.labo.directLink.${n} or "-"} ${if h.fastDisk then "1" else "0"}\n") peers));

  vmMove = pkgs.writeShellApplication {
    name = "vm-move";
    runtimeInputs = with pkgs; [ libvirt openssh coreutils gnugrep gnused gawk systemd util-linux iputils ];
    text = builtins.readFile ../scripts/vm-move.sh;
    # The script reads its fixed paths from the environment so the test can
    # point them at fakes.
    runtimeEnv = {
      VM_MOVE_PEERS = "${peerTable}";
      VM_MOVE_KEY = "/var/lib/vm-move/id_ed25519";
      VM_MOVE_UPLINK = hosts.${self}.uplink;
      VM_MOVE_HEADROOM_KIB = toString (4 * 1024 * 1024);
    };
  };

  # The UPS this host listens to, for vm-evacuate's "on battery" check.
  upsMonitors = lib.attrValues config.power.ups.upsmon.monitor;
  ups = if config.power.ups.enable && upsMonitors != [ ] then (lib.head upsMonitors).system else "";

  # On host shutdown, move an always-on VM to a peer instead of saving it
  # here (scripts/vm-evacuate.sh). vm-always-on's ExecStop calls it.
  vmEvacuate = pkgs.writeShellApplication {
    name = "vm-evacuate";
    runtimeInputs = [ vmMove ] ++ (with pkgs; [ libvirt openssh coreutils gawk iputils nut ]);
    text = builtins.readFile ../scripts/vm-evacuate.sh;
    runtimeEnv = {
      VM_MOVE_PEERS = "${peerTable}";
      VM_MOVE_KEY = "/var/lib/vm-move/id_ed25519";
      VM_EVAC_UPS = ups;
    };
  };

  # Receiving end of the NVRAM pre-copy, called by the SOURCE host's vm-move
  # through its stable /run/current-system path (store paths differ between
  # hosts on different revisions). Run by vmmove through sudo with
  # exactly two arguments; refuses anything that is not a plain domain name or
  # a domain this host already defines (that file is live, not a copy).
  vmMoveReceive = pkgs.writeShellScriptBin "vm-move-receive" ''
    set -eu
    export PATH=${lib.makeBinPath [ pkgs.libvirt pkgs.coreutils ]}
    kind="''${1:-}"; vm="''${2:-}"
    case "$vm" in ""|*[!A-Za-z0-9_-]*) echo "denied: bad vm" >&2; exit 1 ;; esac
    [ "$kind" = nvram ] || { echo "denied: bad kind" >&2; exit 1; }
    if virsh -c qemu:///system dominfo "$vm" >/dev/null 2>&1; then
      echo "denied: $vm is defined here" >&2; exit 1
    fi
    d=/var/lib/libvirt/qemu/nvram
    install -d -m 0755 "$d"
    tmp=$(mktemp "$d/.$vm.XXXXXX")
    head -c 67108864 > "$tmp"
    [ -s "$tmp" ] || { rm -f "$tmp"; echo "denied: empty" >&2; exit 1; }
    chmod 0600 "$tmp"
    mv -f "$tmp" "$d/''${vm}_VARS.fd"
  '';
in
{
  imports = [ ./direct-link.nix ];

  options.labo.vmHost = {
    enable = lib.mkEnableOption "moving VMs to and from the other vmHosts";
    alwaysOn = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        VMs that must run somewhere at all times. Whichever host defines one
        saves it to disk on shutdown and resumes it on boot (cold-starts it if
        there is no save — an unclean power loss). A host that does not
        define it does nothing.
      '';
    };
    evacuate = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        VMs moved to a peer on host shutdown, after the alwaysOn ones (k3s
        workers: their pods stay up). Unlike alwaysOn, one that cannot move
        is NOT saved: libvirt-guests shuts it down as before, since a k3s
        node must rejoin cold, not resume with a stale clock. Only those
        running here are moved.
      '';
    };
    vncProxies = lib.mkOption {
      type = lib.types.attrsOf lib.types.port;
      default = { };
      example = { win11 = 5903; };
      description = ''
        VM name -> fixed port on this host's VLAN10 address, proxied to the
        VM's QEMU VNC console (dynamic display, localhost only). Resolved per
        connection, so it answers on whichever host currently runs the VM.
      '';
    };
    imagesLabel = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "vm-images";
      description = ''
        Label of an ext4 filesystem to mount on /var/lib/libvirt/images, for
        a host whose root disk is too slow for the VM images (vega and
        stella, SATA Example A400, since 2026-10-23). The path stays the
        same as on every other vmHost, since `--copy-storage-all` writes the
        disk where the source has it. Formatted by hand (one ext4 partition,
        `mkfs.ext4 -L <label>`), not by disko. The mount is `nofail`, so a
        dead disk never keeps the host from booting. libvirtd then refuses
        to start, instead of running guests from the root disk underneath
        and copying moved disks onto it. null keeps the images on the root
        filesystem (bob, luna: NVMe root).
      '';
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [ {
    assertions = [{
      assertion = hosts ? ${self};
      message = "labo.vmHost: ${self} is not in modules/vm-host.nix's host table";
    }];

    # SAME MICROCODE on every vmHost. A guest started on a host whose microcode
    # reports a fix (stella: 0x2007006, GDS mitigated) inherits the matching
    # CPUID bit (`gds-no`), and libvirt then refuses to move it to a host that
    # lacks it (bob: 0x2006d05, "Vulnerable: No microcode") — seen on
    # 2026-10-08 with worker5 and win11. bob had never enabled this. Early
    # microcode loads at boot only: a host picks it up at its next reboot.
    hardware.cpu.intel.updateMicrocode = true;

    virtualisation.libvirtd.enable = true;
    # win11 has a vTPM; it must be able to land on any vmHost.
    virtualisation.libvirtd.qemu.swtpm.enable = true;

    environment.systemPackages = [ vmMove vmMoveReceive vmEvacuate ];

    users.groups.vmmove = { };
    users.users.vmmove = {
      isSystemUser = true;
      group = "vmmove";
      extraGroups = [ "libvirtd" ];
      # libvirt's qemu+ssh runs virt-ssh-helper (or nc) through a shell.
      useDefaultShell = true;
      home = "/var/empty";
      openssh.authorizedKeys.keys = lib.mapAttrsToList
        (_: h: ''from="${h.address}",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty ${h.moveKey}'')
        (lib.filterAttrs (_: h: h.moveKey != null) peers);
    };
    security.sudo.extraRules = [{
      users = [ "vmmove" ];
      commands = [{ command = "/run/current-system/sw/bin/vm-move-receive"; options = [ "NOPASSWD" ]; }];
    }];
    # Peers' host keys, so the root-run migration never meets a TOFU prompt.
    programs.ssh.knownHosts = lib.mapAttrs' (n: h: lib.nameValuePair "vm-move-${n}" {
      hostNames = [ n "${n}.lab.example" h.address ];
      publicKey = h.hostKey;
    }) peers;

    systemd.services.vm-move-keygen = {
      description = "Generate this host's vm-move SSH key";
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        install -d -m 0700 /var/lib/vm-move
        [ -f /var/lib/vm-move/id_ed25519 ] || ${pkgs.openssh}/bin/ssh-keygen -q -t ed25519 -N "" \
          -C "vm-move@${self}" -f /var/lib/vm-move/id_ed25519
      '';
    };

    # The images pool exists on every vmHost (bob had one by hand; stella had
    # none), so a moved disk has a volume to land in.
    # The pool's directory: libvirt does not create it, and a host that never
    # ran a guest (stella, 2026-10-19) has none, so pool-start failed.
    systemd.tmpfiles.rules = [ "d /var/lib/libvirt/images 0711 root root -" ];
    systemd.services.vm-move-pool = {
      description = "Ensure the libvirt 'images' pool exists";
      wantedBy = [ "multi-user.target" ];
      after = [ "libvirtd.service" "systemd-tmpfiles-setup.service" ];
      requires = [ "libvirtd.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      script = ''
        ${virsh} pool-info images >/dev/null 2>&1 || {
          ${virsh} pool-define-as images dir --target /var/lib/libvirt/images
          ${virsh} pool-autostart images
        }
        ${virsh} pool-info images | grep -q 'State:.*running' || ${virsh} pool-start images
      '';
      path = [ pkgs.gnugrep ];
    };

    # Migration + NBD ports, from the peers' VLAN10 addresses only.
    networking.firewall.extraCommands = lib.concatStrings (lib.mapAttrsToList (_: h: ''
      iptables -A nixos-fw -p tcp -s ${h.address} --dport 49152:49215 -j nixos-fw-accept
    '') peers) + lib.concatStrings (lib.mapAttrsToList (_: port: ''
      for net in 192.0.2.0/23 203.0.113.0/23 198.18.0.0/24 198.18.1.0/24; do
        iptables -A nixos-fw -p tcp -s "$net" --dport ${toString port} -j nixos-fw-accept
      done
    '') cfg.vncProxies);

    # Always-on VMs: on host shutdown, MOVE them to a peer (vm-evacuate,
    # since 2026-10-23: coquille and win11 must never be unavailable); save
    # to disk only those that could not move, resume (or cold start) those on
    # boot — and only the ones THIS host defines. Generalises bob's former
    # vm-suspend-coquille, and keeps its two hard-won properties:
    #  - restartIfChanged = false: a deploy that changes this unit must not
    #    run its STOP (a managedsave) mid-switch — that cut the console from
    #    20:51 to 21:28 on 2026-09-30.
    #  - after libvirt-guests: its stop runs first, so guests are saved before
    #    libvirt-guests' own onShutdown policy reaches them.
    # And, for the move: after network-online, so the network is still up
    # while the stop runs.
    # The workers in `evacuate` follow, on the same deadline; one that does
    # not move is left to libvirt-guests (a clean shutdown).
    systemd.services.vm-always-on = lib.mkIf (cfg.alwaysOn ++ cfg.evacuate != [ ]) {
      description = "Keep ${lib.concatStringsSep ", " (cfg.alwaysOn ++ cfg.evacuate)} running across host power-cycles";
      wantedBy = [ "multi-user.target" ];
      restartIfChanged = false;
      after = [ "libvirtd.service" "libvirt-guests.service" "vm-move-pool.service" "network-online.target" ];
      # wants, NOT requires: systemd propagates a stop or restart of a
      # required unit to this one, and this one's stop is a managedsave. With
      # requires, `systemctl restart libvirtd` (needed once on bob so the
      # daemon finds swtpm) would have saved coquille. Ordering stays `after`.
      wants = [ "libvirtd.service" "network-online.target" ];
      path = [ pkgs.libvirt pkgs.gnugrep ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Live moves (coquille 34 GB and win11 38 GB of disk, about 5-7 min
        # each over the switch to an NVMe, then the workers, 12-21 GB) or two
        # 16 GiB RAM images, in turn. Under poweroff.target's own 30 min,
        # after which systemd forces the power-off.
        TimeoutStopSec = "1500s";
        # `virsh start` on a domain with a managed save resumes it; without
        # one it boots cold. Domains not defined here are skipped.
        ExecStart = pkgs.writeShellScript "vm-always-on-start" ''
          for vm in ${lib.escapeShellArgs cfg.alwaysOn}; do
            ${virsh} dominfo "$vm" >/dev/null 2>&1 || continue
            [ "$(${virsh} domstate "$vm" 2>/dev/null)" = running ] && continue
            ${virsh} start "$vm" || true
          done
        '';
        # vm-evacuate keeps two minutes of the deadline for the saves.
        ExecStop = pkgs.writeShellScript "vm-always-on-save" ''
          deadline=$(( $(date +%s) + 1380 ))
          for vm in ${lib.escapeShellArgs cfg.alwaysOn}; do
            [ "$(${virsh} domstate "$vm" 2>/dev/null)" = running ] || continue
            VM_EVAC_DEADLINE=$deadline ${vmEvacuate}/bin/vm-evacuate "$vm" && continue
            [ "$(${virsh} domstate "$vm" 2>/dev/null)" = running ] || continue
            ${virsh} managedsave "$vm" || true
          done
          for vm in ${lib.escapeShellArgs cfg.evacuate}; do
            VM_EVAC_DEADLINE=$deadline ${vmEvacuate}/bin/vm-evacuate "$vm" || true
          done
        '';
      };
    };
  }
  {
    # Fixed-port VNC consoles, LAN (VLAN10/50) + VPN sources only, IPv4 — the
    # pattern stella's arcade proxies use, moved here so it follows the VM.
    systemd.sockets = lib.mapAttrs' (vm: port: lib.nameValuePair "${vm}-vncproxy" {
      wantedBy = [ "sockets.target" ];
      socketConfig = { ListenStream = "${hosts.${self}.address}:${toString port}"; Accept = true; FreeBind = true; };
    }) cfg.vncProxies;
    systemd.services = lib.mapAttrs' (vm: _: lib.nameValuePair "${vm}-vncproxy@" {
      serviceConfig = {
        ExecStart = pkgs.writeShellScript "${vm}-vncproxy" ''
          d=$(${virsh} vncdisplay ${vm} 2>/dev/null | ${pkgs.gnused}/bin/sed 's/.*://')
          [ -n "$d" ] || exit 1
          exec ${pkgs.socat}/bin/socat - TCP4:127.0.0.1:$((5900 + d))
        '';
        StandardInput = "socket";
        StandardOutput = "socket";
      };
    }) cfg.vncProxies;
  } (lib.mkIf (cfg.imagesLabel != null) {
    fileSystems."/var/lib/libvirt/images" = {
      device = "/dev/disk/by-label/${cfg.imagesLabel}";
      fsType = "ext4";
      options = [ "nofail" "x-systemd.device-timeout=30s" ];
    };
    systemd.services.libvirtd.unitConfig.RequiresMountsFor = "/var/lib/libvirt/images";
  }) ]);
}
