# asterisk-bob (2026-10-26) — Bob by phone, for the car. On worker2 until
# 2026-10-29, then alone in its own VM, robin (hosts/robin).
#
#   cell phone ─▶ voip.ms DID ─▶ Asterisk (here, robin) ─▶ Home Assistant's
#   VoIP integration (192.0.2.34:5060) ─▶ Assist pipeline ─▶ Bob
#
# Why a phone call: Android treats a call as first class. Maps can stay on
# screen, the car's audio carries it, the screen can turn off — everything a
# browser tab or an app does not survive. Why Asterisk in front of HA: the
# reported working path is voip.ms → Asterisk → HA VoIP; HA cannot register
# to a provider by itself, and Asterisk gives the guard rails for free:
#
#   - it REGISTERS outbound to voip.ms: no SIP port opened to the Internet;
#   - voip.ms itself only routes Ludo's cell (CallerID filter → sub-account,
#     default routing = hangup); the dialplan checks the number AGAIN;
#   - except anonymous calls (2026-10-31): the Google Home calls without a
#     caller ID and cannot type a PIN, so voip.ms routes « Anonymous » here
#     too, and only Ludo's phone can let one in (no PIN; below);
#   - the caller approves the call on their own phone before Bob answers
#     (Home Assistant notification, 2026-10-30; below), or types the PIN
#     on the keypad (DTMF), 3 tries — during the wait, or after it when
#     the phone gave no answer;
#   - NO outbound route from any call: nothing a caller, Home Assistant or
#     LiveKit does can dial a number, 911 included (voip.ms bills $75 per
#     911 attempt without E911, and the account has 911 dialing off anyway).
#     The one way out is the callback below, started by a call file only.
#
# Secrets stay out of git (this repo has a public snapshot). They live in
# /var/lib/asterisk-bob (root, 0700), seeded once out of band; there is no
# kp-get on this host, and the KeePass cp-1 password does not travel here:
#   - sip-password: KeePass « VoIP.ms SIP Bob » (sub-account 100000_asterisk);
#   - nip:          KeePass « Bob NIP »;
#     both piped from the jumphost, never displayed:
#       ssh worker2 kp-get "VoIP.ms SIP Bob" | ssh robin sudo install -m 0600 /dev/stdin /var/lib/asterisk-bob/sip-password
#   - env: BOB_APPELANT=<10 digits>, the allowed caller; optionally
#     BOB_APPELANT2=<10 digits>, a guest of the house, who then needs
#   - nip2:         the guest's own PIN (KeePass, its own entry);
#   - kuma-push-url: Kuma monitor 85's push URL (below);
#   - ntfy-token: ntfy user `asterisk-bob`, write-only on topic « textos »
#     (optional: missing = no notification);
#   - ha-token: Home Assistant user « Ligne de Bob » (not an admin), KeePass
#     « Home Assistant Ligne de Bob Token » (optional: missing = the PIN).
# asterisk-bob-secrets (root) turns them at start into /run/asterisk-bob
# (group asterisk, 0640); Asterisk #includes them.
#
# Texts (2026-10-29): voip.ms delivers the SMS received at Bob's number to
# this sub-account as a SIP MESSAGE (DID setting « SMS/MMS SIP Account »).
# Asterisk does nothing with it but ring Ludo's phone through ntfy, at once,
# instead of sms-mcp polling voip.ms: « Texto de 514-555-0101 » and the text
# itself (Ludo, 2026-10-29). A text comes from anyone, so nothing of it goes
# near a shell: the dialplan writes the body and the sender to files with
# Asterisk's own FILE(), then runs the script with NO argument; the script
# sends every file waiting in /run/asterisk-bob/textos as raw bytes and
# deletes it. ntfy keeps the message in its cache (12 h by default), on aws.
#
# Approval (2026-10-30): user02 typed her PIN and no tone ever reached
# Asterisk. Now the caller's phone asks instead: Asterisk starts
# asterisk-bob-approbation in the background, which calls Home Assistant's
# script.bob_appel_approbation (ha-iac packages/ligne_bob.yaml) and waits for
# its answer; HA sends « C'est moi / Refuser » to the caller's phone (Ludo's
# or user02's, by QUI) and answers ok, non or delai after 45 s. The script
# writes that word to /run/asterisk-bob/approbations/<UNIQUEID>; the
# dialplan beeps every 2 s until it appears, listening for the PIN
# meanwhile. ok = Bob; non = hang up; delai or erreur (HA down, no token) =
# the PIN.
#
# Callback (2026-11-04, « appelle user02 » from the Claude app): sms-mcp (k3s-iac)
# relays sms_appeler; it names a contact of its whitelist and sends that
# number, by ssh, to user `rappel` here, whose key FORCES the command
# asterisk-bob-rappel (run as asterisk by sudo, nothing else allowed). The
# script checks the number again (10 NANPA digits, no 911/N11, 900, 976, not
# Ludo nor the lab), keeps its own limit (6 an hour, one at a time) and drops
# a call file. Asterisk rings LUDO's cell first (from the lab's number,
# BOB_DID); only when he answers and presses 1 does [rappel] dial the
# contact, who sees the lab's number (Ludo, 2026-11-05: the voip.ms
# sub-account forces it anyway, « CallerID Number » = the DID, and a number
# voip.ms does not own reads as spam more often). Ludo's cell instead, no
# deploy, once that portal field is emptied:
#   asterisk -rx 'database put bob rappel-affiche cell'
#   asterisk -rx 'database del bob rappel-affiche'      (the lab's again)
# A voicemail never presses 1: a wrong name, an unwanted call or a model
# pushed by a text costs at most a missed call on Ludo's phone.
{ config, lib, pkgs, ... }:
let
  rtpStart = 10000;
  rtpEnd = 10099;
  # The public half of the key in k3s-iac's Secret sms-mcp-rappel. Empty =
  # no callback (user `rappel` has no key).
  rappelCle = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMYDUMMY0000 reader@example";
  rappelLimiteHeure = 6;
  # Seconds between the request and Ludo's phone ringing: Claude has time to
  # say « ton cell va sonner » before the call cuts the voice conversation.
  rappelDelai = 6;
  # sms-mcp's ssh, run by ssh's forced command as asterisk (sudo). Reads ONE
  # line, 10 digits, on stdin; answers one word: ok, occupe, limite, refuse
  # or panne. The number never reaches a command line or the journal.
  rappel = pkgs.writeShellApplication {
    name = "asterisk-bob-rappel";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux pkgs.gnugrep pkgs.gawk config.services.asterisk.package ];
    text = ''
      d=/run/asterisk-bob/rappels
      spool=/var/spool/asterisk
      dit() { echo "$1"; logger -t asterisk-bob-rappel "$1 : $2"; exit 0; }
      cible=""
      IFS= read -r -t 5 cible || true
      [[ "$cible" =~ ^[2-9][0-9]{2}[2-9][0-9]{6}$ ]] || dit refuse "pas 10 chiffres nord-américains"
      case "''${cible:0:3}" in 900|976|[2-9]11) dit refuse "indicatif ''${cible:0:3}" ;; esac
      case "''${cible:3:3}" in [2-9]11) dit refuse "central N11" ;; esac
      g=/run/asterisk-bob/globals.conf
      ludo=$(grep -m1 '^BOB_APPELANT=' "$g" | cut -d= -f2 || true)
      did=$(grep -m1 '^BOB_DID=' "$g" | cut -d= -f2 || true)
      [[ "$ludo" =~ ^[0-9]{10}$ ]] || dit panne "BOB_APPELANT illisible"
      [ -d "$d" ] || dit panne "pas de $d"
      if [ "$cible" = "$ludo" ] || [ "$cible" = "$did" ]; then dit refuse "Ludo ou le labo lui-même"; fi
      exec 9>"$d/.verrou"
      flock -w 10 9 || dit occupe "verrou"
      maintenant=$(date +%s)
      touch "$d/heure"
      awk -v n="$maintenant" '$1 > n - 3600' "$d/heure" > "$d/heure.tmp"
      mv -f "$d/heure.tmp" "$d/heure"
      [ "$(wc -l < "$d/heure")" -lt ${toString rappelLimiteHeure} ] || dit limite "${toString rappelLimiteHeure} dans l'heure"
      if compgen -G "$spool/outgoing/rappel-*.call" > /dev/null; then dit occupe "rappel en attente"; fi
      if asterisk -rx "group show channels rappel" | grep -qw rappel; then dit occupe "rappel en cours"; fi
      id="$maintenant-$$"
      t=$(mktemp -p "$spool/tmp" rappel.XXXXXX)
      {
        echo "Channel: PJSIP/$ludo@voipms-sortie"
        [ -z "$did" ] || echo "CallerID: \"Labo\" <$did>"
        echo "WaitTime: 30"
        echo "MaxRetries: 0"
        echo "Context: rappel"
        echo "Extension: s"
        echo "Priority: 1"
        echo "Setvar: RAPPEL_CIBLE=$cible"
        echo "Archive: no"
      } > "$t"
      chmod 0640 "$t"
      # A future mtime: Asterisk waits until then.
      touch -d "@$((maintenant + ${toString rappelDelai}))" "$t"
      mv "$t" "$spool/outgoing/rappel-$id.call"
      echo "$maintenant" >> "$d/heure"
      dit ok "rappel $id dans ${toString rappelDelai} s"
    '';
  };

  # Called by the dialplan with NO argument, after it wrote <id>.texte and
  # <id>.de into /run/asterisk-bob/textos. Sends each waiting text to ntfy,
  # body as raw bytes (curl --data-binary @file: never parsed, never in a
  # command line), then deletes it. Exits 0 whatever happens: a failed
  # notification must not change how Asterisk answers voip.ms.
  notifieTexto = pkgs.writeShellApplication {
    name = "asterisk-bob-notifie-texto";
    runtimeInputs = [ pkgs.curl pkgs.coreutils pkgs.gnused pkgs.util-linux ];
    text = ''
      d=/run/asterisk-bob/textos
      jeton=/run/asterisk-bob/ntfy-token
      exec 9>"$d/.verrou"
      flock 9
      for t in "$d"/*.texte; do
        [ -e "$t" ] || continue
        de="''${t%.texte}.de"
        # « "5145550101" <sip:5145550101@montreal1.voip.ms> » -> 514-555-0101
        num=$(sed -n 's/.*<sip:+\{0,1\}1\{0,1\}\([0-9]\{10\}\)@.*/\1/p' "$de" 2>/dev/null | head -n 1)
        if [ -n "$num" ]; then
          titre="Texto de ''${num:0:3}-''${num:3:3}-''${num:6:4}"
        else
          titre="Texto au numero de Bob"
        fi
        if [ ! -s "$jeton" ]; then
          echo "asterisk-bob: pas de $jeton, pas de notification" >&2
        elif ! head -c 3500 "$t" | curl -fsS -m 10 -o /dev/null https://ntfy.pub.example.com/textos \
            -H "Authorization: Bearer $(cat "$jeton")" \
            -H "Title: $titre" -H "Priority: 3" -H "Tags: speech_balloon" \
            --data-binary @-; then
          echo "asterisk-bob: notification ntfy échouée" >&2
        fi
        rm -f "$t" "$de"
      done
      exit 0
    '';
  };

  # Called by the dialplan as `asterisk-bob-approbation <qui> <UNIQUEID>`,
  # in the background. Both arguments are Asterisk's own (QUI is set by the
  # dialplan, UNIQUEID is digits and a dot), and are checked again here.
  approbation = pkgs.writeShellApplication {
    name = "asterisk-bob-approbation";
    runtimeInputs = [ pkgs.curl pkgs.coreutils pkgs.jq pkgs.findutils ];
    text = ''
      d=/run/asterisk-bob/approbations
      qui=''${1:-}
      appel=''${2:-}
      case "$qui" in ludo|invite|anonyme) ;; *) exit 0 ;; esac
      [[ "$appel" =~ ^[0-9]+\.[0-9]+$ ]] || exit 0
      # Leftovers of calls hung up while waiting.
      find "$d" -maxdepth 1 -type f -mmin +10 -delete 2>/dev/null || true
      decision=erreur
      jeton=/run/asterisk-bob/ha-token
      if [ -s "$jeton" ]; then
        # 55 s: HA gives up at 45 s and still answers (delai).
        if rep=$(curl -fsS -m 55 \
            --cacert ${./cloudflare-origin-roots.crt} \
            --resolve automatron.family.example:443:192.0.2.34 \
            -H "Authorization: Bearer $(cat "$jeton")" \
            -H "Content-Type: application/json" \
            -d "$(jq -cn --arg qui "$qui" --arg appel "$appel" '{qui: $qui, appel: $appel}')" \
            'https://automatron.family.example/api/services/script/bob_appel_approbation?return_response'); then
          d2=$(printf '%s' "$rep" | jq -r '.service_response.decision // empty' 2>/dev/null || true)
          case "$d2" in ok|non|delai) decision=$d2 ;; *) echo "asterisk-bob: réponse de HA illisible" >&2 ;; esac
        else
          echo "asterisk-bob: HA injoignable, retour au NIP" >&2
        fi
      else
        echo "asterisk-bob: pas de $jeton, retour au NIP" >&2
      fi
      printf '%s' "$decision" > "$d/.$appel"
      mv -f "$d/.$appel" "$d/$appel"
      exit 0
    '';
  };
