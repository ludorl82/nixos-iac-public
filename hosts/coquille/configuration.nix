## coquille: the console VM on bob — the interactive admin workspace,
## reborn as a dedicated VM in the 2026-08-07 jumphost/console split (the
## name previously meant the Pi-4 jumphost, then a DNS alias to worker2).
## Same libvirt/macvtap shape as worker3-on-bob: guest sits directly on
## VLAN10 (untagged to the guest), static IP matched by the VM's fixed MAC.
##
## Deliberately NOT a k3s agent — the console manages the cluster, it
## doesn't join it. Its home directory is seeded from the nightly S3
## tarball + git clones (scripts/seed-console-home.sh); the machine itself
## is disposable.
##
## Out-of-band seeds at install time (nixos-anywhere --extra-files):
##   /etc/comin/github-token   — comin GitOps enrollment
##   /var/lib/console/env      — PASS=<console user password>
##   /var/lib/console/ssh/     — the container's stable sshd host keys
{ config, pkgs, lib, ... }:

let
  # Home Assistant's Claude-window buttons. Same shape as stella's arcade-ctl
  # and worker2's power-ctl: reads $SSH_ORIGINAL_COMMAND, does one thing, and
  # can do nothing else.
  #
  # Every tmux call goes through `-L console` — the named socket that
  # console-claude-session creates at boot and the interactive console
  # (tmuxinator) attaches to; the image itself starts no tmux at all.
  # Plain `tmux` silently opens a SECOND server, and the windows would exist
  # where nobody can see them (see modules/console-container.nix).
  claudeWindowName = pkgs.writeShellScript "claude-window-name"
    (builtins.readFile ../../scripts/claude-window-name.sh);

  # The console's fixed windows (backlog at 1, alertes-matinales at 2): created
  # by console-claude-session, never closed, renamed or numbered over from
  # here or by labo-taches-relais. One list, in modules/console-container.nix.
  fixedWindows = lib.concatStringsSep " " config.homelab.console.claudeFixedWindows;
  nFixed = toString (builtins.length config.homelab.console.claudeFixedWindows);

  claudeCtl = pkgs.writeShellScript "claude-ctl" ''
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}:/run/current-system/sw/bin:$PATH
    set -- $SSH_ORIGINAL_COMMAND
    action="$1"
    target="$2"
    fixed="${fixedWindows}"
    is_fixed() { case " $fixed " in *" $1 "*) return 0 ;; esac; return 1; }

    tm() { docker exec -u ludorl82 console tmux -L console "$@"; }

    # No session means the boot unit has not run (or failed), or the
    # container was restarted underneath it. For `add` — the button a human
    # presses to get a Claude window — bring the session up the same way a
    # boot does: (re)start console-claude-session, which creates the tmux
    # server on the named socket and replays the window snapshot. `restart`,
    # not `start`: the oneshot is RemainAfterExit, so after a container
    # restart it still reads "active" and `start` would be a no-op. Every
    # other verb keeps refusing — the minute-by-minute HA sensor must not
    # resurrect sessions somebody stopped on purpose.
    if ! tm has-session -t claude 2>/dev/null; then
      if [ "$action" = add ]; then
        /run/wrappers/bin/sudo -n systemctl restart console-claude-session.service >/dev/null 2>&1 || true
        if tm has-session -t claude 2>/dev/null; then
          echo "started the 'claude' session: $(tm list-windows -t claude -F '#{window_name}' | tr '\n' ' ')"
          exit 0
        fi
        echo "no 'claude' tmux session and console-claude-session could not start it"; exit 1
      fi
      echo "no 'claude' tmux session; is console-claude-session up?"; exit 1
    fi

    case "$action" in
      add)
        # Name the window and its Remote Control session after the next free
        # index, so the two correlate in the phone's session list.
        last="$(tm list-windows -t claude -F '#{window_index}' | sort -n | tail -1)"
        n="$((last + 1))"
        # Never a fixed window's number, even if one of them is missing.
        [ "$n" -gt ${nFixed} ] || n="$((${nFixed} + 1))"
        # `-t claude:$n` — the colon makes the target a SESSION at an explicit
        # index. Bare `-t claude` is a WINDOW spec and resolves to the session's
        # current window, so tmux answers "index N in use" and creates nothing.
        # The explicit index also keeps window number, window name and Remote
        # Control session suffix identical, which is what makes them findable.
        # Fix the session id at launch rather than discovering it later: a
        # running Claude holds no open handle on its transcript, so there is no
        # way to read it back off the process. Assigning it is what makes the
        # window restorable after a cold boot.
        uuid="$(cat /proc/sys/kernel/random/uuid)"
        # A phrase, not claude-$n. The same string names the window AND its
        # Remote Control session, so a numbered scheme gives the phone a list
        # of near-identical entries; COBALT-OTTER-89 is recognisable at a
        # glance. Existing names are passed in so it never reuses one.
        taken="$(tm list-windows -t claude -F '#{window_name}' | tr '\n' ' ')"
        wname="$(${claudeWindowName} $taken)"
        if ! tm new-window -t "claude:$n" -n "$wname" -c /home/ludorl82/tmp \
             "/home/ludorl82/.local/bin/claude --session-id $uuid --remote-control $wname"; then
          echo "failed to create window $wname"; exit 1
        fi
        # The window carries its own id, so the snapshot is a pure read of live
        # tmux state and cannot drift from it.
        tm set-option -w -t "claude:$n" @claude_session_id "$uuid"
        echo "added window $wname"
        ;;
      remove)
        # Refuse on the last one: killing the final window ends the session,
        # and the session is the boot unit's deliverable, not a window.
        count="$(tm list-windows -t claude | wc -l)"
        if [ "$count" -le 1 ]; then
          echo "refusing: 'claude' has one window left; that is the session"
          exit 1
        fi
        if [ -n "$target" ]; then
          # Named removal, from HA's dropdown. The dropdown can hold a name for
          # up to its refresh interval after the window is gone, so an unknown
          # name must be REFUSED rather than resolved to something else — index
          # positions shift when a window dies, and a fallback would kill an
          # innocent window that happens to sit where the dead one was.
          if ! tm list-windows -t claude -F '#{window_name}' | grep -qxF "$target"; then
            echo "denied: no such window '$target'"; exit 1
          fi
          if is_fixed "$target"; then
            echo "denied: '$target' is a protected window"; exit 1
          fi
          tm kill-window -t "claude:$target"
          echo "removed window $target"
        else
          # No argument: the original stack behaviour, still used as the
          # fallback when the dropdown is empty.
          last="$(tm list-windows -t claude -F '#{window_index}' | sort -n | tail -1)"
          gone="$(tm list-windows -t claude -F '#{window_index} #{window_name}' | awk -v i="$last" '$1 == i {print $2}')"
          if is_fixed "$gone" || [ "$last" -le ${nFixed} ]; then
            echo "denied: the last window, '$gone', is a protected window"; exit 1
          fi
          tm kill-window -t "claude:$last"
          echo "removed window ''${gone:-$last}"
        fi
        ;;
      count) tm list-windows -t claude | wc -l ;;
      list)  tm list-windows -t claude -F '#{window_index} #{window_name}' ;;
      names)
        # Machine-readable twin of `list`, for HA's command_line sensor:
        # {"count": N, "windows": ["a","b"]}. Assembled by hand rather than with
        # jq — the console image is not guaranteed to carry it, and the values
        # are our own [a-z0-9-] window names, so there is nothing to escape.
        names="$(tm list-windows -t claude -F '#{window_name}')"
        n=0; list=""
        for w in $names; do
          n="$((n + 1))"
          if [ -z "$list" ]; then list="\"$w\""; else list="$list, \"$w\""; fi
        done
        echo "{\"count\": $n, \"windows\": [$list]}"
        ;;
      rename)
        # Rename a window AND its Claude session in one shot, from HA. $2 is the
        # dropdown pick (old name); everything after is the free-form new name.
        old="$2"
        new=""
        if [ "$#" -ge 3 ]; then shift 2; new="$*"; fi
        if [ -z "$old" ] || [ -z "$new" ]; then echo "denied: rename needs <old> <new>"; exit 1; fi
        # Slugify: lowercase, every non-alnum run -> '-', squeeze, trim. HA already
        # slugifies before the shell, but doing it here too makes the verb safe when
        # called directly and neutralises any tmux/send-keys metacharacter.
        slug="$(printf '%s' "$new" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9' '-' | tr -s '-')"
        slug="''${slug#-}"; slug="''${slug%-}"
        if [ -z "$slug" ]; then echo "denied: name has no usable characters"; exit 1; fi
        # Unknown old name is REFUSED, never resolved to a neighbour (indices
        # shift) — same reasoning as remove.
        if ! tm list-windows -t claude -F '#{window_name}' | grep -qxF "$old"; then
          echo "denied: no such window '$old'"; exit 1
        fi
        if tm list-windows -t claude -F '#{window_name}' | grep -qxF "$slug"; then
          echo "denied: name '$slug' already in use"; exit 1
        fi
        if is_fixed "$old" || is_fixed "$slug"; then
          echo "denied: the fixed windows ($fixed) are never renamed, nor taken as a name"; exit 1
        fi
        tm rename-window -t "claude:$old" "$slug"
        # Rename the Claude session too (updates the Remote Control label). C-u
        # wipes any half-typed input first; $slug is [a-z0-9-] so the payload is
        # safe. The window's Claude is the active pane, so no pane index.
        tm send-keys -t "claude:$slug" C-u "/rename $slug" Enter
        echo "renamed $old -> $slug"
        ;;
      *) echo "denied: bad action"; exit 1 ;;
    esac
  '';

  # « Confie ça à Claude Code », dit dans l'appli Claude : labo-mcp (k3s-iac)
  # dépose la tâche dans la ConfigMap labo-mcp/labo-taches, et ce relais la
  # transforme en fenêtre Claude Code (Remote Control) dans la session
  # `claude`, comme `claude-ctl add`. La console TIRE, le pod ne pousse pas :
  # il n'a ni ssh ni porte vers elle. Voir scripts/labo-taches-relais.py.
  laboTachesRelais = pkgs.writeShellScript "labo-taches-relais" ''
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}:/run/current-system/sw/bin:$PATH
    export LABO_FENETRES_FIXES="${fixedWindows}"
    exec ${pkgs.python3}/bin/python3 ${../../scripts/labo-taches-relais.py}
  '';
