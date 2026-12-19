## The Wi-Fi watchdog (Ludo's ask, 2026-11-02). Written for aria, shared
## with nova since 2026-11-04 (moved out of hosts/aria).
##
## WHY. aria had no cable: when the Wi-Fi does not come back, nobody can reach
## it (no SSH, no logs in Loki) until someone power-cycles it. On 2026-11-02 at
## 18:12 UTC aria booted, the AP rejected its first association once
## (CTRL-EVENT-ASSOC-REJECT status_code=16), and wpa_supplicant never tried
## again: 50 minutes offline, until Ludo pulled the plug.
##
## WHAT. Every minute, a check reads whether a wireless interface is
## associated (`iw dev <if> link`), not whether pfSense answers: a pfSense or
## DNS outage must not make the speaker reboot in a loop.
##   - not associated for 3 minutes in a row: restart wpa_supplicant;
##   - still not associated after 10 minutes: reboot.
## The counter lives in /run (cleared at every boot), so a fresh boot always
## gets its full 10 minutes before the next reboot, and a long Wi-Fi outage
## (AP down) costs one reboot every ~10 minutes, not a tight loop.
{ pkgs, ... }:
let
  apresRelance = 3;
  apresRedemarrage = 10;
  veille = pkgs.writeShellScript "wifi-veille" ''
    set -u
    etat=/run/wifi-veille/minutes
    mkdir -p /run/wifi-veille
    lie=0
    for d in /sys/class/net/wl*; do
      [ -e "$d" ] || continue
      if ${pkgs.iw}/bin/iw dev "''${d##*/}" link | grep -q '^Connected to'; then
        lie=1
      fi
    done
    if [ "$lie" = 1 ]; then
      if [ -s "$etat" ]; then echo "Wi-Fi revenu après $(cat "$etat") min"; fi
      rm -f "$etat"
      exit 0
    fi
    n=$(( $(cat "$etat" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$etat"
    echo "Wi-Fi non associé depuis $n min"
    if [ "$n" -ge ${toString apresRedemarrage} ]; then
      echo "toujours pas de Wi-Fi après ${toString apresRedemarrage} min : redémarrage"
      systemctl reboot
    elif [ "$n" -eq ${toString apresRelance} ]; then
      echo "relance de wpa_supplicant"
      systemctl restart wpa_supplicant.service
    fi
  '';
in
{
  systemd.services.wifi-veille = {
    description = "aria : relance le Wi-Fi, puis redémarre, s'il ne revient pas";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = veille;
    };
  };
  systemd.timers.wifi-veille = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };
}
