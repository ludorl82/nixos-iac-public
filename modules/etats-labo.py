#!/usr/bin/env python3
"""etats-labo : l'état des machines, des VM et des nœuds k3s, POUSSÉ à Home Assistant.

Avant (jusqu'au 2026-10-26), HA interrogeait : 31 entités command_line, chacune
son ssh vers le répartiteur power-ctl du jumphost, qui en ouvrait d'autres vers
les hôtes (jusqu'à quatre pour trouver où tourne une VM) et un vers aws pour
chaque mot de passe de BMC (kp-get). ~1 260 connexions par heure sur bob, et un
changement visible 30 s à 5 min plus tard.

Ici, le jumphost ÉCOUTE :
  - VM : une connexion qui reste ouverte par hôte de VM, `sudo virsh event
    --loop` ; chaque événement fait relire la liste des domaines de cet hôte ;
  - k3s : `kubectl get nodes --watch` (planifiable / prêt) ;
  - machines : le BMC des X11SRA-RF toutes les 30 s (mot de passe lu une fois),
    vega (pas de BMC) par une connexion TCP au port 22 sans s'y connecter,
    le NAS par ping ;
  - Plex (sur le NAS) : une connexion qui reste ouverte, `inotifywait` sur le
    dossier de son fichier PID ; un événement fait sonder le port 32400 de près,
    et une sonde aux 30 s rattrape un plantage (qui laisse le PID en place) ;
et pousse un instantané COMPLET au webhook de HA à chaque changement, plus un
battement chaque minute : HA rend les entités indisponibles si le battement
manque, au lieu de garder un état périmé.

Les actions (allumer, éteindre, déplacer, k3s) restent à power-ctl : ce
service ne fait que lire.
"""

import datetime
import http.client
import json
import os
import re
import shlex
import socket
import ssl
import subprocess
import sys
import threading
import time

HA_URL = os.environ["ETATS_HA_URL"]                  # https://automatron.family.example/api/webhook/<id>
HA_IP = os.environ.get("ETATS_HA_IP", "")             # l'adresse interne (le nom public mène à Cloudflare)
HA_CA = os.environ.get("ETATS_HA_CA", "")              # Origin CA de Cloudflare
VMHOSTS = os.environ.get("ETATS_VMHOSTS", "bob luna stella vega").split()
# « bob=192.0.2.5=X11SRA-RF IPMI (bob);… »  machine=bmc=entrée KeePass
BMC = {m: (ip, kp) for m, ip, kp in (e.split("=", 2) for e in os.environ.get("ETATS_BMC", "").split(";") if e)}
SSH_PORT = {m: h for m, h in (e.split("=", 1) for e in os.environ.get("ETATS_SSH", "").split(";") if e)}
PING = {m: h for m, h in (e.split("=", 1) for e in os.environ.get("ETATS_PING", "").split(";") if e)}
K3S = shlex.split(os.environ.get("ETATS_KUBECTL", "k3s kubectl"))
# Plex : cible SSH du NAS, adresse sondée (vide = pas de Plex) et dossier de son
# fichier PID sur le NAS.
PLEX_SSH = os.environ.get("ETATS_PLEX_SSH", "")
PLEX_HOTE = os.environ.get("ETATS_PLEX", "")
PLEX_DIR = os.environ.get("ETATS_PLEX_DIR",
                          "/share/CACHEDEV1_DATA/.qpkg/PlexMediaServer/Library/Plex Media Server")
PLEX_PORT = int(os.environ.get("ETATS_PLEX_PORT", "32400"))
BATTEMENT = int(os.environ.get("ETATS_BATTEMENT", "60"))
SEC = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=3"]

verrou = threading.Lock()
change = threading.Event()
etat = {
    "machines": {},          # bob/luna/stella/vega/nas/plex → on | off | inconnu
    "domaines": {h: None for h in VMHOSTS},   # hôte → {domaine: état} ; None = hôte injoignable
    "deplacements": {},      # vm → « src -> dst »
    "k3s": {},               # nœud → {"planifiable": bool, "pret": bool}
}


