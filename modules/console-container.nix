# The console container — the interactive workspace (Claude Code, repos,
# nested docker builds). Two importers with opposite postures:
#   - coquille (VM on bob):  autoStart = true, the real console
#   - worker2 (jumphost):     autoStart = false — the EMERGENCY console,
#     image resident on disk, `systemctl start docker-console` during an
#     outage; worker2 is the survivor-island host so this is the shell
#     that outlives a house power event.
#
# Out-of-band seeds: /var/lib/console/env (PASS=<console user password>),
# and the home directory itself (S3 tarball + git clones — see
# scripts/seed-console-home.sh).
{ config, pkgs, lib, ... }:
let
  cfg = config.homelab.console;

  # Lives in the bind-mounted home, so it outlives both the container and the
  # VM. Written from the host side: /home/ludorl82 is the same directory on
  # both sides of the mount, so there is no need to pipe it through docker.
  manifest = "/home/ludorl82/.claude/coquille-windows.psv";

  claudeSnapshot = pkgs.writeShellScript "console-claude-snapshot" ''
    docker="${config.virtualisation.docker.package}/bin/docker"
    tmp="${manifest}.new"

    # A container that is down, or a session that never started, must NOT
    # truncate a good snapshot — that would silently discard the very thing
    # this exists to protect. Leave the previous file untouched instead.
    if ! "$docker" exec -u ludorl82 console tmux -L console has-session -t claude 2>/dev/null; then
      exit 0
    fi

    # `|`, not a tab: tmux SANITISES control characters in format output,
    # rendering a real tab as a literal underscore. A tab-separated manifest
    # therefore parses as one field and matches nothing — which is exactly how
    # this failed silently the first time (2026-08-20).
    if ! "$docker" exec -u ludorl82 console tmux -L console list-windows -t claude \
         -F '#{window_name}|#{@claude_session_id}|#{pane_current_path}' > "$tmp" 2>/dev/null; then
      rm -f "$tmp"; exit 0
    fi

    # Drop windows with no recorded id (started by hand, nothing to resume).
    ${pkgs.gnugrep}/bin/grep -P '^[^|]*\|[0-9a-f-]{36}\|' "$tmp" > "$tmp.f" || true
    mv "$tmp.f" "$tmp"
    if [ ! -s "$tmp" ]; then rm -f "$tmp"; exit 0; fi

    ${pkgs.coreutils}/bin/install -m 0600 -o ludorl82 -g users "$tmp" ${manifest}
    rm -f "$tmp"
  '';

  # OpenCode, pinned: Ludo's own `opencode` in the console (qwen4 on bob, see
  # opencodeLocalConfig). Until 2026-12-07 it also ran the office OBSERVER
  # (an `opencode serve` with Muse, the hub qwen-voice-bridge and HA's
  # « Observateur » pipeline), unused since 2026-10-22 and removed.
  opencodeVersion = "1.18.32";
  # ccusage reads Claude Code's transcripts for labo-conso-claude (the Claude
  # app's claude_conso). Pinned like OpenCode: its JSON keys are what the
  # script parses, and they differ between subcommands (« date » vs « period »).
  ccusageVersion = "20.0.45";
  # Until 2026-12-09 a plain interactive Qwen Code ran in tmux session `qwen`
  # (qwen3.8-flash at Alibaba, from 2026-09-27) for the night jobs. The night
  # runs on qwen4 at home now and nothing goes to Alibaba any more: the session
  # is retired (Ludo, 2026-12-09) and console-qwen-session closes it.
  # Ludo's OWN OpenCode in the console (2026-12-07): plain `opencode` talks to
  # qwen4 on bob: 384k since 2026-12-18 (Q6 weights, four cards), 256k from
  # the move to llama-server (2026-12-1x), 128k before. The GLOBAL config, so it is the default
  # anywhere in the console.
  #
  # The 384k is the SERVER's: llama-server is started with -c 393216 and one
  # slot (hosts/bob/configuration.nix), and /v1 takes no context size.
  # Measured 2026-12-18: a 376,809-token prompt read whole (4/4 facts found,
  # 1,065 tok/s). `limit.context` tells OpenCode when to compact; it must
  # match the server.
  #
  # `opencode run` in a script: give it </dev/null, or it waits for stdin.
  opencodeLocalConfig = pkgs.writeText "opencode.jsonc" (builtins.toJSON {
    "$schema" = "https://opencode.ai/config.json";
    autoupdate = false;
    share = "disabled";
    provider.bob = {
      npm = "@ai-sdk/openai-compatible";
      name = "llama.cpp sur bob";
      # bob's firewall opens 11434 to the LAN (hosts/bob/configuration.nix).
      options.baseURL = "http://bob.lab.example:11434/v1";
      models.qwen4 = {
        name = "Qwen4-35B-A3B (384k, bob)";
        tool_call = true;
        reasoning = true;
        limit = { context = 393216; output = 32768; };
      };
    };
    model = "bob/qwen4";
    # MCP: labo-mcp only, and only what the console cannot do (see `tools`).
    # The four public servers (hockey, meteo, transport, articles) were here
    # for a few hours on 2026-12-07 and left again: personal-assistant tools,
    # ~3.5k tokens a request, for an agent that works in the console.
    # labo = k3s-iac labo-mcp, the PRIVATE one. No browser here for its
    # OAuth: a fixed bearer token instead (Secret labo-mcp-console, client
    # « console » in labo-mcp: the reads, and Ludo's memory read-only —
    # sensitive files included — but none of the app-only tools: texts,
    # merges, memory writes, conversations). The token sits in a
    # 0600 file the unit below fills from that Secret; never in the store.
    # Tools show up as labo_*, so labo_labo_etat, labo_maison_etat…
    mcp.labo = {
      type = "remote";
      url = "https://labo.pub.example.com/mcp";
      enabled = true;
      oauth = false;
      headers.Authorization = "Bearer {file:${laboMcpTokenFile}}";
    };

    # SAME INSTRUCTIONS AS CLAUDE CODE (Ludo, 2026-12-07: « les mêmes skills
    # et instructions que Claude Code »). Claude Code here starts from its
    # memory index (MEMORY.md), so OpenCode does too, after a short page on
    # the console's tools and the way work is done (opencode-console.md).
    # Skills need nothing: OpenCode reads ~/.claude/skills itself (checked
    # with `opencode debug skill`: cast, voix-bob, voix-ludo, the synced ones).
    #
    # THREE MEMORIES (Ludo, 2026-12-07: « sa propre mémoire en écriture, mais
    # il devrait lire la mémoire de Claude Code et celle de Claude ») :
    # - its own, written by it: opencodeMemory (MEMOIRE.md + one file a fact,
    #   in the console's home, so in the nightly home backup);
    # - Claude Code's (MEMORY.md and its files), READ-ONLY: permission.edit;
    # - Ludo's (labo/memoire/, the Claude app's), READ-ONLY, through labo-mcp's
    #   memoire_index/lire/chercher (client « console » = lecture_tout,
    #   k3s-iac#336), never the clone in ~/git, which can lag by weeks.
    instructions = [
      "/home/ludorl82/.config/opencode/console.md"   # installed below: no /nix/store in the container
      "/home/ludorl82/.config/opencode/console-agents.md"   # shared with Claude Code (~/.claude/CLAUDE.md)
      "${opencodeMemory}/MEMOIRE.md"
      "/home/ludorl82/.claude/projects/-home-ludorl82-tmp/memory/MEMORY.md"
    ];

    # The console's own tools first (Ludo: « opencode peut se servir des
    # outils de console »). Of labo-mcp, ONLY what the console has no command
    # for (Ludo, 2026-12-07): Ludo's memory (read), the web search and page
    # reader, Cronicle, and handing a task to Claude Code. Everything else —
    # lab state, hosts, repos, GitHub, k3s, Argo, AWS, Cloudflare, Grafana,
    # the house, cinema — is off HERE only; the Claude app keeps it all.
    # Measured 2026-12-07: labo-mcp's 96 tool definitions were ~26k tokens.
    # "labo_*" sorts before the names below, and the last match wins (checked).
    tools = { "labo_*" = false; } // lib.genAttrs [
      "labo_memoire_index" "labo_memoire_lire" "labo_memoire_chercher"
      "labo_web_*" "labo_cronicle_*" "labo_confier_a_claude_code"
    ] (_: true);

    # GUARD RAILS, not a boundary: the console's tools are admin (kubectl,
    # gh logged in as Ludo, aws as his IAM user, ssh to the hosts). Reading,
    # editing files and local commits run freely; what is irreversible or
    # seen from outside asks first. A determined `python -c` gets past
    # pattern rules — they stop a slip, not an adversary.
    # OpenCode applies the LAST matching rule; toJSON sorts keys, and "*"
    # sorts before every pattern, so "<cmd> *" = ask then "<cmd> <read>*" =
    # allow behaves as written.
    permission = {
      # Claude Code's memory and the stale clone of Ludo's: read, never
      # write. Outside the project only "**/…" patterns match (checked
      # 2026-12-07: an absolute path or "/abs/f*" did not block a write).
      edit = {
        "*" = "allow";
        "**/.claude/projects/-home-ludorl82-tmp/memory/**" = "deny";
        "**/git/ludorl82/labo/memoire/**" = "deny";
      };
      webfetch = "allow";
      external_directory = "allow";
      bash = { "*" = "allow"; } // lib.genAttrs [
        "git push*" "git * push*"
        "gh pr merge*" "gh pr close*" "gh pr review*" "gh repo *" "gh release *" "gh secret *"
        "gh variable *" "gh workflow *" "gh run rerun*" "gh run cancel*" "gh issue close*" "gh api *"
        "kubectl apply*" "kubectl delete*" "kubectl edit*" "kubectl patch*" "kubectl scale*"
        "kubectl rollout *" "kubectl replace*" "kubectl create*" "kubectl label*" "kubectl annotate*"
        "kubectl drain*" "kubectl cordon*" "kubectl uncordon*" "kubectl exec*" "kubectl cp*"
        "kubectl set *" "kubectl * delete*" "kubectl * apply*"
        "helm *" "tofu *" "terraform *" "aws *"
        "ssh *" "scp *" "rsync *" "sudo *" "su *"
        "systemctl *" "reboot*" "shutdown*" "poweroff*" "virsh *" "nixos-rebuild *"
        "docker *" "rm -r*" "rm -f*" "rm * -r*" "rm * -f*" "dd *" "shred *"
        "curl * -X *" "curl * -X*" "curl * --request*" "curl * -d *" "curl * --data*" "curl * -F *"
        "curl * --form*" "curl * -T *" "curl * --upload-file*"
        "labo-tache-fin *" "sh scripts/ha-apply.sh --apply*" "scripts/ha-apply.sh --apply*"
      ] (_: "ask") // lib.genAttrs [
        # reads inside the families above
        "gh api repos/*/pulls*" "gh api repos/*/commits*" "gh api repos/*/actions*"
        "tofu plan*" "tofu fmt*" "tofu validate*" "tofu show*" "tofu init*"
        "aws * describe-*" "aws * list-*" "aws * get-*" "aws s3 ls*" "aws sts get-caller-identity*"
        "systemctl status*" "systemctl list-*" "systemctl is-*" "systemctl show*" "systemctl cat*"
        "docker ps*" "docker images*" "docker logs*" "docker inspect*"
        "kubectl rollout status*" "kubectl rollout history*"
      ] (_: "allow");
    };
  });
  laboMcpTokenFile = "/home/ludorl82/.local/state/opencode/labo-mcp-jeton";
  # OpenCode's OWN memory (written by it, read by nobody else by default).
  opencodeMemory = "/home/ludorl82/.local/share/opencode/memoire";
  opencodeMemoryIndex = pkgs.writeText "MEMOIRE.md" ''
    # Mémoire d'OpenCode

    Ta mémoire à toi : tu y écris ce qui doit durer d'une conversation à
    l'autre (voir « Trois mémoires » dans console.md). Une ligne par fichier :
    `- [Titre](fichier.md) — en une phrase`.
  '';
