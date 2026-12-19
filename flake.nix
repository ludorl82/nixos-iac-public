{
  description = "NixOS host configs for the homelab bare-metal fleet, installed via nixos-anywhere";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # A second, PINNED nixpkgs used by bob alone, for Ollama only: a9cee089
    # is the nixpkgs cp-1 commit "ollama: 0.40.19 -> 0.40.21" (2026-12-05).
    # 0.40.21 is the first Ollama that knows Qwen4-35B-A3B (llama.cpp b12973);
    # nixos-unstable was still at 0.40.18 that day. Drop this input, and the
    # pkgsOllama line in bob's module list, once nixos-unstable carries
    # Ollama >= 0.40.21 -- the rest of the fleet never reads it.
    nixpkgs-ollama.url = "github:NixOS/nixpkgs/a9cee089ef12b87a885c0b5815cab8c9c2e0f5b3";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # worker1/worker2 are Pi 5s - that hardware doesn't use disko at all,
    # see hosts/worker2/configuration.nix for why.
    nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi/main";
    # Provides the kexec-installer module we extend into a custom, VLAN-aware
    # kexec image (see hosts/vega/kexec-network.nix for why the stock
    # one can't be used on a VLAN-tagged host).
    nixos-images.url = "github:nix-community/nixos-images";
    # GitOps deployment: each enrolled host polls this repo's cp-1 branch,
    # builds its own config and switches (see modules/comin.nix). Pinned to a
    # release tag; bump deliberately.
    comin = {
      url = "github:nlewo/comin/v0.14.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The MacBook is the one host in the fleet that is not NixOS. nix-darwin
    # gives it the same declarative treatment; home-manager owns the dotfiles
    # that the bash scripts used to copy and symlink.
    #
    # Two things this host does NOT get, on purpose:
    #   - comin. There is no darwin equivalent, so this one is switched by
    #     hand: darwin-rebuild switch --flake .#macbook
    #   - the work Mac. Installing nix on macOS needs a /nix volume and root,
    #     which a managed machine will not allow; that one keeps
    #     .shell-scripts/scripts/upgrade_mac.sh, which touches nothing outside
    #     $HOME and calls no sudo.
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/cp-1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Secrets encrypted in the repo (secrets/), decrypted on each host with
    # its own SSH host key. Pilot on worker2 (2026-12-17); see secrets/secrets.nix.
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, nixpkgs-ollama, disko, nixos-raspberrypi, nixos-images, comin
            , nix-darwin, home-manager, agenix }@inputs:
    let
      # The one module every host in the fleet gets. Stamps each host with the
      # git revision that built it and wires in the driftcheck user
      # (modules/drift-check.nix); self.rev is unset when the tree is dirty --
      # the nightly drift check will rightly flag such builds. Also carries the
      # nix daemon settings that let deploys be pushed between hosts
      # (modules/nix-settings.nix).
      commonModule = { lib, config, ... }: {
        imports = [
          # Secrets encrypted in the repo (secrets/), decrypted at activation
          # with the host\'s SSH key. Inert on a host that declares none.
          agenix.nixosModules.default
          ./modules/drift-check.nix
          ./modules/nix-settings.nix
          # Weekly store GC + optimise: without it worker1 ran out of inodes
          # and comin could no longer pull (modules/nix-gc.nix).
          ./modules/nix-gc.nix
          # Declares `labo.gpus` for every host, so the option exists whether
          # or not a machine has a card — a host-specific option would mean
          # emit-fleet.py could not tell "no cards" from "nobody declared".
          ./modules/labo-gpus.nix
          # Routage par source pour la patte VLAN50 des hotes bi-residents.
          # Importe partout comme labo-gpus, INERTE tant qu'un hote ne pose
          # pas labo.dualHomed.enable (modules/dual-homed-routing.nix).
          ./modules/dual-homed-routing.nix
        ];
        system.configurationRevision = self.rev or "dirty";
        # ludorl82's user manager stays up (2026-10-25). Without lingering,
        # systemd starts user@1000 at each login and stops it when the last
        # session closes, and the jumphost opens a session every few seconds
        # (Home Assistant's power-ctl reads VM states with `ssh <host> sudo
        # virsh domstate`: ~1,260 logins an hour on bob). A comin switch
        # restarts the USER units too; when it lands while user@1000 is
        # stopping, it fails with "Connection is closed", and comin reports
        # the deploy FAILED although the system generation is active. Seen on
        # bob 3x, luna 4x, stella 2x, worker3 1x in October. Every host but
        # arcade1 declares ludorl82 (arcade1's user is player-01): setting the
        # option there would declare a half user and fail evaluation.
        users.users = lib.mkIf (config.networking.hostName != "arcade1") {
          ludorl82.linger = true;
        };
        # SSH by key only, fleet-wide (2026-10-18). The NixOS default accepts
        # passwords, and since 2026-10-09 ludorl82 has a real console password
        # (KeePass "Linux", hashedPasswordFile) on several hosts: it must stay
        # a console/iKVM password, not something guessable over the network.
        # Every host authorizes ludorl82@console; checked before flipping.
        services.openssh.settings = {
          PasswordAuthentication = false;
          KbdInteractiveAuthentication = false;
        };
      };
    in {
    # The MacBook Air M2. Switched by hand, see the nix-darwin input above.
    # Its files live under darwin/, not hosts/: emit-topology.py requires every
    # hosts/ directory to match a nixosConfiguration, and that invariant is
    # worth more than the convenience of one shared folder. A laptop also has
    # no business on an infrastructure diagram.
    darwinConfigurations.macbook = nix-darwin.lib.darwinSystem {
      system = "aarch64-darwin";
      modules = [
        ./darwin/macbook/configuration.nix
        home-manager.darwinModules.home-manager
        {
          # The revision stamp every other host carries, so drift-ctl and the
          # fleet inventory can read this one the same way.
          system.configurationRevision = self.rev or "dirty";
          home-manager.useGlobalPkgs = true;
          home-manager.useUserPackages = true;
          home-manager.users.ludorl82 = import ./darwin/macbook/home.nix;
        }
      ];
    };

    nixosConfigurations.vega = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/vega/disko-config.nix
        ./hosts/vega/configuration.nix
      ];
    };

    # kiosque: the rack's screen on its own X9SCM-F (2026-10-14), so stella's
    # reboots no longer take it down. Bare host for now; see
    # hosts/kiosque/configuration.nix. Installed from packages.installer-vega
    # (same board, DHCP on the native VLAN), then nixos-anywhere.
    nixosConfigurations.kiosque = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/kiosque/disko-config.nix
        ./hosts/kiosque/configuration.nix
      ];
    };

    # stella: X11SRA-RF k3s GPU node, `encodeur` until 2026-10-17 (same disks).
    # comin picks its configuration BY HOSTNAME: until the host has switched
    # and rebooted under its new name it still asks for `encodeur`, so the
    # alias below points the old name at the same derivation. Remove it once
    # the host runs as stella (same recipe as stella -> ludotheque, #185/#186).
    nixosConfigurations.stella = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/stella/disko-config.nix
        ./hosts/stella/configuration.nix
      ];
    };
    # Renamed 2026-10-18 (neutral FR/EN names): eventreur -> vega, ludotheque ->
    # luna. comin picks its configuration by hostname, so the old names stay
    # as aliases until both hosts run under the new ones.
    # The host ran briefly (2026-10-18) under an interim name before vega; comin
    # on it still looks that name up until its next switch. Stripped from the
    # public flake with the other aliases.

    # aws is the EC2 instance - sole k3s control-plane/etcd + WireGuard hub
    # + the KeePass/Kuma/ntfy docker stacks. Converted in place with the
    # STOCK kexec (single DHCP ENI, no VLANs - none of the custom kexec
    # machinery the homelab hosts needed); state restored via --extra-files.
    #
    # Enrolled in comin LAST (2026-07-30, its own commit, etcd snapshot
    # pre-comin-20260730 taken first): it is the sole control-plane, so a bad
    # unattended deploy here takes the host that would have fixed it.
    # Recovery: EC2 serial console + boot the previous generation. It also
    # gets build-limits.nix — on a 4 GB t3a.medium carrying etcd, a build
    # must lose to the control plane, never the reverse.
    nixosConfigurations.aws = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./modules/build-limits.nix
        ./hosts/aws/disko-config.nix
        ./hosts/aws/configuration.nix
      ];
    };

    nixosConfigurations.bob = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        # Ollama (server + CLI) comes from the pinned second nixpkgs; see the
        # nixpkgs-ollama input above. Unfree because of the CUDA build.
        { _module.args.pkgsOllama = import nixpkgs-ollama {
            system = "x86_64-linux"; config.allowUnfree = true; }; }
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/bob/disko-config.nix
        ./hosts/bob/configuration.nix
      ];
    };

    # luna (stella until 2026-10-16): same board as bob (X11SRA-RF), converted from Windows 11 +
    # Hyper-V 2026-08-16. Deliberately NO k3s-agent import — it is the
    # gaming host and its GPUs go to vfio; see hosts/luna/configuration.nix.
    # Renamed stella -> ludotheque on 2026-10-16, then ludotheque -> luna on
    # 2026-10-18 (same machine). The
    # transitional nixosConfigurations.stella alias (comin picks its
    # configuration by hostname) was removed once the host ran as luna;
    # the name stella is free for another machine.
    nixosConfigurations.luna = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/luna/disko-config.nix
        ./hosts/luna/configuration.nix
      ];
    };


    # worker4 is a libvirt VM on vega (macvtap on vlan10). Plain
    # x86_64 + disko on the virtio /dev/vda; guest is untagged on VLAN10.
    nixosConfigurations.worker4 = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/worker4/disko-config.nix
        ./hosts/worker4/configuration.nix
      ];
    };

    # worker5 is a CPU-only k3s worker VM (4 vCPU / 4 GiB), recreated on
    # stella on 2026-10-08 and movable between the X11SRA hosts (vm-move).
    nixosConfigurations.worker5 = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/worker5/disko-config.nix
        ./hosts/worker5/configuration.nix
      ];
    };

    # robin is Bob's phone line: Asterisk alone in a small always-on VM,
    # created on vega on 2026-10-29 (off worker2, the jumphost).
    nixosConfigurations.robin = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/robin/disko-config.nix
        ./hosts/robin/configuration.nix
      ];
    };

    # arcade1 is the first gaming VM: a libvirt guest on stella with the RTX
    # 3060 passed through (macvtap on vlan10 + eno2). GNOME + Steam/Proton for
    # Civ 7, streamed with Steam Remote Play. NixOS, not Windows — a full
    # fleet member. Not a k3s node (it owns a GPU and wants low latency).
    nixosConfigurations.arcade1 = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/arcade1/disko-config.nix
        ./hosts/arcade1/configuration.nix
      ];
    };

    # arcade2: second gaming VM on stella. Created 2026-08-17 before its GPU
    # exists — a spare RTX 3050 gets added + passed through when the user is
    # back from vacation (gpu flag in hosts/arcade2/configuration.nix).
    nixosConfigurations.arcade2 = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/arcade2/disko-config.nix
        ./hosts/arcade2/configuration.nix
      ];
    };

    # worker3 is a libvirt VM on bob (macvtap on vlan10), same as worker4.
    # It was the comin canary (2026-07-30, pre-enrollment snapshot on bob);
    # the rest of the home fleet followed the same day.
    nixosConfigurations.worker3 = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/worker3/disko-config.nix
        ./hosts/worker3/configuration.nix
      ];
    };

    # coquille: the console VM on bob (jumphost/console split 2026-08-07) —
    # same libvirt/macvtap shape as worker3, but NOT a k3s agent: it is the
    # interactive admin workspace, moved off the 4 GiB worker2 Pi.
    nixosConfigurations.coquille = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        commonModule
        disko.nixosModules.disko
        comin.nixosModules.comin
        ./modules/comin.nix
        ./hosts/coquille/disko-config.nix
        ./hosts/coquille/configuration.nix
      ];
    };

    # worker1 (Pi5) bootable image via nvmd's own image builder - the same
    # mechanism behind installerImages.rpi5 that we proved boots on worker2.
    # For a Pi the flashed image IS the running system (there's no separate
    # install-to-disk step), so this bakes worker1's config into a bootable
    # image. It carries some installer conveniences (console autologin,
    # first-boot partition expand); once worker1 is up + reachable over SSH
    # we can nixos-rebuild it to the plain config to shed those. sdImage at
    # nixosConfigurations.worker1.config.system.build.sdImage.
    nixosConfigurations.worker1 = nixos-raspberrypi.lib.nixosInstaller {
      specialArgs = inputs;
      modules = [
        commonModule
        nixos-raspberrypi.inputs.nixos-images.nixosModules.sdimage-installer
        ({ config, lib, modulesPath, ... }: {
          disabledModules = [ (modulesPath + "/installer/sd-card/sd-image-aarch64-installer.nix") ];
          image.baseName = lib.mkOverride 40 "worker1-rpi5";
        })
        comin.nixosModules.comin
        ./modules/comin.nix
        ./modules/build-limits.nix
        ./hosts/worker1/configuration.nix
      ];
    };

    nixosConfigurations.worker2 = nixos-raspberrypi.lib.nixosInstaller {
      specialArgs = inputs;
      modules = [
        commonModule
        nixos-raspberrypi.inputs.nixos-images.nixosModules.sdimage-installer
        ({ config, lib, modulesPath, ... }: {
          disabledModules = [ (modulesPath + "/installer/sd-card/sd-image-aarch64-installer.nix") ];
          image.baseName = lib.mkOverride 40 "worker2-rpi5";
        })
        comin.nixosModules.comin
        ./modules/comin.nix
        ./modules/build-limits.nix
        ./hosts/worker2/configuration.nix
      ];
    };

    # nova: Bob's speaker since 2026-11-04, a Pi 5 (4 GB) with the ReSpeaker
    # and the Jabra, taking over from aria (whose Pi 4 USB made the Jabra
    # crackle). Same image builder as worker1/worker2; comin, no k3s. SD image
    # at nixosConfigurations.nova.config.system.build.sdImage -- build on bob.
    nixosConfigurations.nova = nixos-raspberrypi.lib.nixosInstaller {
      specialArgs = inputs;
      modules = [
        commonModule
        nixos-raspberrypi.inputs.nixos-images.nixosModules.sdimage-installer
        ({ config, lib, modulesPath, ... }: {
          disabledModules = [ (modulesPath + "/installer/sd-card/sd-image-aarch64-installer.nix") ];
          image.baseName = lib.mkOverride 40 "nova-rpi5";
        })
        comin.nixosModules.comin
        ./modules/comin.nix
        ./modules/build-limits.nix
        ./hosts/nova/configuration.nix
      ];
    };

    # aria (the Pi 4, ex-"docker") RETIRED from the flake 2026-11-08, Ludo's
    # call: Bob's speaker moved to nova on 2026-11-04 and aria, without comin
    # (2 GB), only ever read STALE in the drift check. The board is kept as a
    # spare in the basement wall rack; hosts/aria/ and scripts/deploy-aria.sh
    # live on in git history if it is ever wanted back.

    # "docker" (ex-coquille Pi 4) RETIRED 2026-08-17. It existed to run the
    # private registry, whose storage was an NFS share on the QNAP. That
    # share wedged on 2026-08-12 and the client never recovered: the registry
    # served 503 for five days with nothing watching it, and on 2026-08-16 it
    # hung weekly-updates at "activating the configuration" until Cronicle
    # killed the run at its three-hour cap, so that week's appliance updates
    # never happened. The whole host existed to hand ONE image to coquille.
    #
    # The registry now runs on worker2 against local NVMe — no network
    # filesystem in the path at all — and `docker.lab.example` simply points
    # there (pfSense Unbound A + AAAA, moved the same day). The Pi is powered
    # off and kept as a spare; hosts/docker/ went with this commit and lives
    # on in git history if it is ever wanted back. It came back as
    # `aria` on 2026-10-31, and was retired again on 2026-11-08 (above).

    # Custom VLAN10-aware kexec installer tarball for vega, consumed by
    # nixos-anywhere via --kexec so the installer stage comes up on the same
    # 192.0.2.97 address as the running system (stock one lands on the
    # untagged native VLAN instead).
    packages.x86_64-linux.kexec-vega =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.kexec-installer
          nixos-images.nixosModules.noninteractive
          ./hosts/vega/kexec-network.nix
        ];
      }).config.system.build.kexecInstallerTarball;

    # VLAN10-aware kexec image for bob (parent eno2) - lets bob be converted
    # entirely over SSH (it's a running host): nixos-anywhere --kexec keeps
    # it at 192.0.2.129 through the kexec, no USB/monitor needed.
    packages.x86_64-linux.kexec-bob =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.kexec-installer
          nixos-images.nixosModules.noninteractive
          ./hosts/bob/kexec-network.nix
        ];
      }).config.system.build.kexecInstallerTarball;

    # Bootable x86_64 installer ISO for vega recovery: comes up
    # headless on DHCP (native VLAN) with our SSH keys, reachable so we can
    # re-run the install with proper hardware detection. Flashed to USB.
    packages.x86_64-linux.installer-vega =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/vega/installer.nix
        ];
      }).config.system.build.isoImage;

    # Installer ISO for stella's Windows→NixOS conversion. Mounted through
    # the X11SRA-RF's BMC virtual media (192.0.2.6) — there is no kexec
    # path off a Windows host, which is why this exists and bob got a kexec
    # tarball instead. Static VLAN10 + a DHCP fallback on the untagged side;
    # see hosts/luna/installer.nix for why it carries both.
    packages.x86_64-linux.installer-luna =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/luna/installer.nix
        ];
      }).config.system.build.isoImage;

    # Static-IP installer ISO for the worker5 VM (VLAN10 has no DHCP). Booted
    # from the domain's cdrom, then `nixos-anywhere --flake .#worker5`
    # installs onto /dev/vda.
    packages.x86_64-linux.installer-worker5 =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/worker5/installer.nix
        ];
      }).config.system.build.isoImage;

    # Static-IP installer ISO for the robin VM (VLAN10 has no DHCP).
    packages.x86_64-linux.installer-robin =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/robin/installer.nix
        ];
      }).config.system.build.isoImage;

    # Static-IP installer ISO for the worker4 VM (VLAN10 has no DHCP).
    packages.x86_64-linux.installer-worker4 =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/worker4/installer.nix
        ];
      }).config.system.build.isoImage;

    packages.x86_64-linux.installer-worker3 =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/worker3/installer.nix
        ];
      }).config.system.build.isoImage;

    # Static-IP installer ISO for the arcade1 gaming VM (VLAN10 has no DHCP).
    packages.x86_64-linux.installer-arcade1 =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/arcade1/installer.nix
        ];
      }).config.system.build.isoImage;

    packages.x86_64-linux.installer-arcade2 =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/arcade2/installer.nix
        ];
      }).config.system.build.isoImage;

    packages.x86_64-linux.installer-coquille =
      (nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          nixos-images.nixosModules.image-installer
          ./hosts/coquille/installer.nix
        ];
      }).config.system.build.isoImage;
  };
}
