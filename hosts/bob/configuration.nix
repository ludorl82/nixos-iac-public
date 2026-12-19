## NixOS config for bob - the amd64 workhorse (3x RTX 3060, 109G RAM,
## 931G NVMe). Converted last in the fleet since it was the Nix build host
## + k3s workload home; its services were migrated off first (see the bob
## drain). Minimal base + k3s here; the two follow-ups its old role needs:
##   - NVIDIA driver stack for the 3x RTX 3060 (general GPU capacity)
##   - libvirtd, if bob hosts VMs again (worker3/cp-3 are retired, so
##     omitted for now)
## Both mirror encodeur's nvidia block / vega's libvirtd block when
## wanted.
##
## hardware-configuration.nix (initrd storage modules incl. nvme) is
## generated on the booted installer during nixos-anywhere and imported
## here - omitting it makes the install unbootable.
##
## Network: single-homed VLAN10 tagged on eno2 (eno1 is unused/down),
## static 192.0.2.129 + IPv6 ::81 (hex(129)=0x81). Same systemd-networkd
## shape as vega, parent eno2 instead of eno1.
{ config, lib, pkgs, ... }:
let
  # The model bench (k3s-iac banc-modeles/) borrows the three cards for the
  # night: its orchestrator pod SSHes here with a key forced to this script.
  # `pause` stops the host's chat server (llama-qwen4, llama-server; Ollama
  # until 2026-12-1x) so the bench pod gets the whole VRAM; `reprise` starts it
  # again and waits until qwen4 is back in VRAM and answering.
  # The safety net is armed BEFORE the stop: a transient timer restarts
  # the server after 2 h whatever happens to the pod, so a crashed bench costs
  # the site chat two hours of canned quips, not a dead chat until morning.
  bancCtl = pkgs.writeShellScript "banc-ctl" ''
    export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.curl pkgs.gawk ]}:/run/current-system/sw/bin:$PATH
    set -- $SSH_ORIGINAL_COMMAND
    sc() { /run/wrappers/bin/sudo -n systemctl "$@"; }
    vram() { nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv,noheader,nounits; }
    # The night's lease (nixos-iac scripts/night/bob-lease.sh, 2026-12-09): while
    # ~/.local/state/bail-bob holds a future end time, `pause` refuses (exit 3)
    # and the bench tries again later. It expires on its own.
    bail() {
      local f="$HOME/.local/state/bail-bob" fin qui
      [ -s "$f" ] || return 1
      read -r fin qui < "$f"
      [ "''${fin:-0}" -gt "$(date +%s)" ] || return 1
      echo "$qui jusqu'à $(date -d "@$fin" +%H:%M)"
    }
    case "$1" in
      pause)
        if occupe=$(bail); then echo "occupé : $occupe"; exit 3; fi
        sc stop banc-chat-filet.timer >/dev/null 2>&1 || true
        sc reset-failed banc-chat-filet.service >/dev/null 2>&1 || true
        /run/wrappers/bin/sudo -n systemd-run --quiet --unit=banc-chat-filet \
          --on-active=2h --timer-property=AccuracySec=1min \
          systemctl start llama-qwen4.service || {
          echo "could not arm the 2 h safety net; chat server left running"; exit 1; }
        sc stop llama-qwen4.service
        for _ in $(seq 1 30); do
          used=$(vram | awk -F', ' '{ s += $2 } END { print s }')
          [ "''${used:-99999}" -lt 1024 ] && break
          sleep 2
        done
        echo "chat: $(systemctl is-active llama-qwen4.service)"
        vram
        ;;
      reprise)
        sc stop banc-chat-filet.timer >/dev/null 2>&1 || true
        # Blocks until /health answers 200 (the unit's postStart), <= 20 min.
        sc start llama-qwen4.service || true
        echo "chat: $(systemctl is-active llama-qwen4.service)"
        curl -s --max-time 5 http://127.0.0.1:11434/health
        echo
        vram
        ;;
      etat)
        echo "chat: $(systemctl is-active llama-qwen4.service)"
        echo "filet: $(systemctl is-active banc-chat-filet.timer)"
        echo "bail: $(bail || echo libre)"
        vram
        ;;
      *)
        echo "usage: pause | reprise | etat"; exit 2 ;;
    esac
  '';
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/k3s-agent.nix
    ../../modules/private-ca.nix
    ../../modules/ups-cp-1.nix
    ../../modules/vm-host.nix
    # Frigate's ports: since 2026-10-24 the pod may run on any GPU node.
    ../../modules/frigate-host.nix
    # Bob's phone line: the bob-livekit pod may run here (SIP from robin).
    ../../modules/bob-livekit-host.nix
    # Le son des repas du Voice PE de la salle à manger (k3s-iac mots-eveil).
    ../../modules/mots-eveil-repas-host.nix
    ../../modules/caps-ctrl.nix
  ];

  # Killpower OPT-OUT for the rolling rack (drill #2 lesson, 2026-08-04):
  # the LX1500GU never restores output on its own after a full power-off —
  # front-button only, no auto-restart toggle exists on this firmware. So
  # cutting output guarantees a stranded rack. Instead: a UPS-driven
  # shutdown leaves the outlets HOT, the four BMCs stay powered (~5 W on
  # the battery's post-FSD reserve, then mains), and worker2's rack-wake
  # latch (modules/rack-wake.nix, powered by the survivor OR700 with
  # pfSense) IPMI-powers everything back on when the mains return.
  systemd.shutdown."nut-killpower" =
    lib.mkForce (pkgs.writeShellScript "nut-killpower-disabled" "exit 0");

  # Fire the low-battery cascade at 50 % instead of the unit's 10 %: with
  # outlets staying hot (no killpower), the remaining half feeds the four
  # BMCs (~5 W) for many hours of wake-latch runway, and the earlier
  # trigger keeps well clear of the battery gauge's post-deep-cycle lies
  # (drill #2: "34 %" collapsed to LB instantly). Driver-level override —
  # NUT synthesizes LB at this threshold regardless of UPS firmware.
  # ignorelb is REQUIRED for the override to matter: without it usbhid-ups
  # only raises LB when the UPS firmware says so (found live 2026-08-04 —
  # the cascade sat idle at 49% until the unit's own 10%-ish signal fired).
  # With ignorelb the driver evaluates charge/runtime against the .low
  # values itself.
  # runtime.low: with ignorelb the driver ALSO raises LB when the firmware's
  # runtime estimate dips to battery.runtime.low (default 300 s) — even
  # on mains. At 50-70 % load the LX1500GU's estimate oscillates 300-690 s
  # and tripped a false "battery is low" ntfy on 2026-08-23 16:19 (OL,
  # 100 %). Drop the runtime floor so LB is decided by charge alone.
  power.ups.ups.qnapups.directives = [
    "override.battery.charge.low = 50"
    "override.battery.runtime.low = 60"
    "ignorelb"
  ];
  # gpu=nvidia matches the label encodeur carries, so a GPU workload can be
  # steered here by label instead of by hostname. CAVEAT, the same one
  # encodeur's config records: --node-label only takes effect at FIRST
  # registration, so on this already-joined node it was also applied once by
  # hand (`kubectl label node bob gpu=nvidia`). The flag is here so a reimage
  # converges on its own.
  services.k3s.extraFlags = [ "--node-ip=192.0.2.129" "--node-label=gpu=nvidia" ];

  # bob is the fleet's builder ("no heavy lifting on aws"): emulated
  # aarch64 lets it build the Pi images (docker-rpi4, worker sticks)
  # without needing a Pi with spare RAM.
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # bob builds images and pushes them to the fleet registry on the docker
  # host — https://docker.lab.example:5000, private-CA TLS trusted via
  # private-ca.nix, so no insecure-registries needed. The leaf carries the
  # DNS name plus both IP SANs, so IP-addressed pushes verify as well.
  virtualisation.docker.enable = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  networking.hostName = "bob";
  # Routage par source pour la patte VLAN50 : voir modules/dual-homed-routing.nix.
  labo.dualHomed = {
    enable = true;
    octet = 129;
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
    # macvtap host<->guest fix: a macvtap guest (worker3) can't reach the host
    # stack on its own parent (vlan10), so bob's VLAN10 IP lives on a MACVLAN
    # over vlan10 to join that L2 domain - without it flannel bob<->worker3 is
    # dropped. Mirrors the old Ubuntu bob's macvlan-host@vlan.10.
    netdevs."15-mvhost" = {
      netdevConfig = { Name = "mvhost"; Kind = "macvlan"; };
      macvlanConfig.Mode = "bridge";
    };
    # The same fix is needed on the VLAN50 side: worker3 has a macvtap on
    # the untagged eno2 too, so bob's own VLAN50 address has to move off
    # eno2 onto a macvlan or worker3 can't reach it either. (The vlan10 half
    # above was done first and left this half broken - worker3 could reach
    # bob on VLAN10 but not on VLAN50.) Mirrors vega/worker4.
    netdevs."16-mvhost50" = {
      netdevConfig = { Name = "mvhost50"; Kind = "macvlan"; };
      macvlanConfig.Mode = "bridge";
    };
    # Untagged = VLAN50. Secondary: address only, deliberately NO gateway, so
    # the default route stays exclusively on VLAN10 - that's also what keeps
    # aws reachable over the WireGuard tunnel. Not required for
    # network-online so a VLAN50 hiccup can't hang boot. This is also the
    # parent that worker3's second (VLAN50) macvtap NIC hangs off.
    networks."10-eno2" = {
      matchConfig.Name = "eno2";
      vlan = [ "vlan10" ];
      macvlan = [ "mvhost50" ];
      networkConfig.DHCP = "no";
      linkConfig.RequiredForOnline = "no";
    };
    # bob's VLAN50 address, on the macvlan (moved off eno2 so the macvtap
    # guest can reach it). Secondary: address only, no gateway.
    networks."25-mvhost50" = {
      matchConfig.Name = "mvhost50";
      address = [ "203.0.113.129/23" ];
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
    # bob's actual VLAN10 host address, on the macvlan.
    networks."30-mvhost" = {
      matchConfig.Name = "mvhost";
      address = [
        "192.0.2.129/23"
        "2001:db8:50:a::81/64"
      ];
      routes = [ { Gateway = "192.0.2.254"; } ];
      networkConfig = { DHCP = "no"; DNS = "192.0.2.254"; IPv6AcceptRA = true; };
      domains = [ "lab.example" "example.com" "~." ];
    };
  };
  networking.search = [ "lab.example" "example.com" ];

  users.users.ludorl82 = {
    isNormalUser = true;
    # Console password (iKVM, rack screen) = KeePass entry "Linux", asked for
    # on 2026-10-09. Only its sha-512 HASH, seeded by hand on the host (root
    # 600, never in git: the repo is published sanitized and a published hash
    # can be cracked offline). sudo does not ask for it (wheelNeedsPassword =
    # false) and SSH stays key-only. Missing file = the account stays locked.
    hashedPasswordFile = "/var/lib/secrets/ludorl82.hash";
    # Just an admin login now — the video/render groups were only for
    # gnome-shell's GPU access, dropped with the desktop (2026-08-18).
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example"
      # The model bench's orchestrator (k3s-iac banc-modeles/), forced to
      # bancCtl above: pause / reprise / etat of the host's chat server, nothing else.
      ''command="${bancCtl}",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
    ];
  };
  security.sudo.wheelNeedsPassword = false;
  services.openssh.enable = true;

  # libvirt/qemu-kvm host - bob hosts the worker3 NixOS VM (macvtap on
  # vlan10), same as vega hosts worker4. virt-manager provides
  # virt-install; OVMF/UEFI firmware ships by default.
  virtualisation.libvirtd.enable = true;
  # On host power-off, gracefully ACPI-shut-down guests and cold-start them on
  # boot. This is the correct treatment for a k3s worker that could not be
  # moved away first (labo.vmHost's `evacuate`, since 2026-10-23): clean
  # shutdown + cold rejoin beats suspend/resume, which strands it with a stale
  # clock and etcd-lease churn. coquille and win11 are the EXCEPTION: labo.vmHost's
  # vm-always-on (below) saves/restores their RAM state so they survive a bob
  # power-cycle unchanged. Its ExecStop runs (ordered before libvirt-guests
  # stops) while they are still up, managedsaves them, so libvirt-guests then
  # finds them already down and skips them. bob's HA "off" is a graceful BMC
  # `power soft`, so these hooks run.
  virtualisation.libvirtd.onShutdown = "shutdown";
  virtualisation.libvirtd.onBoot = "start";

  # coquille and win11 can live here or on stella and move between them while
  # running: `sudo vm-move <vm> <host>` (modules/vm-host.nix). Whichever host
  # defines them saves them to disk on shutdown and resumes them on boot —
  # the job bob's own vm-suspend-coquille did until 2026-10-08.
  labo.vmHost = {
    enable = true;
    alwaysOn = [ "coquille" "win11" "robin" ];
    evacuate = [ "worker3" "worker4" "worker5" ];
    vncProxies.win11 = 5903;
  };

  # No forced console mode: the ast driver uses an EDID (even a forced one)
  # only when a monitor answers on DDC, and rejects the 1080p `video=` builds
  # (negative hsync) — read in drivers/gpu/drm/ast (6.18) on 2026-10-09. The
  # console stays 1024x768 until a VGA EDID emulator sits between the port and
  # the VGA switch (labo backlog).

  # No rack kiosk here since 2026-10-09: a kiosk on the ASPEED hid bob's own
  # console from its iKVM. The kiosk lives on stella's RTX 3050 (HDMI), and
  # bob's console is its desktop 4 there (modules/kiosk.nix).

  # 3x RTX 3060 (GA106) since 2026-09-11, when the third card arrived from
  # stella. Same stack as encodeur - see that host's config for the full
  # rationale on the k3s PATH traps below (they cost real time there).
  #
  # ALL THREE GO TO THE CHAT SERVER since 2026-09-15 (Ollama; llama-server since 2026-12-1x):
  #
  #   0000:17:00.0  GPU-00000000-0000-0000-0000-000000000000
  #   0000:65:00.0  GPU-00000000-0000-0000-0000-000000000000
  #   0000:b5:00.0  GPU-00000000-0000-0000-0000-000000000000  (b4:00.0 until 2026-12-18)
  #
  # The history is worth three lines because the shape flipped twice. 17:00.0
  # arrived from stella on 2026-09-11. On the 12th it was reserved for the
  # cluster with the embeddings pod as its consumer, on the 13th that was
  # undone for a dense 27B, and the same evening it was put back — the 27B
  # read prompts too slowly, and the 3050 that was to carry the cluster's GPU
  # went into arcade1 instead. So the reservation stood for lack of anywhere
  # better.
  #
  # Now there IS somewhere better. worker5, a libvirt VM on stella with three
  # cards of its own and a working CDI spec, became the cluster's GPU node on
  # 2026-09-14. Reserving a card here as well reserved the same capacity
  # twice, so this host stops doing it. (worker5 was retired on 2026-09-26;
  # the mandate rests on stella's and encodeur's own cards now, and still not
  # here.) What did NOT follow the mandate is
  # bge-m3, which stayed in bob's Ollama because serving the site's embeddings
  # from a VM that game mode shuts down would have been a silent regression;
  # since 2026-12-1x it is on vega's 3050 (k3s-iac bge-m3/), which games do
  # not touch, to leave bob's cards to qwen4.
  # The three cards, as `lspci -nn -d 10de:` and `nvidia-smi` printed them on
  # 2026-09-16. Read off the host because the comments in this very file could
  # not agree: line 1 and line 5 said "2x RTX 3060", line 205 said "3x RTX 3060
  # since 2026-09-11", line 270 said "the two 3060s".
  #
  # They are not three of the same part — 17:00.0 and 65:00.0 report 10de:2503,
  # b5:00.0 reports 10de:2504, the Lite Hash Rate variant. Same name, same 12
  # Go, different silicon binning. Nothing here depends on the difference
  # today; it is recorded because guessing "a 3060 is a 3060" is exactly the
  # mistake hosts/stella/configuration.nix documents having made with the 3050s.
  #
  # No passthrough on this host: all three are driven by the host for llama-server.
  #
  # A fourth card since 2026-12-18: the RTX 3050 8 GB (GA106) that left luna,
  # on an M.2 -> PCIe adapter in the free CPU M.2 slot, so it links at x4 only.
  # Fitting it renumbered the buses behind that root complex: the 3050 is b3:00.0,
  # the Example NVMe moved to b4:00.0 and the Lite Hash Rate 3060 from b4:00.0
  # to b5:00.0. llama-server uses all four since 2026-12-18 (THE CHAT MODEL,
  # below). The adapter has its own SATA power; it must not
  # borrow the CPU cooler's, whose pump then stops and the CPU idles at 80 C.
  labo.gpus = [
    { slot = "17:00.0"; id = "10de:2503"; audioId = "10de:228e"; model = "RTX 3060"; die = "GA106"; vram = "12 Go"; }
    { slot = "65:00.0"; id = "10de:2503"; audioId = "10de:228e"; model = "RTX 3060"; die = "GA106"; vram = "12 Go"; }
    { slot = "b3:00.0"; id = "10de:2507"; audioId = "10de:228e"; model = "RTX 3050"; die = "GA106"; vram = "8 Go"; }
    { slot = "b5:00.0"; id = "10de:2504"; audioId = "10de:228e"; model = "RTX 3060 Lite Hash Rate"; die = "GA106"; vram = "12 Go"; }
  ];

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
  # k3s only auto-registers the `nvidia` containerd runtime if it finds
  # nvidia-container-runtime on its PATH at startup; the runtime binaries
  # live in the toolkit's `tools` output (BOTH outputs needed), and the
  # runtime shim needs runc on its PATH too. This list MERGES with the
  # k3s-agent module's nfs-utils entry.
  systemd.services.k3s.path = [
    pkgs.nvidia-container-toolkit.tools
    pkgs.nvidia-container-toolkit
    pkgs.runc
  ];

  # This host runs HEADLESS. Gaming moved to the arcade VMs on stella
  # (2026-08-18), so GDM, GNOME, Steam, PipeWire and the Remote Play firewall
  # ports were all removed, along with the autologin/getty workarounds and the
  # GNOME-pulls-NetworkManager mkForce. The nvidia DRIVER above stays — Ollama's
  # CUDA and k3s GPU workloads need it; a desktop does not.
  #
  # Sleep stays masked at the systemd level regardless: a server must never
  # suspend. bob suspended at 19:01 on 2026-07-25 (GNOME idle-suspend, since
  # gone), taking k3s and the worker3 guest down with it and looking exactly
  # like a hard power-off from the network — a WoL magic packet resumed it.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  # THE CHAT MODEL: qwen4 (Qwen4-35B-A3B) served by llama.cpp's llama-server.
  # Since 2026-12-18: Unsloth UD-Q6_K_XL weights, 384k context, q8_0 KV cache,
  # on all FOUR cards (Ludo, 2026-12-18: Q5 at 384k tried, then Q6 at 256k and
  # 384k; « garder le contexte en 8 bit »). Measured that night on bob, these
  # exact flags, 4/4 facts found at every length:
  #
  #   weights, context        VRAM peak   decode   read @93k   read at the end
  #   Q4, 256k f16, 3 cards   34.4 GB     66 t/s   ~1,500      1,266 @250k
  #   Q4, 512k q8, 4 cards    39.6 GiB    61       1,263       1,003 @498k
  #   Q5, 384k q8, 4 cards    38.7 GiB    59         952*      1,009 @377k
  #   Q6, 256k q8, 4 cards    37.2 GiB    59       1,257       1,177 @248k
  #   Q6, 384k q8, 4 cards    40.9 GiB    59         -         1,065 @377k  <- this
  #   (* while the Q6 download ran beside it)
  #
  # Q6_K is close to lossless against the original weights, Q4_K_XL is not;
  # a q8_0 KV cache costs far less than that difference (f16 at 384k with Q6
  # does not fit). The 3050 links at x4 and has 8 GB: it takes a 0.6 share.
  # CUDA_DEVICE_ORDER=PCI_BUS_ID makes the -ts order the PCI order of
  # labo.gpus above (CUDA's default puts the slowest card last).
  #
  # Before 2026-12-18: UD-Q4_K_XL, 256k, f16 cache, three cards,
  # since 2026-12-1x (Ludo, 2026-12-10: « remplacer Ollama par
  # llama.cpp » for 256k, after a MacBook ran this model at 512k). It replaces
  # Ollama 0.40.21, which served qwen4 at 128k: at 256k Ollama's own memory
  # estimate pushed 37 % of the model to the CPU (38 tok/s), even with a q8_0
  # KV cache, while llama.cpp holds it all in VRAM.
  #
  # Measured on bob 2026-12-10 (llama.cpp b13119, Unsloth UD-Q4_K_XL, the
  # flags of then): 34.4 GB of VRAM at the peak (11.6/11.8/11.0 GB per card),
  # prompt reading 1,266 tok/s over a real 250k-token prompt (4/4 facts found
  # in it), decoding 66.7 tok/s; tools, vision and reasoning_effort "none" OK.
  # 512k does NOT fit on three 12 GB cards (the compute buffer alone is
  # 1.6 GB per card at 512k): with ~5 GB of experts on the CPU it reads at
  # 282 tok/s (30 min for 500k) and decodes at 37 — not worth it.
  #
  # The flags, and why:
  #   -ts 0.85,1,0.6,1.15
  #                  17:00 / 65:00 / the 3050 at b3:00 / b5:00 (PCI order);
  #                  peak 10.7 / 11.4 / 7.5 / 11.3 GB at 377k. At 1,1,0.6,1
  #                  card 0 sat at 11.7 of 12 GB (it also holds the vision
  #                  projector)
  #   -ctk/-ctv q8_0 the KV cache in 8 bits: 384k does not fit in f16
  #   -ot per_layer_token_embd=CPU
  #                  the n-gram table (the model's second GGUF file, 22 GB at
  #                  Q6) stays in RAM, as the model card says: RAM, not VRAM
  #   --spec-type none
  #                  NO MTP: llama.cpp's MTP accepts ~28 % of its drafts on
  #                  this model and is a net LOSS (draft 2: 59.8 tok/s, draft
  #                  3: 53, none: 66.7). Ollama's MTP 2 did help (~77 at
  #                  128k); retry when llama.cpp's improves.
  #   -np 1          one slot with the whole context, as Ollama had one slot
  #   sampling       = the Modelfile Ollama shipped for qwen4 (temp 1, top_p
  #                  0.95, top_k 20, min_p 0, presence 0); callers override
  #   --alias qwen4  the name every caller and the night's /v1/models probes
  #                  use; a single-model llama-server ignores the request's
  #                  "model" field anyway
  #   --no-webui     11434 is open on the LAN; no chat UI there
  #
  # ONLY THE OPENAI API: llama-server has none of Ollama's /api/* routes.
  # Every caller moved to /v1/chat/completions first, still against Ollama
  # (nixos-iac#392, cloudflare-iac#82, k3s-iac#357, labodeludo.dev#486,
  # mcp-servers#6), with reasoning_effort "none" — the one value both servers
  # read as « no thinking ». bge-m3 (embeddings) left for vega's 3050 before
  # this (k3s-iac#356): at 256k there was ~1 GB left per card, not enough.
  #
  # Run in docker (already on, line ~147) from the upstream image pinned by
  # digest: nixpkgs' llama-cpp lags the Qwen4 support (b12973+). GPUs through
  # CDI (--device nvidia.com/gpu=all), the way the bench ran it.
  #
  # ROLLBACK to Q4/256k: revert the Q6 PR; the Q4 files come back by
  # download (~36 GB). ROLLBACK to Ollama: revert nixos-iac#393, and pull its
  # models again — /var/lib/ollama is empty since 2026-12-1x.
  systemd.services.llama-qwen4-modeles = {
    description = "Download qwen4's GGUF files (Unsloth UD-Q6_K_XL + vision projector) for llama-server";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.curl pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      StateDirectory = "llama-qwen4";
      # 53 GB on a home line: no timeout, resumable (curl -C -).
      TimeoutStartSec = "infinity";
    };
    script = ''
      set -eu
      cd /var/lib/llama-qwen4
      base=https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF/resolve/main
      get() {  # <path in the repo> <sha256>
        f=$(basename "$1")
        if [ -f "$f" ] && [ -f "$f.ok" ] && [ "$(cat "$f.ok")" = "$2" ]; then return 0; fi
        curl -fSL --retry 10 -C - -o "$f.part" "$base/$1"
        echo "$2  $f.part" | sha256sum -c --quiet
        mv "$f.part" "$f"; echo "$2" > "$f.ok"
      }
      get UD-Q6_K_XL/Qwen4-35B-A3B-UD-Q6_K_XL-00001-of-00002.gguf 106ea147064cf7844dd3c078c294542cdf71280bb71cd9fed33a3cfebbf41f33
      get UD-Q6_K_XL/Qwen4-35B-A3B-UD-Q6_K_XL-00002-of-00002.gguf 537fac733dd303202d4d13e517fd27eb0726b4e6452a45ae6540fa5db067ba0e
      # The weights before 2026-12-18, once the new ones are in place: 36 GB.
      rm -f Qwen4-35B-A3B-UD-Q4_K_XL-*
      get mmproj-F16.gguf 3805de49141d2695d7d399ec67766b9f9d9b5f7b00050c1f3e78b3793be77ac6
    '';
  };

  systemd.services.llama-qwen4 = {
    description = "llama-server: qwen4 (Qwen4-35B-A3B Q6), 384k, on :11434 (OpenAI API)";
    wantedBy = [ "multi-user.target" ];
    # The CDI generator `udevadm settle`s on the nvidia devices: without it,
    # a boot race can leave the server without its GPUs (the trap Ollama hit
    # on 2026-09-02, silent CPU inference).
    after = [ "docker.service" "llama-qwen4-modeles.service" "nvidia-container-toolkit-cdi-generator.service" ];
    requires = [ "docker.service" "llama-qwen4-modeles.service" ];
    wants = [ "nvidia-container-toolkit-cdi-generator.service" ];
    path = [ config.virtualisation.docker.package pkgs.curl pkgs.coreutils ];
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = 30;
      # Pulling the image (first start) + loading 30 GB into VRAM.
      TimeoutStartSec = "20min";
      ExecStop = "${config.virtualisation.docker.package}/bin/docker stop -t 30 llama-qwen4";
    };
    preStart = "docker rm -f llama-qwen4 >/dev/null 2>&1 || true";
    script = ''
      exec docker run --rm --name llama-qwen4 \
        --device nvidia.com/gpu=all --network host \
        -e CUDA_DEVICE_ORDER=PCI_BUS_ID \
        -v /var/lib/llama-qwen4:/models:ro \
        ghcr.io/ggml-org/llama.cpp:server-cuda12-b13119@sha256:69767ed034dd325226b3981e1ee5a4a54b74cc7de838b1142afc72eda444c061 \
        -m /models/Qwen4-35B-A3B-UD-Q6_K_XL-00001-of-00002.gguf \
        --mmproj /models/mmproj-F16.gguf \
        -ngl 999 -ts 0.85,1,0.6,1.15 -fa on --jinja \
        -c 393216 -np 1 -ctk q8_0 -ctv q8_0 \
        -ot per_layer_token_embd=CPU \
        --spec-type none \
        --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0 --presence-penalty 0 \
        --alias qwen4 --no-webui \
        --host 0.0.0.0 --port 11434
    '';
    # "started" = the model is in VRAM and answering, so `systemctl start`
    # (boot, banc-ctl reprise) blocks until a caller would get an answer —
    # the job ollama-warm-qwen4 used to do.
    postStart = ''
      for _ in $(seq 1 600); do
        [ "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:11434/health)" = 200 ] && exit 0
        sleep 2
      done
      echo "llama-server not healthy after 20 min"; exit 1
    '';
  };

  # 11434 = the chat model, dialled over the LAN (the console's scripts, the
  # night's OpenCode, labo-mcp's maison_camera) and — through the tunnel
  # rather than here — by the site's Workers. Same port as Ollama had, so no
  # caller's address changed.
  #
  # 10300 is GONE with the Wyoming speech-to-text pod it existed for. Kept in
  # history because the lesson outlives the port: a hostNetwork pod's ports are
  # NOT covered by the k3s-agent module's trustedInterfaces, which is the exact
  # trap that made frigate.lab.example hang after its k3s migration.
  networking.firewall.allowedTCPPorts = [ 11434 ];

  # 10200 = Piper (Wyoming, voice « pierre », fr_FR-upmc-medium speaker 1) is
  # GONE (2026-12-07). Bob's dining-room voice from 2026-10-02 (Wyoming takes
  # text sentence by sentence, Google Cloud TTS only whole answers), then only
  # the office observer's pipeline once Google took the dining room back;
  # removed with the observer.

  environment.systemPackages = with pkgs; [ virt-manager pciutils ];

  # Model cache of the bench pods (k3s-iac banc-modeles/, hostPath): GGUF
  # files and Ollama blobs, so a model is downloaded once, not every night.
  # On the NVMe root (700+ GB free), next to the host's own Ollama blobs.
  systemd.tmpfiles.rules = [ "d /var/lib/banc-modeles 0755 root root -" ];

  ## --- Ubuntu-era backup volume (adopted 2026-09-16) ----------------------
  ##
  ## The three SATA SSDs (224+447+224 GB) survived the NixOS reinstall as
  ## LVM `backup-vg/backup-lv`, 894 GB ext4: the Timeshift snapshots of the
  ## Ubuntu bob (Apr-Jun 2025 - system only, /home and docker were excluded)
  ## and the Blu-ray scratch dirs `2d_temp`, `3d_temp`, `BD3D2MK3D`. Same
  ## shape as vega's and encodeur's backup-vg. Plain LVM, default udev
  ## activation; `nofail` so a dead SSD never keeps the GPU host from booting.
  fileSystems."/mnt/backup" = {
    device = "/dev/disk/by-uuid/00000000-0000-0000-0000-000000000000";
    fsType = "ext4";
    options = [ "nofail" "x-systemd.device-timeout=30s" ];
  };

  system.stateVersion = "26.05";
}