in
{
  options.homelab.console = {
    autoStart = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Start the console container at boot. False = emergency posture: unit declared, image kept resident, started by hand.";
    };
    memoryLimit = lib.mkOption {
      type = lib.types.str;
      default = "2g";
      description = "docker --memory for the container.";
    };
    memorySwap = lib.mkOption {
      type = lib.types.str;
      default = "3g";
      description = "docker --memory-swap for the container.";
    };
    image = lib.mkOption {
      type = lib.types.str;
      # The 2026-08-05 arm64 build — worker2's pin. Overridden per-host so a
      # new digest doesn't restart every console at once (a switch that
      # changes the container definition kills the session running inside).
      default = "docker.lab.example:5000/console-personal@sha256:6b0f662686f5941fc6263cb0509e1d55327a67fc78f3d1203d2dcad102fabdee";
      description = "Console image reference (digest-pinned, see comments below).";
    };
    claudeSession = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open a detached tmux session named `claude` inside the container at boot, running Claude Code with Remote Control. Off by default: worker2's emergency console must not phone home unasked.";
    };
    claudeFixedWindows = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*");
      default = [ "backlog" "alertes-matinales" ];
      description = "Claude windows that always exist in the `claude` session, at window 1, 2, … in this order (Ludo, 2026-10-31). Created by console-claude-session when it creates the session; labo-taches-relais and claude-ctl refuse to close or rename them and never hand out their names or numbers.";
    };
    qwenSession = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Install OpenCode (qwen4 on bob) and the console's shared labo-* commands. The name is older than the job: until 2026-12-09 it also opened a tmux session `qwen` running Qwen Code on Alibaba Model Studio, now retired.";
    };
    stableHostKeys = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Bind-mount /var/lib/console/ssh at /etc/ssh/keys so the container's sshd identity survives image rebuilds (needs an image with the console-entry.sh shim, 2026-08-07+).";
    };
  };

  config = {
    virtualisation.docker.enable = true;
    users.users.ludorl82.extraGroups = [ "docker" ];

    # Whole-home bind mount, sshd on :2222, docker socket for nested
    # tooling — identical contract to coquille-the-Pi4's compose.
    virtualisation.oci-containers.backend = "docker";
    virtualisation.oci-containers.containers.console = {
      # Pulled from the fleet registry (TLS, CA via private-ca.nix) since
      # 2026-08-05 — replaces the hand docker-save/load flow. Runtime never
      # touches the registry: the unit runs `docker run --pull missing`, so
      # the console starts from the local store with the registry/NAS dark
      # (survivor-island requirement). Keep the old
      # `ludorl82/console-personal:latest` local tag as a rollback — same
      # image, don't "clean it up".
      #
      # PINNED BY DIGEST, deliberately. With a `:latest` tag, `--pull missing`
      # would never notice a newer push — the local copy always satisfies it,
      # so the console would run a stale image forever. A digest makes the
      # version explicit in git and turns a new build into a genuinely
      # "missing" image that gets pulled exactly once.
      #
      # Rebuild flow: labo/console-image-build.md. Nothing automates it,
      # and it ends with a commit updating the digest below. Build the arm64
      # half NATIVELY on a Pi — bob cannot build arm64 (its binfmt handler is
      # P-flag, not F, so emulated RUN steps die; it would silently emit an
      # amd64 image). The amd64 half builds natively on bob.
      #
      # Previous: sha256:864d8920839aa6e64a7c584cd02ddef101092561c5ab27c76cb063657bda4d26
      # (built 2026-07-25). To roll back, put that digest back here — but note
      # it now pulls from the REGISTRY: a push reassigns the local repo-digest,
      # so the old digest under this repo path no longer resolves offline, and
      # it survives only until registry GC. The offline-safe rollback is the
      # legacy local tag, same image:
      #   ludorl82/console-personal@sha256:864d8920839aa6e64a7c584cd02ddef101092561c5ab27c76cb063657bda4d26
      image = cfg.image;
      ports = [ "2222:22" ];
      volumes = [
        "/home/ludorl82:/home/ludorl82"
        "/var/run/docker.sock:/var/run/docker-host.sock"
      ] ++ lib.optional cfg.stableHostKeys "/var/lib/console/ssh:/etc/ssh/keys:ro";
      environmentFiles = [ "/var/lib/console/env" ];
      extraOptions = [ "--memory=${cfg.memoryLimit}" "--memory-swap=${cfg.memorySwap}" ];
    };

    # Emergency posture: the unit exists (and pulls/keeps the image via its
    # normal preStart when started), but nothing wants it at boot.
    systemd.services.docker-console.wantedBy = lib.mkIf (!cfg.autoStart) (lib.mkForce [ ]);

    # The container's sshd reads ~/.ssh/authorized_keys from the bind-mounted
    # home — a DIFFERENT file from the host sshd's declarative
    # /etc/ssh/authorized_keys.d/ludorl82, and until 2026-08-07 it was
    # imperative, in no repo (the P6 gap). It cannot be a symlink into
    # /etc or /nix/store: neither path exists inside the container. And it
    # cannot be a tmpfiles "C+" copy: on this systemd C+ silently refuses to
    # overwrite an existing file (verified live 2026-08-07). So an activation
    # script installs the host's own merged declared key set on every
    # switch/boot — on worker2 that is the jumphost service keys + laptop, on
    # coquille just the console's callers. Ad-hoc key additions no longer
    # survive a switch; declare them in the host config instead.
    # A detached tmux session named `claude`, holding a Claude Code with
    # Remote Control on, so the console is reachable from the phone as soon as
    # the VM is up — no SSH-in-and-start-it step. `partOf` (not just `after`)
    # is what makes an image bump re-create it: restarting the container kills
    # its tmux server, and without the propagation the session would silently
    # not come back.
    #
    # `-L console` on EVERY tmux call, and it is load-bearing. The image's
    # entrypoint starts `tmux -L console new-session -d -s console`, so the
    # socket the interactive console actually uses is the named one; plain
    # `tmux` talks to a SECOND server on /tmp/tmux-1000/default. Getting this
    # wrong is not visibly broken — the session starts and Remote Control
    # works, it is just invisible to `tmux ls` in the console and cannot be
    # attached from there. Worse, the has-session guard then only ever sees the
    # server it created, so it reported "already present" for a session the
    # user could not see (caught live 2026-08-19).
    #
    # Note the HA power switch has two different "on" paths and only one
    # reaches this unit. A cold `virsh start` boots the VM and runs it; a
    # restore from bob's `vm-suspend-coquille` managedsave (what a weekly
    # -updates reboot of bob does) resumes RAM, so systemd never re-runs
    # anything — the session is simply still there from before, which is the
    # point of the managedsave. Both paths end with a live `claude` session.
    systemd.services.console-claude-session = lib.mkIf cfg.claudeSession {
      description = "Claude Code with Remote Control, in the console container's `claude` tmux session";
      after = [ "docker-console.service" ];
      requires = [ "docker-console.service" ];
      partOf = [ "docker-console.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Best-effort snapshot on a graceful stop. The timer is what actually
        # makes this survive a crash or a pulled plug — ExecStop never runs
        # then — but on an orderly shutdown it captures the final seconds.
        ExecStop = claudeSnapshot;
      };
      script =
        let docker = "${config.virtualisation.docker.package}/bin/docker";
        in ''
          # Wait until the container is exec-able as ludorl82. NOTHING in the
          # image starts the `-L console` tmux server: the entrypoint is
          # console-entry.sh -> entrypoint.sh -> sshd, and the server only
          # comes to life when a human logs in and tmuxinator attaches. On a
          # cold boot nobody is logged in, so waiting for that server meant
          # waiting forever (2026-08-20: 130 s timeout, no windows restored,
          # every HA button answered "no 'claude' tmux session"). Creating
          # the `claude` session below brings the server up on the SAME named
          # socket (/tmp/tmux-1000/console), which the later interactive
          # login joins — there is no second-server risk on a NAMED socket,
          # only on the default one.
          ready=
          for _ in $(seq 1 60); do
            if ${docker} exec -u ludorl82 console tmux -V >/dev/null 2>&1; then
              ready=1; break
            fi
            sleep 2
          done
          if [ -z "$ready" ]; then
            echo "console container never became exec-able; no claude session started" >&2
            exit 1
          fi

          tm() { ${docker} exec -u ludorl82 console tmux -L console "$@"; }

          # The FIXED windows (cfg.claudeFixedWindows, Ludo 2026-10-31):
          # backlog at window 1, alertes-matinales at window 2, always. Each has
          # a STABLE session id kept in a file in the bind-mounted home
          # (~/.claude/<name>-session-id, backlog's file predates the list), so
          # the conversation is the SAME one across cold boots, even when it
          # has fallen out of the snapshot.
          fixed="${lib.concatStringsSep " " cfg.claudeFixedWindows}"
          fixed_id() {
            idfile="/home/ludorl82/.claude/$1-session-id"
            b="$(${docker} exec -u ludorl82 console sh -c "cat $idfile 2>/dev/null")"
            if [ -z "$b" ]; then
              b="$(cat /proc/sys/kernel/random/uuid)"
              ${docker} exec -u ludorl82 console sh -c "umask 077; printf %s '$b' > $idfile"
            fi
            printf %s "$b"
          }
          # --resume when the transcript is on disk, else keep the id but start fresh.
          fixed_mode() {
            if ${docker} exec -u ludorl82 console \
                 find /home/ludorl82/.claude/projects -name "$1.jsonl" -print -quit 2>/dev/null | grep -q .; then
              printf -- '--resume %s' "$1"
            else
              printf -- '--session-id %s' "$1"
            fi
          }
          # Put fixed window $1 at index $2. ADDITIVE and polite: it never
          # closes, renames or moves another window. On a fresh session (the
          # case Ludo asked to guarantee) the index is always free. On a live
          # session whose slot holds someone else's work, it says so in the
          # journal and leaves both alone; the window comes back at its number
          # the next time the session is created.
          ensure_fixed() {
            name="$1"; pos="$2"
            # grep + cut, not awk: the unit's PATH is coreutils, findutils,
            # grep, sed and systemd only (awk failed the 2026-10-31 deploy).
            at="$(tm list-windows -t claude -F '#{window_index}|#{window_name}' 2>/dev/null | grep "^$pos|" | cut -d'|' -f2-)"
            if tm has-session -t claude 2>/dev/null \
               && tm list-windows -t claude -F '#{window_name}' | grep -qxF "$name"; then
              idx="$(tm display-message -p -t "claude:$name" '#{window_index}')"
              if [ "$idx" = "$pos" ]; then
                echo "$name already at window $pos"
              elif [ -z "$at" ]; then
                tm move-window -s "claude:$name" -t "claude:$pos"
                echo "moved $name from window $idx to $pos"
              else
                echo "WARNING: $name is window $idx, but $pos is taken by '$at'; left alone" >&2
              fi
              return 0
            fi
            if [ -n "$at" ]; then
              echo "WARNING: no $name window, and window $pos is taken by '$at'; not created" >&2
              return 0
            fi
            bid="$(fixed_id "$name")"
            bcmd="/home/ludorl82/.local/bin/claude $(fixed_mode "$bid") --remote-control $name"
            if tm has-session -t claude 2>/dev/null; then
              tm new-window -d -t "claude:$pos" -n "$name" -c /home/ludorl82/tmp "$bcmd"
            else
              tm new-session -d -s claude -n "$name" -c /home/ludorl82/tmp "$bcmd"
              # base-index comes from the user's tmux.conf; do not rely on it.
              idx="$(tm display-message -p -t "claude:$name" '#{window_index}')"
              [ "$idx" = "$pos" ] || tm move-window -s "claude:$name" -t "claude:$pos"
            fi
            tm set-option -w -t "claude:$name" @claude_session_id "$bid"
            echo "ensured the $name window at $pos (session $bid)"
          }
          ensure_all_fixed() {
            pos=0
            for f in $fixed; do pos=$((pos + 1)); ensure_fixed "$f" "$pos"; done
          }

          # Idempotent: a session that is already there is the desired state and
          # must NOT be replaced — it may be holding live work. Still guarantee
          # the fixed windows (additive) before leaving the rest alone.
          if tm has-session -t claude 2>/dev/null; then
            echo "tmux session 'claude' already present, leaving it alone"
            ensure_all_fixed
            exit 0
          fi

          # Creating the session: the fixed windows FIRST, so they take 1, 2, …
          # and every restored window lands after them.
          ensure_all_fixed

          # Restore from the snapshot if there is one. Each line is
          # name|session-uuid|cwd, written by console-claude-snapshot from live
          # tmux state (`|` because tmux mangles control characters).
          n=0
          if [ -s ${manifest} ]; then
            while IFS='|' read -r wname uuid wcwd; do
              [ -n "$uuid" ] || continue
              # A fixed window was created above with its own stable id.
              case " $fixed " in *" $wname "*) continue ;; esac
              [ -n "$wcwd" ] || wcwd=/home/ludorl82/tmp
              # Resume only if the transcript is still on disk; otherwise start
              # a fresh conversation that KEEPS the id, so the window's identity
              # survives even when its history does not.
              if ${docker} exec -u ludorl82 console \
                   find /home/ludorl82/.claude/projects -name "$uuid.jsonl" -print -quit 2>/dev/null | grep -q .; then
                mode="--resume $uuid"
              else
                echo "no transcript for $uuid; starting it fresh under the same id"
                mode="--session-id $uuid"
              fi
              cmd="/home/ludorl82/.local/bin/claude $mode --remote-control $wname"
              n=$((n + 1))
              # The session exists (fixed windows); the next free index is
              # past them.
              tm new-window -d -t "claude:" -n "$wname" -c "$wcwd" "$cmd" || continue
              tm set-option -w -t "claude:$wname" @claude_session_id "$uuid"
            done < ${manifest}
            echo "restored $n window(s) from the snapshot"
          fi

        '';
    };

    # Snapshot the live window list so a COLD boot can rebuild it. A restore
    # from bob's managedsave needs none of this — it resumes RAM — so this
    # exists purely for the real-power-off path.
    #
    # tmux is the source of truth, not a file we maintain alongside it: each
    # window carries its own @claude_session_id, so a window closed by hand
    # simply stops being listed. There is nothing to keep in sync and no drift
    # to reconcile.
    systemd.services.console-claude-snapshot = lib.mkIf cfg.claudeSession {
      description = "Snapshot the console's Claude tmux windows for cold-boot restore";
      serviceConfig = { Type = "oneshot"; ExecStart = claudeSnapshot; };
    };
    systemd.timers.console-claude-snapshot = lib.mkIf cfg.claudeSession {
      description = "Periodic snapshot of the console's Claude tmux windows";
      wantedBy = [ "timers.target" ];
      timerConfig = { OnBootSec = "5min"; OnUnitActiveSec = "5min"; };
    };

    # Installs OpenCode (pinned) and the console's shared commands in the
    # container's bind-mounted home. (The unit's name is older than its job: it
    # also opened a Qwen Code session on Alibaba until 2026-12-09.)
    systemd.services.console-qwen-session = lib.mkIf cfg.qwenSession {
      description = "Install OpenCode and the labo-* commands in the console container";
      after = [ "docker-console.service" ];
      partOf = [ "docker-console.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = "10min"; };
      script = let docker = "${config.virtualisation.docker.package}/bin/docker"; in ''
        for _ in $(seq 1 60); do ${docker} exec -u ludorl82 console true 2>/dev/null && break; sleep 2; done
        want=${opencodeVersion}
        have=$(${docker} exec -u ludorl82 console sh -c '$HOME/.local/bin/opencode --version 2>/dev/null' || true)
        if [ "$have" != "$want" ]; then
          echo "installing opencode $want (had: ''${have:-none})"
          ${docker} exec -u ludorl82 console sh -c "npm install -g --prefix \$HOME/.local opencode-ai@$want >/dev/null"
        fi
        d=/home/ludorl82/.local/share/qwen-voice
        # The directory itself first: `install -D` creates missing parents as
        # ROOT (-o only applies to the file). -d also fixes an existing one.
        ${pkgs.coreutils}/bin/install -d -m 0700 -o ludorl82 -g users $d
        # Ludo's own `opencode` (qwen4 on bob, see opencodeLocalConfig). The
        # .jsonc is the name OpenCode gives the stub it writes itself; owning
        # that one keeps a single global file. Directory first, as ludorl82.
        ${pkgs.coreutils}/bin/install -d -m 0755 -o ludorl82 -g users /home/ludorl82/.config/opencode
        ${pkgs.coreutils}/bin/install -m 0644 -o ludorl82 -g users ${opencodeLocalConfig} /home/ludorl82/.config/opencode/opencode.jsonc
        ${pkgs.coreutils}/bin/install -m 0644 -o ludorl82 -g users ${./opencode-console.md} /home/ludorl82/.config/opencode/console.md
        # Rules both agents follow (console-agents.md): OpenCode reads it from
        # its instructions, Claude Code as its user-level CLAUDE.md, loaded by
        # every session in the console whatever the directory. This file owns
        # ~/.claude/CLAUDE.md: a rule written there by hand is overwritten.
        ${pkgs.coreutils}/bin/install -m 0644 -o ludorl82 -g users ${./console-agents.md} /home/ludorl82/.config/opencode/console-agents.md
        ${pkgs.coreutils}/bin/install -m 0644 -o ludorl82 -g users ${./console-agents.md} /home/ludorl82/.claude/CLAUDE.md
        # Its own memory: the directory, and an index only if there is none
        # (it is OpenCode's to write; never overwritten from here).
        ${pkgs.coreutils}/bin/install -d -m 0700 -o ludorl82 -g users ${opencodeMemory}
        [ -e ${opencodeMemory}/MEMOIRE.md ] || ${pkgs.coreutils}/bin/install -m 0600 -o ludorl82 -g users ${opencodeMemoryIndex} ${opencodeMemory}/MEMOIRE.md
        # Its labo-mcp token, read from the Secret with the console's admin
        # kubeconfig (inside the container, as ludorl82), rewritten on every
        # run so a rotated Secret lands with the next activation. A failure
        # leaves the old file: OpenCode then just lacks the labo_* tools.
        ${docker} exec -u ludorl82 console sh -c 'umask 077; mkdir -p "$(dirname ${laboMcpTokenFile})" \
          && j=$(kubectl -n labo-mcp get secret labo-mcp-console -o jsonpath="{.data.jeton}" | base64 -d) \
          && [ ''${#j} -ge 32 ] && printf %s "$j" > ${laboMcpTokenFile}.new && mv ${laboMcpTokenFile}.new ${laboMcpTokenFile}' \
          || echo "labo-mcp-console token not refreshed; opencode keeps the previous one (or has no labo_* tools)"
        # Qwen Code leftovers: before 2026-09-27, and the interactive session on
        # Alibaba retired 2026-12-09 (Ludo). Its tmux session is closed if it
        # still runs Qwen Code (the pane's start command names the script).
        rm -f $d/qwen-session.sh $d/system-settings.json $d/qwen-settings.json $d/qwen-interactive.sh
        tm() { ${docker} exec -u ludorl82 console tmux -L console "$@"; }
        if tm list-panes -s -t qwen -F '#{pane_start_command}' 2>/dev/null | grep -q qwen-interactive.sh; then
          tm kill-session -t qwen && echo "closed the retired qwen (Alibaba) session"
        fi
        # Fast read-only answers for the questions asked most (by voice too):
        # one command instead of ten guesses. On the console's PATH, so Claude,
        # Qwen and a human all use the same ones.
        ${pkgs.coreutils}/bin/install -D -m 0755 -o ludorl82 -g users \
          ${../scripts/labo-alertes.py} /home/ludorl82/.local/bin/labo-alertes
        ${pkgs.coreutils}/bin/install -D -m 0755 -o ludorl82 -g users \
          ${../scripts/labo-sante.sh} /home/ludorl82/.local/bin/labo-sante
        # Hosts read through an allowlist.
        ${pkgs.coreutils}/bin/install -D -m 0755 -o ludorl82 -g users \
          ${../scripts/labo-lire.sh} /home/ludorl82/.local/bin/labo-lire
        # The same road for the Claude app (labo-mcp's labo_lire_hote): the
        # forced command of its key in hosts/coquille/configuration.nix.
        ${pkgs.coreutils}/bin/install -D -m 0755 -o ludorl82 -g users \
          ${../scripts/labo-lire-distant.sh} /home/ludorl82/.local/bin/labo-lire-distant
        # Claude's limits and Claude Code's consumption, read by the same key
        # (labo-lire-distant, word « conso-claude »).
        ${pkgs.coreutils}/bin/install -D -m 0755 -o ludorl82 -g users \
          ${../scripts/labo-conso-claude.py} /home/ludorl82/.local/bin/labo-conso-claude
        want=${ccusageVersion}
        have=$(${docker} exec -u ludorl82 console sh -c '$HOME/.local/bin/ccusage --version 2>/dev/null' || true)
        # It prints « ccusage X.Y.Z ». A failed npm (no network) must not stop
        # the installs below: labo-conso-claude then says ccusage is missing.
        if [ "''${have#ccusage }" != "$want" ]; then
          echo "installing ccusage $want (had: ''${have:-none})"
          ${docker} exec -u ludorl82 console sh -c "npm install -g --prefix \$HOME/.local ccusage@$want >/dev/null" \
            || echo "ccusage $want: npm install failed, claude_conso keeps the limits only"
        fi
        # How a Claude Code session started by labo-taches-relais (a task said
        # into the Claude app) reports back: its summary, read in the app.
        ${pkgs.coreutils}/bin/install -D -m 0755 -o ludorl82 -g users \
          ${../scripts/labo-tache-fin.py} /home/ludorl82/.local/bin/labo-tache-fin
        # The Cloudflare Origin roots automatron's certificate is pinned to
        # (read by k3s-iac labo-mcp/utilisateur-ha.py). Directory first, owned
        # by ludorl82 (install -D would create it as root — see qwen-voice above).
        ${pkgs.coreutils}/bin/install -d -m 0755 -o ludorl82 -g users /home/ludorl82/.local/share/labo-ha
        ${pkgs.coreutils}/bin/install -m 0644 -o ludorl82 -g users \
          ${./cloudflare-origin-roots.crt} /home/ludorl82/.local/share/labo-ha/cloudflare-origin-roots.crt
      '';
    };

    systemd.tmpfiles.rules = [
      "d /home/ludorl82/.ssh 0700 ludorl82 users -"
    ];
    system.activationScripts.consoleAuthorizedKeys =
      let
        keysFile = pkgs.writeText "console-authorized-keys"
          (lib.concatStringsSep "\n" config.users.users.ludorl82.openssh.authorizedKeys.keys + "\n");
      in ''
        install -D -m 0600 -o ludorl82 -g users ${keysFile} /home/ludorl82/.ssh/authorized_keys
      '';
  };
}