in
{
  # Kuma push URL of this host's homelab backup (scripts/homelab-backup.sh).
  age.secrets.kuma-homelab-backup = {
    file = ../../secrets/kuma-homelab-backup-coquille.age;
    owner = "ludorl82";
  };

  # coquille is managedsaved and restored by bob. It resumes with its clock
  # where it stopped (−360 s on 2026-09-30) while timesyncd still reports
  # "synchronized" and waits up to its max poll interval (2048 s here by
  # default) to look again. More than 5 minutes off breaks AWS SigV4. Polling
  # every minute bounds the error after a restore to about a minute; there is
  # no guest agent for `virsh domtime --sync` to do it from the host.
  services.timesyncd.settings.Time.PollIntervalMaxSec = 64;

  imports = [
    ./hardware-configuration.nix
    ../../modules/private-ca.nix
    ../../modules/jumphost-tools.nix
    ../../modules/console-container.nix
    ../../modules/console-log-shipping.nix
  ];

  # The real console: autoStart (the default) with room to work — the whole
  # point of the move off the 4 GiB Pi. VM gets 16 GiB; the container cap
  # leaves headroom for the host and nested docker builds.
  # La VM a 16 Gio et AUCUN swap. 14g laisse 2 Gio à l'hôte : si le conteneur
  # pouvait tout prendre, c'est sshd et le démon docker qui se feraient tuer,
  # et on perdrait l'accès à la machine — pire qu'une tâche de fond avortée.
  # memorySwap égale memoryLimit parce qu'il n'y a pas de swap à donner :
  # le "16g" précédent était une fiction, docker n'avait rien à swapper.
  homelab.console.memoryLimit = "14g";
  homelab.console.memorySwap = "14g";
  # amd64 build of 2026-08-07 (bob, console-entry.sh shim included) — the
  # x86_64 counterpart of worker2's arm64 pin. Registry tag :arm64 preserves
  # the old manifest from GC; a true multi-arch index replaces both pins
  # when worker2's container next updates (Phase 4/5).
  homelab.console.image = "docker.lab.example:5000/console-personal@sha256:5f420318906472e1f9804e21ef8ce8eaf03c9191a8edbd4d656a3d05b8f15dad";
  # /var/lib/console/ssh was seeded at install (worker2's container key) —
  # the :2222 identity is therefore the SAME as today's console.
  homelab.console.stableHostKeys = true;
  # Remote Control on boot, so the phone can reach this console without an
  # SSH-in first. Only here — worker2's emergency console stays silent.
  homelab.console.claudeSession = true;
  # Every 20 s: a task said into the Claude app should start while Ludo is
  # still looking at his phone. Quiet when the queue is empty (one kubectl
  # read through the container), one journal line per window opened or
  # message typed (ecrire_a_claude_code). It also captures each open task
  # window to export what the session waits for (lire_claude_code).
  systemd.services.labo-taches-relais = {
    description = "Open a Claude Code window for each task queued by labo-mcp";
    after = [ "docker-console.service" ];
    serviceConfig = { Type = "oneshot"; ExecStart = laboTachesRelais; };
  };
  systemd.timers.labo-taches-relais = {
    description = "Poll labo-mcp's task queue for the console";
    wantedBy = [ "timers.target" ];
    timerConfig = { OnBootSec = "3min"; OnUnitActiveSec = "20s"; AccuracySec = "1s"; };
  };
  # OpenCode (qwen4 on bob) and the shared labo-* commands
  # (modules/console-container.nix). The office observer and its voice hub are
  # gone (2026-12-07), the Qwen Code session on Alibaba too (2026-12-09).
  homelab.console.qwenSession = true;

  networking.hostName = "coquille";
  # Routage par source pour la patte VLAN50 : voir modules/dual-homed-routing.nix.
  labo.dualHomed = {
    enable = true;
    octet = 136;
    # Le port 2222 de la console est publie par Docker : ses reponses partent
    # du conteneur, que la regle 102 ne voit pas. Voir le troisieme cas du module.
    dnatReplies = {
      enable = true;
      vlan10Interface = "ens2";
    };
  };
  networking.useNetworkd = true;
  networking.useDHCP = false;

  systemd.network.networks."10-lan" = {
    matchConfig.MACAddress = "02:00:00:00:00:01";
    networkConfig = {
      # IPv6 follows the hex(last-octet) convention (136 -> 0x88). Reachable
      # inbound only because this VM's macvtap <interface> carries
      # trustGuestRxFilters='yes' AND model virtio - see
      # hosts/coquille/libvirt-domain.xml.
      Address = [
        "192.0.2.136/23"
        "2001:db8:50:a::88/64"
      ];
      Gateway = "192.0.2.254";
      DNS = "192.0.2.254";
      IPv6AcceptRA = true;
    };
    # NB: no RequiredForOnline=no here - it's the primary NIC, and setting
    # that makes systemd-networkd-wait-online fail (worker4 lesson). Also add
    # the "~." domain so systemd-resolved routes all lookups at pfSense
    # (worker4 lesson - otherwise internal names fall to public fallback DNS).
    domains = [ "lab.example" "example.com" "~." ];
  };
  # Untagged VLAN50, via a SECOND macvtap interface on bob's `eno2` (VLAN50
  # is the untagged/native VLAN on that trunk; `vlan10` is the tagged
  # sub-interface the primary NIC rides on). Secondary: address only,
  # deliberately no gateway, so the default route stays exclusively on
  # VLAN10. RequiredForOnline=no is correct HERE - it is wrong on 10-lan
  # above, which is the link wait-online must actually wait for.
  systemd.network.networks."20-vlan50" = {
    matchConfig.MACAddress = "02:00:00:00:00:01";
    networkConfig.Address = "203.0.113.136/23";
    linkConfig.RequiredForOnline = "no";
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
      # Home Assistant's Claude-window buttons — forced to claudeCtl, nothing
      # else. This list is ALSO rendered into the container's
      # ~/.ssh/authorized_keys, where that store path does not exist, so the
      # key fails closed on :2222 and works only against the host sshd — which
      # is the one in the docker group, and the one HA dials.
      ''command="${claudeCtl}",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # WHY THE :2222 COMMANDS GO THROUGH run-from-cp-1.sh (2026-09-16).
      # They used to name ~/scripts/<name> directly — a file copied there by
      # hand out of this repo, with nothing syncing it and nothing watching
      # it. Merging to cp-1 therefore changed nothing until somebody
      # remembered to copy the file across. That morning the daily chain ran
      # the 2026-09-13 copy of daily-bob-sync.sh, two commits stale, and both
      # missing commits mattered: the suggested-questions panel shipped
      # without its answerability gate and offered a question production
      # answers "ça, c'est pas documenté", and the session that picks the
      # questions ran on the hosted model instead of the lab's own, sending
      # the counted list of visitor questions off-site. The job was green.
      # "nixos-iac Drift Check" compares system.configurationRevision, which
      # says nothing about a directory in a container's bind-mounted home.
      #
      # So the forced command now names a SCRIPT, and run-from-cp-1.sh
      # fetches cp-1 and runs the copy that is in cp-1 — a merge is the
      # deploy here too. A failed fetch exits non-zero instead of falling back
      # to the clone on disk, because that fallback IS the bug.
      #
      # ~/scripts/run-from-cp-1.sh is still placed by hand — something has
      # to bootstrap. It lives in this repo at scripts/run-from-cp-1.sh, it
      # is short enough never to need editing, and it compares itself against
      # cp-1 on every run and warns when the two differ.
      #
      # ORDER MATTERS when touching this list: that file must already exist on
      # the box before these keys deploy, or all five jobs fail at once.
      #
      # homelab-backup.sh below is deliberately NOT converted: its key dials
      # the HOST sshd on :22, not the container, and a nightly backup is the
      # last job that should acquire a dependency on GitHub being reachable.
      #
      # The one Cronicle job that follows the console: Weekly IaC update PRs
      # hits the CONTAINER on :2222, but the key lands in the container's
      # ~/.ssh/authorized_keys via console-container.nix's render of this
      # host list.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh weekly-iac-updates.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # Nightly console-home backup (the coquille/ S3 prefix resumes on this
      # VM). Dedicated keypair per (script, host) policy — Secret
      # cronicle-ssh-backup-coquille, event "Homelab Backup (coquille VM)".
      ''command="/home/ludorl82/scripts/homelab-backup.sh",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # The night, in two runs (2026-12-12): one Cronicle event and one key
      # each, forced to `docs-and-drawings.sh --letters A` / `--letters BD`
      # (the client command is ignored, as for every key here). Secrets
      # cronicle-ssh-nuit-<a|b>. physical-layout.md became a section of
      # current-state.md, so A reconciles both and C is retired; the B key
      # runs both drawings. The whole-night key and the C and D keys went on
      # 2026-12-13 with their events and Secrets.
      # A — current-state.md, physical layout included
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh docs-and-drawings.sh --letters A",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # B + D — site architecture and rack drawings
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh docs-and-drawings.sh --letters BD",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example fleet-deploy"
      # The morning chain (2026-08-09): Cronicle became the only scheduler for
      # the diagram pipeline, so the three jobs that drive it dial the
      # container on :2222 like their siblings above. One dedicated keypair
      # per script, per policy — Secrets cronicle-ssh-{drift-dispatch,
      # arch-refresh,snapshot-publish}.
      #
      # Declared here rather than appended on the box: this module's activation
      # script rewrites the container's ~/.ssh/authorized_keys from THIS list
      # on every switch. Appending by hand works right up until the next comin
      # deploy silently drops it — which is exactly what happened while wiring
      # these up (12:11, mid-verification, two jobs that had just passed).
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh dispatch-drift-checks.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh arch-refresh.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # No timing on this one's event: the manual, one-shot publish. Nightly
      # publication goes through public-copies.sh (below), which reviews
      # the diff with qwen4 before anything crosses private -> public.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh publish-snapshots.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # Bob persona drift (2026-09-16): is the Bob that runs the Bob that is
      # written? Compares HA's voice prompt and prod's persona fingerprint to
      # labodeludo.dev main. Secret cronicle-ssh-bob-drift, Kuma push 76.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh bob-persona-drift.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # I — console snapshot (2026-10-12, 23:00): the sanitized public snapshot of
      # the tmux session « claude » for the top of labodeludo.dev/casts/. Runs
      # labodeludo.dev main's scripts/console/instantane.mjs and uploads to S3.
      # Secret cronicle-ssh-console-instantane, Kuma push in
      # ~/.config/kuma-console-instantane-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh console-snapshot.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # J — night chats (2026-11-08, now 22:00): summarizes and judges the claude.ai
      # chats deposited in labo/conversations/ (local model only, doubt means no).
      # Secret cronicle-ssh-chats-nuit, Kuma push in ~/.config/kuma-chats-nuit-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh night-chats.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # The night's queue (2026-12-08, 08:00; qwen4 with reasoning since
      # 2026-12-12, Opus before): restricted, no shell, never asks; trims
      # labo/nuit/incertitudes.md and pushes straight to labo cp-1 (Ludo).
      # Secret cronicle-ssh-opus-file,
      # Kuma push in ~/.config/kuma-opus-file-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh night-queue.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # G — public copies, every night (2026-12-11, 02:30): public-copies.sh
      # clones, sanitizes, has qwen4 review the diff and publishes what it approves.
      # Secret cronicle-ssh-publication-nuit, Kuma push ~/.config/kuma-publication-nuit-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh public-copies.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # H — Opus audits the public copies (2026-12-11, Sunday 10:00): claude -p
      # --model opus, read-only, on what went out during the week.
      # Secret cronicle-ssh-audit-publication, Kuma push ~/.config/kuma-audit-publication-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh public-copies-audit.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # K — Bob's thread (2026-12-12, Tuesday 06:45): the weekly digest, moved out
      # of the app (cloud task) into Cronicle. claude -p --model opus, no shell,
      # web + subagents; the script opens the PR to labodeludo.dev's dev.
      # Secret cronicle-ssh-fil-de-bob, Kuma push ~/.config/kuma-fil-de-bob-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh bob-thread.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # L — drawings look (2026-12-12, Sunday 07:55): out of the app too.
      # claude -p --model opus, read/edit only; the script builds, runs the lint
      # and scan-public, opens the PR to dev.
      # Secret cronicle-ssh-allure-dessins, Kuma push ~/.config/kuma-allure-dessins-push.
      ''command="/home/ludorl82/scripts/run-from-cp-1.sh drawings-look.sh",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
      # The Claude app reads a host (labo-mcp's labo_lire_hote, k3s-iac)
      # through labo-lire's allowlist, nothing else. Forced to labo-lire-distant, which hands labo-lire the words the
      # pod sent (NUL-separated, on stdin) and logs each read. The private
      # half lives only in the Secret labo-mcp/labo-mcp-ssh. Meant for :2222.
      ''command="/home/ludorl82/.local/bin/labo-lire-distant",restrict ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example''
    ];
  };
  security.sudo.wheelNeedsPassword = false;
  services.openssh.enable = true;

  system.stateVersion = "26.05";
}