in
{
  services.asterisk = {
    enable = true;
    # Only what is written below: the sample configs (iax, sample pjsip
    # endpoints…) would load accounts nobody wants listening.
    useTheseDefaultConfFiles = [ ];
    confFiles = {
      "modules.conf" = ''
        [modules]
        autoload=yes
      '';
      "logger.conf" = ''
        [general]
        [logfiles]
        console => notice,warning,error
        messages => notice,warning,error,verbose
      '';
      "rtp.conf" = ''
        [general]
        rtpstart=${toString rtpStart}
        rtpend=${toString rtpEnd}
      '';
      "pjsip.conf" = ''
        [transport-udp]
        type=transport
        protocol=udp
        bind=0.0.0.0:5060
        local_net=192.0.2.0/24
        local_net=198.18.0.0/15
        local_net=192.168.0.0/16

        ; voip.ms, POP Montréal 01. The sub-account has NAT=yes: voip.ms sends
        ; media back where ours comes from (symmetric RTP), so no port forward.
        #include /run/asterisk-bob/pjsip-auth.conf

        [voipms]
        type=registration
        transport=transport-udp
        outbound_auth=voipms-auth
        server_uri=sip:montreal1.voip.ms
        client_uri=sip:100000_asterisk@montreal1.voip.ms
        contact_user=100000_asterisk
        retry_interval=60
        forbidden_retry_interval=600
        ; A single rejection from voip.ms (seen ~2026-12-07) used to be final:
        ; auth_rejection_permanent defaults to yes, and fatal_retry_interval to 0,
        ; so the line stayed down 4+ days until a manual `pjsip send register`.
        ; Keep retrying, forever.
        auth_rejection_permanent=no
        fatal_retry_interval=300
        max_retries=1000000
        expiration=300
        line=yes
        endpoint=voipms

        [voipms]
        type=aor
        contact=sip:montreal1.voip.ms
        qualify_frequency=60

        [voipms]
        type=endpoint
        transport=transport-udp
        context=depuis-voipms
        message_context=textos-voipms
        disallow=all
        allow=ulaw
        outbound_auth=voipms-auth
        aors=voipms
        from_user=100000_asterisk
        rtp_symmetric=yes
        force_rport=yes
        rewrite_contact=yes
        direct_media=no
        dtmf_mode=rfc4733
        ; No media for 30 s = the call is dead: hang up. voip.ms sends 50
        ; packets a second even while Ludo says nothing (measured on a
        ; test call, 2026-10-29), so silence never trips it. Without it, a
        ; call whose BYE never reached us stayed up 40 h 48 (2026-10-27 to
        ; 10-29), Asterisk streaming into the void; voip.ms had closed it
        ; and billed 2 min 28 s.
        rtp_timeout=30

        [voipms]
        type=identify
        endpoint=voipms
        match=montreal1.voip.ms
        ; The callback's way out (2026-11-04), used ONLY by the call file of
        ; asterisk-bob-rappel and by [rappel]; no context dials it from a
        ; call. Same account and AOR as [voipms]. from_user is REQUIRED: voip.ms
        ; finds the account by the From user, and without it (From = the DID)
        ; it answers 200 OK and hangs up at once, with no 407 challenge and no
        ; CDR (first real try, 2026-11-05). The caller ID shown is the
        ; sub-account's forced callerid_number anyway. No identify: what
        ; comes in from voip.ms still lands on [voipms].
        [voipms-sortie]
        type=endpoint
        transport=transport-udp
        context=rien
        disallow=all
        allow=ulaw
        outbound_auth=voipms-auth
        aors=voipms
        from_user=100000_asterisk
        from_domain=montreal1.voip.ms
        send_rpid=yes
        send_pai=yes
        trust_id_outbound=yes
        rtp_symmetric=yes
        force_rport=yes
        rewrite_contact=yes
        direct_media=no
        dtmf_mode=rfc4733
        rtp_timeout=30

        ; Home Assistant's VoIP integration: Asterisk calls it, never the
        ; other way round (its context is empty).
        ;
        ; Two things HA does that the first test calls ran into (2026-10-26):
        ; - it answers in OPUS only, whatever is offered: with allow=ulaw
        ;   there was no common codec, Asterisk hung up (Q.850 cause 58)
        ;   right after the PIN. codec_opus_open_source transcodes ulaw
        ;   (voip.ms) <-> opus (HA).
        ; - its 200 OK echoes OUR Contact back as its own, so ACK and BYE
        ;   went to Asterisk itself; rewrite_contact sends them to where
        ;   the answer came from (192.0.2.34:5060).
        [ha]
        type=aor
        contact=sip:bob@192.0.2.34:5060

        [ha]
        type=endpoint
        transport=transport-udp
        context=rien
        disallow=all
        allow=opus
        aors=ha
        direct_media=no
        rewrite_contact=yes
        force_rport=yes
        dtmf_mode=rfc4733
        ; HA sends a frame every 20 ms, silent ones included, for as long as
        ; it holds the call. In the zombie call above HA had stopped (it
        ; restarted mid-call and sends no BYE when it drops a call): 30 s
        ; without its media ends the call instead of leaving Ludo talking
        ; to nobody.
        rtp_timeout=30

        ; LiveKit (k3s-iac bob-livekit, since 2026-10-29): its SIP bridge, on
        ; 5070 of whichever node runs the pod (bob, luna, stella or vega;
        ; each opens 5070 and its RTP range to this host only,
        ; modules/bob-livekit-host.nix). The Dial below calls all four at
        ; once; only the node that runs the pod answers. A node added there
        ; goes here too. G.711 like voip.ms: no transcoding, and no jitter
        ; buffer, LiveKit paces its audio itself. Like [ha], it can never
        ; dial out.
        [livekit]
        type=aor
        contact=sip:bob@192.0.2.129:5070
        contact=sip:bob@192.0.2.140:5070
        contact=sip:bob@192.0.2.98:5070
        contact=sip:bob@192.0.2.97:5070

        [livekit]
        type=endpoint
        transport=transport-udp
        context=rien
        disallow=all
        allow=ulaw
        aors=livekit
        direct_media=no
        rewrite_contact=yes
        force_rport=yes
        dtmf_mode=rfc4733
      '';
      "extensions.conf" = ''
        [general]
        static=yes
        writeprotect=yes

        [globals]
        #include /run/asterisk-bob/globals.conf

        ; Calls from voip.ms, whatever the dialled extension.
        [depuis-voipms]
        exten => _X.,1,Goto(bob,s,1)
        exten => _[a-z].,1,Goto(bob,s,1)
        exten => s,1,Goto(bob,s,1)

        [bob]
        ; The number again (voip.ms already filtered): last 10 digits, so
        ; +1 or 1 prefixes do not matter. Two callers at most: Ludo, and an
        ; optional guest of the house (2026-10-29), each with their own PIN.
        ; QUI says which to LiveKit (X-Bob-Appelant): Bob gives the guest the
        ; house, not the lab. The guest always goes to LiveKit: Home
        ; Assistant's phone agent cannot tell callers apart.
        exten => s,1,NoOp(Appel de ''${CALLERID(num)})
         same => n,GotoIf($["''${CALLERID(num):-10}" = "''${BOB_APPELANT}"]?ludo)
         same => n,GotoIf($["''${BOB_APPELANT2}" != "" & "''${CALLERID(num):-10}" = "''${BOB_APPELANT2}"]?invite)
         same => n,GotoIf($["''${TOLOWER(''${CALLERID(num)})}" = "anonymous" | "''${CALLERID(num)}" = ""]?anonyme)
         same => n,Hangup(21)
         same => n(ludo),Set(QUI=ludo)
         same => n,Set(LE_NIP=''${BOB_NIP})
         same => n,Goto(connu)
         same => n(invite),Set(QUI=invite)
         same => n,Set(LE_NIP=''${BOB_NIP2})
         same => n,Goto(connu)
        ; Anonymous (2026-10-31): the Google Home calls without a caller ID
        ; and cannot type a PIN (and a Canadian resident cannot make it show
        ; their number). Only Ludo's phone lets one in — never user02's (Ludo:
        ; do not bother her) — with a message that says « anonymous »; no
        ; PIN at all, or anyone could try PINs. Once approved it is Ludo.
        ; A stranger calling masked must not flood Ludo with notifications:
        ; one anonymous call at a time, 5 an hour (counted in AstDB, one
        ; hour key reset, so nothing piles up); beyond, refused unseen.
         same => n(anonyme),Set(GROUP()=anonyme)
         same => n,GotoIf($[''${GROUP_COUNT(anonyme)} > 1]?trop)
         same => n,Set(HEURE=''${STRFTIME(''${EPOCH},,%Y%m%d%H)})
         same => n,GotoIf($["''${DB(bob/anonyme-heure)}" = "''${HEURE}"]?compte)
         same => n,Set(DB(bob/anonyme-heure)=''${HEURE})
         same => n,Set(DB(bob/anonyme-nombre)=0)
         same => n(compte),Set(DB(bob/anonyme-nombre)=$[''${DB(bob/anonyme-nombre)} + 1])
         same => n,GotoIf($[''${DB(bob/anonyme-nombre)} > 5]?trop)
         same => n,Set(QUI=anonyme)
         same => n,Set(LE_NIP=)
         same => n,Goto(connu)
         same => n(trop),Hangup(21)
         same => n(connu),Answer()
         same => n,Wait(1)
        ; The caller's phone approves (see the top). The file appears once
        ; the script has HA's word; 30 rounds of ~2.5 s cover HA's 45 s.
        ; The PIN works all along (2026-10-31): each round listens 2 s for
        ; it instead of a plain Wait, so a notification that vanished or
        ; never came does not leave the caller stuck. 3 wrong PINs in all,
        ; this phase and the next together.
         same => n,Set(APPRO=/run/asterisk-bob/approbations/''${UNIQUEID})
         same => n,System(${approbation}/bin/asterisk-bob-approbation ''${QUI} ''${UNIQUEID} 2>&1 | ${pkgs.systemd}/bin/systemd-cat -t asterisk-bob-approbation &)
         same => n,Set(TOURS=0)
         same => n,Set(ESSAIS=0)
         same => n(attend),GotoIf($["''${QUI}" = "anonyme"]?patiente)
         same => n,Read(NIP,beep,''${LEN(''${LE_NIP})},,1,2)
         same => n,GotoIf($["''${NIP}" = ""]?verifie)
         same => n,GotoIf($["''${NIP}" = "''${LE_NIP}"]?approuve)
         same => n,Set(ESSAIS=$[''${ESSAIS} + 1])
         same => n,GotoIf($[''${ESSAIS} >= 3]?refuse)
         same => n,Goto(verifie)
        ; Anonymous: no PIN to listen for, just wait for the phone.
         same => n(patiente),Wait(2)
         same => n(verifie),GotoIf($[''${STAT(e,''${APPRO})}]?lit)
         same => n,Set(TOURS=$[''${TOURS} + 1])
         same => n,GotoIf($[''${TOURS} < 30]?attend)
         same => n,Goto(sansha)
         same => n(lit),Set(REP=''${FILE(''${APPRO})})
         same => n,GotoIf($["''${REP}" = "ok"]?approuve)
         same => n,GotoIf($["''${REP}" != "non"]?sansha)
        ; « Refuser » on the phone, or 3 wrong PINs: someone else has the
        ; number. Hang up.
         same => n(refuse),System(rm -f ''${APPRO})
         same => n,Hangup()
         same => n(approuve),System(rm -f ''${APPRO})
         same => n,GotoIf($["''${QUI}" != "anonyme"]?bob)
         same => n,Set(QUI=ludo)
         same => n,Goto(bob)
        ; No answer from the phone (delai, 75 s) or none to be had (erreur:
        ; HA down, no token): the PIN, as before 2026-10-30.
         same => n(sansha),System(rm -f ''${APPRO})
        ; Anonymous: no PIN behind the phone, hang up.
         same => n,GotoIf($["''${QUI}" = "anonyme"]?refuse)
         same => n(nip),Read(NIP,beep,''${LEN(''${LE_NIP})},,1,10)
         same => n,GotoIf($["''${NIP}" = "''${LE_NIP}"]?bob)
         same => n,Set(ESSAIS=$[''${ESSAIS} + 1])
         same => n,GotoIf($[''${ESSAIS} < 3]?nip)
         same => n,Hangup()
         same => n(bob),GotoIf($["''${QUI}" = "invite"]?livekit)
         same => n,GotoIf($["''${DB(bob/cible)}" = "livekit"]?livekit)
         same => n,Dial(PJSIP/ha,60,b(tampon-ha^s^1))
         same => n,Hangup()
        ; The LiveKit trial: chosen by a key in Asterisk's own database, so
        ; switching takes no deploy and survives a restart:
        ;   asterisk -rx 'database put bob cible livekit'   (trial)
        ;   asterisk -rx 'database del bob cible'           (back to HA)
        ; Without the key, nothing changes: Home Assistant answers.
        ;
        ; h: Bob hangs up by sending « * » (DTMF), Asterisk's disconnect
        ; code, and Asterisk ends both legs itself (2026-10-31). Closing the
        ; LiveKit room alone left the call open: on real calls livekit-sip
        ; held its BYE ~32 s (10:34:15 asked, 10:34:46 sent, after Ludo had
        ; hung up), on 4 calls out of 4; not reproduced on a bench call.
        ; Only the LiveKit side can do it (not H): Ludo's keypad cannot.
         same => n(livekit),Dial(''${PJSIP_DIAL_CONTACTS(livekit)},60,hb(entete-livekit^s^1(''${QUI})))
         same => n,Hangup()

        ; On the LiveKit channel before it is dialled: who is calling, as a
        ; SIP header the LiveKit trunk turns into a participant attribute.
        [entete-livekit]
        exten => s,1,Set(PJSIP_HEADER(add,X-Bob-Appelant)=''${ARG1})
         same => n,Return()

        ; Runs on the HA channel before it is dialled: a jitter buffer on
        ; what we READ from HA. HA's VoIP integration waits for the whole
        ; TTS answer, encodes it to Opus at once, sends nothing meanwhile,
        ; then catches up in a burst (0.7 to 1.8 s of audio in a tenth of a
        ; second, bigger for longer answers). Passed on as is, the cell
        ; network dropped the burst: the start of every answer was cut.
        ; Fixed 2000 ms re-paces it (1000 ms overflowed on a long answer);
        ; the price is ~2 s more before Bob speaks. Measured 2026-10-26.
        [tampon-ha]
        exten => s,1,Set(JITTERBUFFER(fixed)=2000,100)
         same => n,Return()

        ; Texts from voip.ms (SIP MESSAGE): a notification, nothing else.
        ; Asterisk answers voip.ms 202 Accepted on its own. The script takes
        ; no argument: MESSAGE(from) and MESSAGE(body) never reach it.
        ; FILE() writes the bytes as they are, no shell involved; the file
        ; names come from UNIQUEID (Asterisk's, digits and a dot). The
        ; script takes no argument and finds the files itself.
        [textos-voipms]
        exten => _.,1,NoOp(Texto reçu de voip.ms)
         same => n,Set(FILE(/run/asterisk-bob/textos/''${UNIQUEID}.de)=''${MESSAGE(from)})
         same => n,Set(FILE(/run/asterisk-bob/textos/''${UNIQUEID}.texte)=''${MESSAGE(body)})
         same => n,System(${notifieTexto}/bin/asterisk-bob-notifie-texto)
         same => n,Hangup()

        ; The callback (see the top). Only a call file of asterisk-bob-rappel
        ; lands here, on Ludo's leg, once he answered. He presses 1 (two
        ; tries, 8 s each, a beep each): the contact is dialled, with the
        ; lab's number as caller ID, or Ludo's cell when AstDB
        ; bob/rappel-affiche = cell. Anything else: hang up, nobody else rang. The number is
        ; checked again, and one callback at a time.
        [rappel]
        exten => s,1,NoOp(Rappel : Ludo a répondu)
         same => n,Set(GROUP()=rappel)
         same => n,GotoIf($[''${GROUP_COUNT(rappel)} > 1]?fin)
         same => n,GotoIf($[''${REGEX("^[2-9][0-9][0-9][2-9][0-9][0-9][0-9][0-9][0-9][0-9]$" ''${RAPPEL_CIBLE})}]?pret)
         same => n,Goto(fin)
         same => n(pret),Wait(1)
         same => n,Set(ESSAIS=0)
         same => n(demande),Read(CHOIX,beep,1,,1,8)
         same => n,GotoIf($["''${CHOIX}" = "1"]?relie)
         same => n,Set(ESSAIS=$[''${ESSAIS} + 1])
         same => n,GotoIf($[''${ESSAIS} < 2]?demande)
         same => n(fin),Hangup()
         same => n(relie),Set(CALLERID(num)=''${BOB_DID})
         same => n,GotoIf($["''${DB(bob/rappel-affiche)}" != "cell"]?compose)
         same => n,Set(CALLERID(num)=''${BOB_APPELANT})
         same => n(compose),Set(CALLERID(name)=)
         same => n,Dial(PJSIP/''${RAPPEL_CIBLE}@voipms-sortie,45,r)
         same => n,Hangup()
        ; Nothing: Home Assistant (or anything else) cannot dial out.
        [rien]
      '';
    };
  };

  # The secrets, read once at start from /var/lib/asterisk-bob (see the top).
  systemd.services.asterisk-bob-secrets = {
    description = "Asterisk (Bob): SIP password, PIN, allowed caller, ntfy and HA tokens";
    path = [ pkgs.coreutils pkgs.gnugrep ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Group = "asterisk";
      UMask = "0027";
      RuntimeDirectory = "asterisk-bob";
      RuntimeDirectoryMode = "0750";
      RuntimeDirectoryPreserve = "yes";
      EnvironmentFile = "/var/lib/asterisk-bob/env";
    };
    script = ''
      set -euo pipefail
      d=/var/lib/asterisk-bob
      mdp=$(cat "$d/sip-password")
      [ -n "$mdp" ] || { echo "$d/sip-password vide" >&2; exit 1; }
      nip=$(tr -d '[:space:]' < "$d/nip")
      echo "$nip" | grep -Eqx '[0-9]{4,8}' || { echo "Bob NIP : 4 à 8 chiffres attendus" >&2; exit 1; }
      echo "$BOB_APPELANT" | grep -Eqx '[0-9]{10}' || { echo "BOB_APPELANT : 10 chiffres attendus" >&2; exit 1; }
      # The guest: both the number and the PIN, or nobody.
      appelant2=''${BOB_APPELANT2:-}
      nip2=""
      if [ -n "$appelant2" ]; then
        echo "$appelant2" | grep -Eqx '[0-9]{10}' || { echo "BOB_APPELANT2 : 10 chiffres attendus" >&2; exit 1; }
        [ -s "$d/nip2" ] && nip2=$(tr -d '[:space:]' < "$d/nip2")
        if ! echo "$nip2" | grep -Eqx '[0-9]{4,8}'; then
          echo "BOB_APPELANT2 sans nip2 valide (4 à 8 chiffres) : l'invitée est ignorée" >&2
          appelant2="" nip2=""
        fi
      fi
      printf '[voipms-auth]\ntype=auth\nauth_type=userpass\nusername=100000_asterisk\npassword=%s\n' "$mdp" \
        > /run/asterisk-bob/pjsip-auth.conf
      # The lab's own number (the DID), shown on Ludo's phone when the
      # callback rings him; optional (missing = voip.ms's sub-account default).
      did=''${BOB_DID:-}
      if [ -n "$did" ] && ! echo "$did" | grep -Eqx '[0-9]{10}'; then
        echo "BOB_DID : 10 chiffres attendus, ignoré" >&2
        did=""
      fi
      printf 'BOB_NIP=%s\nBOB_APPELANT=%s\nBOB_APPELANT2=%s\nBOB_NIP2=%s\nBOB_DID=%s\n' \
        "$nip" "$BOB_APPELANT" "$appelant2" "$nip2" "$did" > /run/asterisk-bob/globals.conf
      # Where the dialplan drops a text for the notification script (FILE()
      # writes as asterisk).
      install -d -m 0700 -o asterisk -g asterisk /run/asterisk-bob/textos
      # Where the approval script (run by Asterisk) writes HA's answer.
      install -d -m 0700 -o asterisk -g asterisk /run/asterisk-bob/approbations
      # The callback's lock and hour count (asterisk-bob-rappel, as asterisk).
      install -d -m 0700 -o asterisk -g asterisk /run/asterisk-bob/rappels
      if [ -s "$d/ha-token" ]; then
        install -m 0640 "$d/ha-token" /run/asterisk-bob/ha-token
      else
        rm -f /run/asterisk-bob/ha-token
      fi
      if [ -s "$d/ntfy-token" ]; then
        install -m 0640 "$d/ntfy-token" /run/asterisk-bob/ntfy-token
      else
        rm -f /run/asterisk-bob/ntfy-token
      fi
    '';
  };

  systemd.services.asterisk = {
    # The confFiles land in /etc/asterisk, which a switch does not watch: on
    # 2026-10-26 the Opus fix (#259) was on disk and Asterisk kept the old
    # dialog setup until a manual `core reload`. restartTriggers (#260) did
    # nothing: the upstream module sets restartIfChanged = false (a restart
    # drops calls), and the jitter buffer (#261) stayed off until another
    # manual reload. Reload instead: its ExecReload is `core reload`.
    reloadTriggers = lib.attrValues config.services.asterisk.confFiles;
    requires = [ "asterisk-bob-secrets.service" ];
    after = [ "asterisk-bob-secrets.service" "network-online.target" ];
    wants = [ "network-online.target" ];
  };

  # Nothing else watches the line: if Asterisk loses its voip.ms registration
  # the number just stops ringing through, and Ludo finds out from the car.
  # Every minute this pushes the real state to Kuma monitor 85:
  #   up   registered to montreal1.voip.ms
  #   down not registered, or Asterisk does not answer its own console
  #   no push at all (host dead, timer dead) -> Kuma goes red on absence.
  # The push URL carries the monitor's token, so it is NOT in git: seeded
  # out-of-band at /var/lib/asterisk-bob/kuma-push-url (0600 root). Missing
  # file = no push = red, the loud direction (same as ups-kuma-push).
  # Home Assistant's side (the VoIP integration that once stayed wedged after
  # a hangup) is not covered: only a real call shows it.
  systemd.services.asterisk-bob-kuma-push = {
    description = "Tell Kuma whether Bob's phone line is registered";
    serviceConfig.Type = "oneshot";
    path = [ config.services.asterisk.package pkgs.gnugrep pkgs.curl pkgs.coreutils ];
    script = ''
      f=/var/lib/asterisk-bob/kuma-push-url
      [ -s "$f" ] || { echo "no $f: no heartbeat (Kuma turns red on absence)"; exit 0; }
      out=$(asterisk -rx "pjsip show registrations" 2>&1)
      if printf '%s\n' "$out" | grep -Eq 'montreal1\.voip\.ms.* Registered'; then
        st=up; msg="inscrit chez voip.ms"
      elif printf '%s\n' "$out" | grep -q 'montreal1\.voip\.ms'; then
        st=down; msg="pas inscrit chez voip.ms : $(printf '%s\n' "$out" | grep 'montreal1\.voip\.ms' | tr -s ' ' | head -n 1)"
      else
        st=down; msg="Asterisk ne répond pas : $(printf '%s' "$out" | head -n 1)"
      fi
      curl -fsS -m 20 -G "$(cat "$f")" --data-urlencode "status=$st" --data-urlencode "msg=$msg" >/dev/null \
        || echo "kuma push failed: $st $msg"
    '';
  };
  systemd.timers.asterisk-bob-kuma-push = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "minutely";
      AccuracySec = "5s";
    };
  };

  # The callback's door: sms-mcp's key, from the VLAN10 nodes only (pods
  # leave by their node's address), and its one command, as asterisk.
  users.groups.rappel = { };
  users.users.rappel = {
    isSystemUser = true;
    group = "rappel";
    home = "/var/empty";
    shell = pkgs.bashInteractive;
    openssh.authorizedKeys.keys = lib.optional (rappelCle != "")
      ''restrict,from="192.0.2.0/23",command="/run/wrappers/bin/sudo -n -u asterisk ${rappel}/bin/asterisk-bob-rappel" ${rappelCle}'';
  };
  security.sudo.extraRules = [{
    users = [ "rappel" ];
    runAs = "asterisk";
    commands = [{ command = "${rappel}/bin/asterisk-bob-rappel"; options = [ "NOPASSWD" ]; }];
  }];
  # Media: from voip.ms (symmetric RTP) and from Home Assistant on the LAN.
  # The jumphost is not reachable from the Internet except through what
  # pfSense forwards, so the range is open on the host side only.
  networking.firewall.allowedUDPPortRanges = [ { from = rtpStart; to = rtpEnd; } ];
}
