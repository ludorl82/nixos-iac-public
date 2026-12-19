## aria-bob: the speaker talks to Bob through LiveKit (2026-11-01, Ludo's
## choices: the HAT's button first, "Ok Bob" later; Ludo's tools; signalling
## through livekit.lab.example). See ./aria_bob.py for the conversation itself,
## k3s-iac bob-livekit/ for the server and the agent.
##
## ON NOVA SINCE 2026-11-04. Written for aria (the Pi 4), moved with the HAT
## and the Jabra to nova (Pi 5). The service, the LiveKit room and the secret
## files keep the name "aria": the token is signed for room "aria" and the
## agent reads bob.lieu = aria, so renaming them means a new token and a
## k3s-iac change, for nothing the user hears. The GPIO lines (button 17,
## LEDs 10/11) and /dev/gpiochip0 are the same on the Pi 5 (RP1's chip is
## gpiochip0 on the vendor kernel, read on worker1).
##
## THE TOKEN. aria joins room "aria" with a LiveKit token signed by the
## server's key (Secret bob-livekit in k3s), never in git, root 600 on the speaker (nova):
##   /var/lib/secrets/aria-livekit.jwt
## It grants that room only, carries the attributes the agent reads
## (bob.lieu = aria, bob.appelant = ludo), asks for agent "bob" when the room
## is created and closes the room 1 s after the last one leaves, so the
## next press dispatches Bob afresh. It expires after a year: minted from
## the agent container (it has livekit-api and the key), piped to aria,
## never displayed; the command is in labo/history.md (2026-11-01).
## Moving to nova: copied from aria as is (same room, same attributes).
## Without the file the service does not start (ConditionPathExists).
{ pkgs, ... }:
let
  livekit = pkgs.callPackage ./livekit-rtc.nix { };
  pymicro-wakeword = pkgs.callPackage ./pymicro-wakeword.nix { };
  python = pkgs.python3.withPackages (ps: [ livekit pymicro-wakeword ps.libgpiod ps.numpy ps.sounddevice ]);
in
{
  # The button is a GPIO line: the chip goes to a group the service joins,
  # instead of running it as root.
  users.groups.gpio = { };
  services.udev.extraRules = ''
    SUBSYSTEM=="gpio", KERNEL=="gpiochip*", GROUP="gpio", MODE="0660"
    # L'anneau et les boutons du Jabra (GN Netcom, 0b0e) : sa téléphonie HID,
    # pour le service (groupe audio), pas pour tout le monde.
    SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0b0e", GROUP="audio", MODE="0660"
  '';

  # Sur aria (Pi 4), le Jabra grésillait, et `snd_usb_audio lowlatency=0`
  # (#314) n'y changeait rien : c'était le contrôleur USB du Pi 4. Sur le
  # Pi 5 (nova, 2026-11-04), le même extrait jouait propre sans ce réglage
  # (essai sur worker1, 2026-11-03) : il n'est pas repris.

  systemd.services.aria-bob = {
    description = "aria : le bouton de la ReSpeaker réveille Bob (LiveKit)";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" "sound.target" ];
    unitConfig.ConditionPathExists = "/var/lib/secrets/aria-livekit.jwt";
    environment = {
      PYTHONUNBUFFERED = "1";
      # « Ok Bob » (2026-11-02) : le modèle microWakeWord des Voice PE ; depuis
      # 2026-11-10, « ok_bob_neuf » (mots-eveil 20261104-1413), celui de la
      # salle à manger.
      ARIA_EVEIL_MODELE = "${./ok_bob_neuf}/ok_bob_neuf.json";
      # Le même seuil que ce Voice PE : cran 254 sur 255. ESPHome déclenche
      # quand la somme des N sorties (octets, 0-255) dépasse 254 × N ; le
      # score d'aria_bob est la moyenne de la fenêtre divisée par 256, donc
      # le seuil équivalent est 254/256. Le maximum possible est 255/256
      # (0,996) : on ne peut pas être plus strict avec la télé, d'où le même
      # seuil dans les deux cas.
      ARIA_EVEIL_SEUIL = "0.9921875";
      ARIA_EVEIL_SEUIL_TELE = "0.9921875";
    };
    serviceConfig = {
      ExecStart = "${python}/bin/python3 ${./aria_bob.py}";
      DynamicUser = true;
      SupplementaryGroups = [ "audio" "gpio" ];
      LoadCredential = [
        "jeton:/var/lib/secrets/aria-livekit.jwt"
        # Jeton HA de l'utilisateur « Ligne de Bob » (KeePass « Home
        # Assistant Ligne de Bob Token »), pour la télé du bureau (choix de
        # Ludo, 2026-11-01). Posé par le jumphost, root 600, jamais affiché :
        #   ssh worker2 'kp-get "Home Assistant Ligne de Bob Token"' \
        #     | ssh nova 'sudo install -m 0600 /dev/stdin /var/lib/secrets/aria-ha.token'
        # Absent : systemd ne démarre pas le service ; le reposer.
        "ha:/var/lib/secrets/aria-ha.token"
      ];
      # Le jeton du dépôt des réveils (k3s-iac mots-eveil, Secret
      # mots-eveil-depot), root 600, jamais affiché :
      #   /etc/credstore/aria-eveil-depot
      # FACULTATIF (ImportCredential) : absent, le service démarre et ne garde
      # aucun réveil.
      ImportCredential = [ "aria-eveil-depot" ];
      Restart = "always";
      RestartSec = 5;
    };
  };
}