def journal(msg):
    print(msg, file=sys.stderr, flush=True)


def maj(chemin, valeur):
    """Pose etat[chemin…] = valeur ; signale un changement s'il y en a un."""
    with verrou:
        d = etat
        for k in chemin[:-1]:
            d = d.setdefault(k, {})
        if d.get(chemin[-1]) != valeur:
            d[chemin[-1]] = valeur
            change.set()


# --- VM ----------------------------------------------------------------------

def liste_domaines(hote):
    """{domaine: état} sur l'hôte, ou None s'il ne répond pas."""
    try:
        r = subprocess.run(["ssh", *SEC, hote, "sudo -n virsh -c qemu:///system -q list --all"],
                           capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return None
    if r.returncode != 0:
        return None
    doms = {}
    for ligne in r.stdout.splitlines():
        champs = re.split(r"\s{2,}", ligne.strip())
        if len(champs) >= 3:
            doms[champs[1]] = champs[2]
    return doms


def deplacement_depuis(hote):
    """Les VM qu'un vm-move déplace DEPUIS cet hôte : {vm: cible}."""
    # 'vm-move-*-*' : un déplacement est vm-move-<vm>-<…> ; vm-move-pool.service,
    # permanent sur chaque hôte, n'en est pas un (il faisait croire à un
    # déplacement sans fin de la VM « pool », relu toutes les 10 s).
    cmd = ("for u in $(systemctl list-units --plain --no-legend --state=active 'vm-move-*-*' | awk '{print $1}'); "
           "do v=${u#vm-move-}; v=${v%%-*}; echo \"$v $(cat /run/vm-move/$v 2>/dev/null || echo '?')\"; done")
    try:
        r = subprocess.run(["ssh", *SEC, hote, cmd], capture_output=True, text=True, timeout=30,
                           stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return {}
    return dict(l.split(" ", 1) for l in r.stdout.splitlines() if " " in l)


def verifie_deplacements():
    with verrou:
        connues = {d for doms in etat["domaines"].values() for d in (doms or {})}
    trouves = {}
    for h in VMHOSTS:
        for vm, cible in deplacement_depuis(h).items():
            if vm in connues:
                trouves[vm] = f"{h} -> {cible}"
    with verrou:
        if etat["deplacements"] != trouves:
            etat["deplacements"] = trouves
            change.set()
    return trouves


def suivi_deplacements():
    """Pendant un déplacement (2 à 10 min), relit toutes les 10 s ; sinon dort."""
    while True:
        reveil_deplacement.wait()
        reveil_deplacement.clear()
        while verifie_deplacements():
            time.sleep(10)


reveil_deplacement = threading.Event()


def ecoute_hote(hote):
    attente = 5
    while True:
        doms = liste_domaines(hote)
        maj(["domaines", hote], doms)
        if doms is None:
            time.sleep(attente)
            attente = min(attente * 2, 60)
            continue
        attente = 5
        p = subprocess.Popen(["ssh", *SEC, hote, "sudo -n virsh -c qemu:///system event --all --loop"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                             text=True, bufsize=1)
        journal(f"{hote} : écoute des événements libvirt")
        for ligne in p.stdout:
            if "event '" not in ligne:
                continue
            time.sleep(0.5)   # une rafale d'événements = une seule relecture
            doms = liste_domaines(hote)
            maj(["domaines", hote], doms)
            if "Migrated" in ligne or "migration" in ligne.lower():
                reveil_deplacement.set()
        p.wait()
        journal(f"{hote} : écoute coupée (code {p.returncode}), on se reconnecte")
        maj(["domaines", hote], None)
        time.sleep(attente)


# --- k3s ---------------------------------------------------------------------

def noeud(obj):
    conds = {c["type"]: c["status"] for c in obj.get("status", {}).get("conditions", [])}
    return {"planifiable": not obj.get("spec", {}).get("unschedulable", False), "pret": conds.get("Ready") == "True"}


def ecoute_k3s():
    while True:
        try:
            r = subprocess.run([*K3S, "get", "nodes", "-o", "json"], capture_output=True, text=True, timeout=30)
            items = json.loads(r.stdout)["items"]
            with verrou:
                nouveau = {o["metadata"]["name"]: noeud(o) for o in items}
                if etat["k3s"] != nouveau:
                    etat["k3s"] = nouveau
                    change.set()
        except Exception as e:  # noqa: BLE001
            journal(f"k3s : liste impossible ({e!r})")
            time.sleep(30)
            continue
        p = subprocess.Popen([*K3S, "get", "nodes", "--watch", "--output-watch-events", "-o", "json"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        lecteur, tampon = json.JSONDecoder(), ""
        for morceau in iter(lambda: p.stdout.readline(), ""):
            tampon += morceau
            while tampon.strip():
                try:
                    ev, fin = lecteur.raw_decode(tampon.lstrip())
                except ValueError:
                    break
                tampon = tampon.lstrip()[fin:]
                obj = ev.get("object", {})
                nom = obj.get("metadata", {}).get("name")
                if not nom:
                    continue
                if ev.get("type") == "DELETED":
                    with verrou:
                        if etat["k3s"].pop(nom, None) is not None:
                            change.set()
                else:
                    maj(["k3s", nom], noeud(obj))
        p.wait()
        journal(f"k3s : watch coupé (code {p.returncode}), on reprend")
        time.sleep(5)


# --- machines ----------------------------------------------------------------

mots_de_passe = {}


def bmc(machine, ip, kp):
    if machine not in mots_de_passe:
        r = subprocess.run(["kp-get", kp], capture_output=True, text=True, timeout=60)
        if r.returncode != 0:
            return "inconnu"
        mots_de_passe[machine] = r.stdout.strip()
    r = subprocess.run(["ipmitool", "-I", "lanplus", "-H", ip, "-U", "ADMIN", "-E", "chassis", "power", "status"],
                       capture_output=True, text=True, timeout=20, env={**os.environ, "IPMI_PASSWORD": mots_de_passe[machine]})
    if r.returncode != 0:
        mots_de_passe.pop(machine, None)   # mot de passe changé ? on le relira
        return "inconnu"
    return "on" if r.stdout.strip().endswith("on") else "off"


def port_ouvert(hote, port=22):
    try:
        with socket.create_connection((hote, port), timeout=4):
            return "on"
    except OSError:
        return "off"


def repond_au_ping(hote):
    return "on" if subprocess.run(["ping", "-c1", "-W2", hote], capture_output=True).returncode == 0 else "off"


def sonde_machines():
    while True:
        for m, (ip, kp) in BMC.items():
            try:
                maj(["machines", m], bmc(m, ip, kp))
            except Exception as e:  # noqa: BLE001
                journal(f"{m} : BMC ({e!r})")
                maj(["machines", m], "inconnu")
        for m, h in SSH_PORT.items():
            maj(["machines", m], port_ouvert(h))
        for m, h in PING.items():
            maj(["machines", m], repond_au_ping(h))
        time.sleep(30)


# --- Plex (sur le NAS) ---------------------------------------------------------

reveil_plex = threading.Event()


def etat_plex(hote, port):
    """on = le port répond ; off = refusé (NAS là, Plex arrêté) ; sinon inconnu."""
    try:
        with socket.create_connection((hote, port), timeout=4):
            return "on"
    except ConnectionRefusedError:
        return "off"
    except OSError:
        return "inconnu"


def sonde_plex(pres=2, loin=30, duree=120):
    """Aux 30 s ; aux 2 s pendant les 2 min qui suivent un événement, parce que
    le fichier PID paraît bien avant que Plex écoute."""
    fin = 0.0
    while True:
        maj(["machines", "plex"], etat_plex(PLEX_HOTE, PLEX_PORT))
        if reveil_plex.wait(pres if time.time() < fin else loin):
            reveil_plex.clear()
            fin = time.time() + duree


def commande_ecoute_plex(dossier):
    # Le canal SSH reste ouvert tant que l'entrée l'est : quand il tombe, le
    # `cat` finit et tue inotifywait, sinon chaque reconnexion en laisserait un
    # orphelin sur le NAS.
    return ("exec 3<&0; inotifywait -q -m -e create,delete,moved_to,moved_from --format %f "
            f"{shlex.quote(dossier)} & p=$!; (cat <&3 >/dev/null; kill $p) >/dev/null 2>&1 & wait $p")


def ecoute_plex():
    attente = 5
    while True:
        debut = time.time()
        p = subprocess.Popen(["ssh", *SEC, PLEX_SSH, commande_ecoute_plex(PLEX_DIR)],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             text=True, bufsize=1)
        journal("plex : écoute du fichier PID")
        reveil_plex.set()   # ce qui a changé pendant la coupure
        for ligne in p.stdout:
            if ligne.strip() == "plexmediaserver.pid":
                reveil_plex.set()
        p.stdin.close()
        p.wait()
        journal(f"plex : écoute coupée (code {p.returncode}), on se reconnecte")
        attente = 5 if time.time() - debut > 300 else min(attente * 2, 300)
        time.sleep(attente)


# --- l'instantané et l'envoi ---------------------------------------------------

def instantane():
    with verrou:
        doms = {h: (d if d is None else dict(d)) for h, d in etat["domaines"].items()}
        vms, ou = {}, {}
        for h in VMHOSTS:
            for nom, e in (doms[h] or {}).items():
                if nom not in vms or (e == "running" and vms[nom]["etat"] != "running"):
                    vms[nom] = {"etat": e, "hote": h}
        for nom, v in vms.items():
            ou[nom] = etat["deplacements"].get(nom) or (v["hote"] if v["etat"] == "running" else v["hote"])
        return {
            "horodatage": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
            "machines": dict(etat["machines"]),
            "vm": vms,
            "ou": ou,
            "hotes_vm": {h: doms[h] is not None for h in VMHOSTS},
            "k3s": {n: dict(v) for n, v in etat["k3s"].items()},
        }


def envoie(corps):
    hote = HA_URL.split("//", 1)[1].split("/", 1)[0]
    chemin = "/" + HA_URL.split("//", 1)[1].split("/", 1)[1]
    ctx = ssl.create_default_context(cafile=HA_CA or None)
    c = http.client.HTTPSConnection(hote, timeout=15, context=ctx)
    c.sock = ctx.wrap_socket(socket.create_connection((HA_IP or hote, 443), 15), server_hostname=hote)
    c.request("POST", chemin, json.dumps(corps).encode(), {"Content-Type": "application/json"})
    r = c.getresponse()
    r.read()
    if r.status >= 300:
        raise RuntimeError(f"HTTP {r.status}")


def pousse():
    dernier = 0.0
    while True:
        change.wait(timeout=max(1, BATTEMENT - (time.time() - dernier)))
        time.sleep(0.5)   # regrouper une rafale
        change.clear()
        corps = instantane()
        try:
            envoie(corps)
            dernier = time.time()
        except Exception as e:  # noqa: BLE001
            journal(f"envoi à HA : {e!r}")
            time.sleep(10)
            change.set()


def main():
    if "--essai" in sys.argv:   # lit une fois et imprime, sans rien envoyer
        global envoie
        envoie = lambda corps: print(json.dumps(corps, ensure_ascii=False, indent=1), flush=True)  # noqa: E731
    fils = [threading.Thread(target=ecoute_hote, args=(h,), daemon=True) for h in VMHOSTS]
    fils += [threading.Thread(target=f, daemon=True) for f in (ecoute_k3s, sonde_machines, suivi_deplacements)]
    if PLEX_HOTE:
        fils.append(threading.Thread(target=sonde_plex, daemon=True))
        if PLEX_SSH:
            fils.append(threading.Thread(target=ecoute_plex, daemon=True))
    for f in fils:
        f.start()
    reveil_deplacement.set()   # un déplacement peut déjà tourner au démarrage
    pousse()


if __name__ == "__main__":
    main()
