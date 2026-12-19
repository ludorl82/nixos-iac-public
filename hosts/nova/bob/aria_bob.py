"""aria-bob : le haut-parleur aria parle à Bob, par LiveKit.

Un appui sur le bouton de la ReSpeaker (GPIO 17) ouvre une conversation :
aria rejoint sa salle (« aria ») sur wss://livekit.lab.example avec son jeton,
et le serveur y appelle l'agent « bob » (k3s-iac bob-livekit). Le son passe
en ALSA direct (sounddevice), de l'une de deux façons, choisie à chaque
conversation :
  - une conférencière USB est branchée (un Jabra Speak2, ARIA_CONFERENCIERE,
    choix de Ludo du 2026-11-02) : elle fait micro ET haut-parleur, et
    annule l'écho elle-même, avec ses micros éloignés de son haut-parleur
    et réglés pour lui. Le son passe tel quel, sans traitement logiciel :
    deux annuleurs l'un derrière l'autre se nuisent. La HAT garde le
    bouton et les DEL ;
  - sinon : le micro est la ReSpeaker, le haut-parleur la petite carte USB,
    et le son du micro passe par le module de traitement de WebRTC
    (AudioProcessingModule : annulation d'écho AEC3, débruitage,
    passe-haut), qui reçoit aussi chaque bloc joué au haut-parleur : sans
    ça, Bob s'entendrait dans les micros et se couperait lui-même. Ici le
    haut-parleur est collé aux micros : son écho dépasse la voix de Ludo
    d'environ 10 dB, et l'annuleur efface Ludo quand il parle par-dessus
    Bob. C'est pour ça que la conférencière est venue.

Pourquoi pas PlatformAudio (l'audio « tout fait » du SDK, mesuré le
2026-11-01) : le module audio de WebRTC livré par LiveKit ne connaît que
PulseAudio sous Linux (il cherche libpulse.so.0, n'essaie pas ALSA), et un
serveur son sur un Pi de 2 Go pour un seul client, c'est de trop.

« OK BOB » (demande de Ludo du 2026-11-02). Entre deux conversations, aria
écoute le micro de la conférencière (jamais celui de la ReSpeaker) avec
microWakeWord, le moteur des Voice PE, et le modèle « Ok Bob » entraîné pour
eux en juillet (voix fr-CA de Google Cloud TTS). L'entendre fait comme un
appui sur le bouton. Le micro de la conférencière annule l'écho de son
haut-parleur, et aria n'écoute plus le mot d'éveil pendant une conversation :
Bob ne peut pas se réveiller lui-même. Sans conférencière, seul le bouton
réveille Bob. Contre la télé du bureau (D1MAX), le seuil monte quand elle
joue (ARIA_EVEIL_SEUIL_TELE, état lu dans HA toutes les 20 s), et chaque
« presque » (une probabilité au-dessus de EVEIL_TRACE) est journalisé avec
son score, sans son : de quoi régler les seuils sur pièces dans Loki.

UN TOUR, OU « DISCUTONS » (demande de Ludo du 2026-11-03). « Ok Bob » fait
comme Assist de Home Assistant : une question, une réponse, puis retour en
veille. Bob ne dit plus « Oui, c'est Bob » : un bip (et les DEL bleues) dit
qu'il écoute. Si sa réponse est une question (« je l'envoie ? »), il écoute
encore une fois. « Ok Bob, discutons » ouvre une discussion, comme le bouton,
qui se ferme comme elle (« au revoir », appui long, filets). C'est l'agent
(k3s-iac bob-livekit) qui reconnaît « discutons » dans la transcription et
qui ferme la salle après le tour ; aria lui dit seulement d'où vient le
réveil (RPC « mode » : « tour » ou « discussion »). Pour qu'on puisse dire
« ok bob, quelle heure est-il » d'une traite, le micro de l'éveil reste
ouvert pendant qu'aria rejoint la salle (~0,6 s), et ce qu'il entend est
envoyé à Bob dès qu'il écoute la piste d'aria (~1,5 s après « Ok Bob »),
en sautant les silences pour rattraper le temps réel.

Pendant la conversation, le bouton :
  - appui court (moins de APPUI_LONG_S) : Bob se tait sur-le-champ (appel
    RPC « interrompre » à l'agent, et ce qui restait à jouer est jeté).
    Depuis le 2026-11-02 (Jabra, k3s-iac#215), la voix le coupe aussi
    (0,8 s et 3 mots) ;
  - double appui (deux appuis courts en moins de DOUBLE_S), SANS Jabra : sourdine du
    micro, ou retour du micro (demande de Ludo du 2026-11-01, pour la
    télé). En sourdine, aria envoie du silence à la place du micro, et les
    DEL restent violet fixe ; la sourdine tombe à la fin de la conversation.
    Avec le Jabra, il ne fait rien : la sourdine est à son bouton (2026-11-03).
    Pour reconnaître un double appui, l'appui court attend DOUBLE_S avant
    d'agir ;
  - appui long : fin de la conversation (les DEL s'éteignent dès que
    l'appui devient long).

La conversation finit quand :
  - Bob raccroche (il ferme la salle : « au revoir », « merci, c'est tout ») ;
  - on garde le bouton enfoncé (appui long) ;
  - (si ARIA_SILENCE_S est donné) Bob écoute depuis ce nombre de secondes
    sans que personne lui parle. Désactivé depuis le 2026-11-01, à la
    demande de Ludo : les DEL montrent qu'aria est en conversation ;
  - elle dure plus de MAX_S secondes (filet).

La télé du bureau (D1MAX) se tait pendant la conversation : aria appelle
des scripts de Home Assistant (ha-iac packages/aria.yaml) au début, à la fin
et quand le micro passe en sourdine ou revient (la télé reprend le son tant
que le micro d'aria est coupé). Jeton : celui de l'utilisateur HA « Ligne de
Bob » (choix de Ludo, 2026-11-01), passé par systemd comme celui de LiveKit.
HA injoignable : la conversation continue, la télé n'est pas touchée.

Les 3 DEL de la ReSpeaker (APA102) disent où en est la conversation :
éteintes au repos, bleu qui respire pendant la connexion, bleu quand Bob
écoute, violet qui respire quand il réfléchit, vert quand il parle, rouge
5 s en cas d'erreur, rouge pendant que la connexion est perdue, et violet
fixe quand le micro est en sourdine, et rouge qui respire, en veille, quand
le micro de la conférencière ne rend que des zéros (MUET_S).
Elles sont branchées sur les broches SPI0 (MOSI GPIO 10, horloge GPIO 11),
mais le SPI n'est pas activé dans l'arbre de périphériques du noyau mainline,
et spidev exige d'y emprunter un « compatible » qui n'est pas le sien. Les
deux broches sont donc pilotées en GPIO, bit par bit : une trame des 3 DEL
prend 2,7 ms (mesuré sur aria le 2026-11-01), sans redémarrage ni changement
d'arbre de périphériques.

L'ANNEAU DU JABRA (demande de Ludo du 2026-11-02). La conférencière parle la
téléphonie HID d'un poste de bureau : aria lui écrit l'état « en ligne »
(rapport 2 de /dev/hidraw, la règle udev de ./default.nix le donne au groupe
audio), et le Jabra allume son anneau pendant toute la conversation (que Bob
écoute ou parle), éteint au repos. Les DEL de la ReSpeaker gardent l'éveil,
la réflexion, la sourdine et les erreurs. aria n'écrit PAS l'état
« sourdine » au Jabra (2026-11-02) : il coupait son micro dans l'appareil,
et le micro restait coupé après la conversation (« Ok Bob » sourd, −90 dBFS
au micro) ; la sourdine d'aria est du silence envoyé à Bob, rien de plus. Les boutons du Jabra font comme celui
de la ReSpeaker : décrocher/raccrocher ouvre la conversation, ou la ferme.
Sa sourdine, elle, coupe son micro DANS l'appareil, et aria ne peut ni la
mettre ni l'enlever (essai du 2026-11-03, télé allumée : l'état « sourdine »
écrit en HID ne change rien au micro). aria tient donc le compte des appuis
sur son bouton (Jabra.coupe), recalé en veille sur le son (zéros purs : coupé ;
du son : ouvert ; en conversation, coupé, il ne rend PAS des zéros purs,
essai de Ludo du 2026-11-03) : DEL violettes et télé rendue, comme pour
la sourdine d'aria sans Jabra ; avec lui, le double appui ne fait plus
rien (une seule sourdine, choix de Ludo du 2026-11-03) ; une conversation finie Jabra coupé laisse les DEL rouges qui
respirent (« Ok Bob » serait sourd). Le Jabra
renvoie parfois l'état de crochet qu'on vient de lui écrire : seul un état
qui contredit celui d'aria compte comme un appui.

Le jeton est un secret (jamais dans git) : systemd le passe par
LoadCredential (./default.nix). Il est signé par le serveur, limité à la
salle « aria », et porte les attributs que l'agent lit (bob.lieu = aria,
bob.appelant = ludo) : aria ne peut pas les changer.
"""

import asyncio
import collections
import json
import queue
import struct
import logging
import math
import os
import sys
import threading
import time
import urllib.parse
import urllib.request
from datetime import timedelta

import gpiod
import numpy as np
import sounddevice as sd
from gpiod.line import Bias, Direction, Edge, Value
from livekit import rtc

log = logging.getLogger("aria-bob")

URL = os.environ.get("ARIA_LIVEKIT_URL", "wss://livekit.lab.example")
PUCE = os.environ.get("ARIA_GPIOCHIP", "/dev/gpiochip0")
BOUTON = int(os.environ.get("ARIA_BOUTON", "17"))
APPUI_LONG_S = float(os.environ.get("ARIA_APPUI_LONG_S", "1.0"))
DOUBLE_S = float(os.environ.get("ARIA_DOUBLE_S", "0.35"))
# Morceaux du nom des cartes, tels que sounddevice (PortAudio) les liste.
# La conférencière d'abord (vide : jamais) ; sans elle, la HAT et la carte USB.
CONFERENCIERE = os.environ.get("ARIA_CONFERENCIERE", "Jabra")
MICRO = os.environ.get("ARIA_MICRO", "seeed2micvoicec")
HAUT_PARLEUR = os.environ.get("ARIA_HAUT_PARLEUR", "USB2.0 Device")
# Le premier que les deux cartes acceptent. Tous sont des taux de l'APM ;
# LiveKit rééchantillonne lui-même vers et depuis Opus (48 kHz).
TAUX_POSSIBLES = (48000, 32000, 16000)
# La voix de Bob arrive par blocs de 10 ms, pas toujours à l'heure : aria
# en garde RESERVE_S d'avance avant de jouer, et la refait chaque fois
# qu'elle se vide (sans réserve, chaque bloc en retard devenait un trou de
# silence, et le Jabra grichait : plainte de Ludo du 2026-11-02). Au-delà
# de RETARD_MAX_S, la voix prend du retard : on jette le plus vieux.
RESERVE_S = float(os.environ.get("ARIA_RESERVE_S", "0.08"))
RETARD_MAX_S = 0.3
# Avec la conférencière (pas d'APM), le haut-parleur prend le plus haut taux
# qu'il accepte (le micro du Jabra ne fait que 16 kHz, son haut-parleur
# 48 kHz) et des blocs de 20 ms. L'APM, elle, veut des blocs de 10 ms au
# même taux que le micro.
TAUX_SORTIE_CONF = (48000, 32000, 16000)
SILENCE_S = float(os.environ.get("ARIA_SILENCE_S", "0"))  # 0 : jamais
ATTENTE_BOB_S = float(os.environ.get("ARIA_ATTENTE_BOB_S", "15"))
MAX_S = float(os.environ.get("ARIA_MAX_S", "900"))
ETAT_AGENT = "lk.agent.state"
# Après « Ok Bob » : le micro gardé en attendant que Bob écoute (blocs de
# 10 ms, 5 s au plus), les silences qu'on garde en rattrapant, et le bip.
RETARD_SUITE_MAX = 500
SILENCE_GARDE_BLOCS = 15
BIP_S = 0.12
BIP_HZ = 880.0
BIP_VOLUME = float(os.environ.get("ARIA_BIP_VOLUME", "0.2"))
DEL_DONNEES = int(os.environ.get("ARIA_DEL_DONNEES", "10"))  # MOSI
DEL_HORLOGE = int(os.environ.get("ARIA_DEL_HORLOGE", "11"))  # SCLK
# Luminosité globale des APA102, de 0 à 31 : 4 se voit dans une pièce
# éclairée sans éblouir le soir.
DEL_LUMINOSITE = int(os.environ.get("ARIA_DEL_LUMINOSITE", "4"))
ERREUR_S = 5.0
# Le Jabra (vendeur USB de GN Netcom) : son /dev/hidraw, trouvé par sysfs.
JABRA_VENDEUR = os.environ.get("ARIA_JABRA_VENDEUR", "00000B0E")
# Rapport 2 (page Téléphonie) : en entrée, bit 0 crochet, bit 2 sourdine ;
# en sortie (DEL), bit 0 en ligne (bit 1, sourdine : jamais écrit, voir plus haut).
JABRA_RAPPORT = 2
JABRA_CROCHET = 0x01
JABRA_SOURDINE_BOUTON = 0x04
JABRA_EN_LIGNE = 0x01
# « Ok Bob » : le modèle (ARIA_EVEIL_MODELE, posé par ./default.nix ; absent :
# le bouton seul), le seuil, et le seuil quand la télé du bureau joue.
# 0,90 à l'entraînement ; la Voice PE de la salle à manger a dû descendre à
# 0,80 pour la vraie voix de Ludo (juillet), l'ancien satellite monter à 0,99
# parce qu'il se déclenchait d'une autre pièce. Les voix de synthèse fr-CA
# donnent 0,996 (essai du 2026-11-02, biaisé : ce sont celles de
# l'entraînement). On part de 0,90, et les « presque » dans Loki diront où
# aller.
EVEIL_MODELE = os.environ.get("ARIA_EVEIL_MODELE", "")
EVEIL_SEUIL = float(os.environ.get("ARIA_EVEIL_SEUIL", "0.90"))
EVEIL_SEUIL_TELE = float(os.environ.get("ARIA_EVEIL_SEUIL_TELE", "0.97"))
EVEIL_TELE = os.environ.get("ARIA_EVEIL_TELE", "media_player.televiseur_bureau")
EVEIL_TRACE = 0.5  # « presque » journalisé au-dessus de ce score
# Les réveils gardés pour l'entraînement (accord de Ludo, 2026-11-04) : les
# AVANT_S secondes d'avant chaque réveil, et au plus APRES_S secondes d'après
# (accord de Ludo, 2026-11-07), envoyées au NAS par la page des mots d'éveil
# (k3s-iac mots-eveil, POST /depot/reveil) ; rien n'est écrit sur aria. Le
# modèle déclenche avant la fin du mot : sans l'après, l'extrait coupe « Bob »
# et un autre modèle (le verdict de la page) n'y entend rien. APRES_S reste
# court : la demande à Bob n'est pas gardée. Ludo les trie dans la page (faux
# réveil → négatif) ; pas triés en 14 jours : effacés. Sans le jeton
# (credential « aria-eveil-depot »), rien n'est envoyé.
DEPOT_URL = os.environ.get("ARIA_DEPOT_URL", "https://eveil-depot.lab.example/depot/reveil")
AVANT_S = 2.5
APRES_S = 0.5
EVEIL_VERSION = os.environ.get("ARIA_EVEIL_VERSION", "juillet 2026")  # dit au NAS avec chaque réveil
EVEIL_REPOS_S = 1.5  # sourd juste après une conversation
# Le micro de la conférencière qui ne rend que des zéros (ou plus rien du
# tout) pendant MUET_S : le Jabra s'est coupé lui-même (2026-11-03, après
# des appuis sur sa sourdine : voyant éteint, « Ok Bob » sourd sans indice ;
# seuls ses boutons l'ont débloqué). Un vrai micro n'est jamais à zéro pile.
MUET_S = float(os.environ.get("ARIA_MUET_S", "3"))
# Couleur et respiration (ou non) de chaque état.
ETATS_DEL = {
    "repos": ((0, 0, 0), False),
    "connexion": ((0, 0, 255), True),
    "ecoute": ((0, 0, 255), False),
    "reflexion": ((150, 0, 255), True),
    "parole": ((0, 255, 0), False),
    "erreur": ((255, 0, 0), False),
    "sourdine": ((150, 0, 255), False),
    # Le micro de la conférencière est muet : rouge qui respire, en veille.
    "micro_muet": ((255, 0, 0), True),
}
# L'état de l'agent (lk.agent.state) vers celui des DEL.
DEL_AGENT = {
    "initializing": "connexion",
    "listening": "ecoute",
    "thinking": "reflexion",
    "speaking": "parole",
}
# D'où vient le réveil, dit à l'agent (RPC « mode », k3s-iac bob-livekit) :
# « Ok Bob » demande un tour, le bouton une discussion.
MODE_TOUR = "tour"
MODE_DISCUSSION = "discussion"
# Les fins de salle qui ne sont pas des erreurs : on a rappuyé, Bob a
# raccroché (il ferme la salle).
FINS_NORMALES = {"CLIENT_INITIATED", "ROOM_DELETED", "ROOM_CLOSED", "PARTICIPANT_REMOVED"}


HA_URL = os.environ.get("ARIA_HA_URL", "https://automatron.family.example")


def lire_jeton_ha() -> str | None:
    dossier = os.environ.get("CREDENTIALS_DIRECTORY")
    chemin = os.path.join(dossier, "ha") if dossier else os.environ.get("ARIA_HA_FICHIER")
    try:
        with open(chemin, encoding="ascii") as f:
            return f.read().strip() or None
    except (OSError, TypeError):
        log.warning("pas de jeton Home Assistant : la télé ne sera pas touchée")
        return None


JETON_HA: str | None = None


def lire_jeton_depot() -> str | None:
    dossier = os.environ.get("CREDENTIALS_DIRECTORY")
    chemin = os.path.join(dossier, "aria-eveil-depot") if dossier else os.environ.get("ARIA_DEPOT_FICHIER")
    try:
        with open(chemin, encoding="ascii") as f:
            return f.read().strip() or None
    except (OSError, TypeError):
        log.info("pas de jeton de dépôt : les réveils ne sont pas gardés")
        return None


def wav16(son: np.ndarray) -> bytes:
    """WAV PCM 16 bits mono à 16 kHz."""
    data = son.astype("<i2").tobytes()
    return (b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt "
            + struct.pack("<IHHIIHH", 16, 1, 1, 16000, 32000, 2, 16) + b"data" + struct.pack("<I", len(data)) + data)


def deposer_reveil(son: np.ndarray, jeton: str, score: float, seuil: float, tele: bool, modele: str,
                   apres: int = 0) -> None:
    """Envoie un réveil au NAS ; une panne est journalisée et l'extrait oublié."""
    q = urllib.parse.urlencode({"appareil": "aria", "mot": "ok_bob", "score": f"{score:.3f}",
                                "seuil": f"{seuil:.2f}", "tele": "allumee" if tele else "eteinte", "modele": modele})
    req = urllib.request.Request(
        f"{DEPOT_URL}?{q}", data=wav16(son), method="POST",
        headers={"Authorization": f"Bearer {jeton}", "Content-Type": "audio/wav", "User-Agent": "aria-bob"},
    )
    try:
        with urllib.request.urlopen(req, timeout=10):
            pass
        log.info("réveil gardé pour l'entraînement (%.1f s avant, %.2f s après)",
                 (len(son) - apres) / 16000, apres / 16000)
    except Exception as e:
        log.warning("réveil pas gardé : %s", e)


def _script_ha(nom: str) -> None:
    req = urllib.request.Request(
        f"{HA_URL}/api/services/script/{nom}",
        data=b"{}",
        method="POST",
        headers={
            "Authorization": f"Bearer {JETON_HA}",
            "Content-Type": "application/json",
            # Sans User-Agent, Python-urllib reçoit un 403 (mesuré le 2026-11-01).
            "User-Agent": "aria-bob",
        },
    )
    with urllib.request.urlopen(req, timeout=5):
        pass


def etat_ha(entite: str) -> dict | None:
    """L'état d'une entité de HA (lecture seule) ; None si HA ne répond pas."""
    if not JETON_HA:
        return None
    req = urllib.request.Request(
        f"{HA_URL}/api/states/{entite}",
        headers={"Authorization": f"Bearer {JETON_HA}", "User-Agent": "aria-bob"},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as rep:
            return json.load(rep)
    except Exception:
        return None


def prevenir_reveil() -> None:
    """Dit « Ok Bob entendu » à HA (script.aria_reveil, ha-iac packages/un_seul_reveil.yaml),
    tout de suite, depuis le fil de l'éveil : si le Voice PE de la salle à manger
    s'est réveillé sur le même « Ok Bob », HA le fait taire et nova répond seule
    (choix de Ludo, 2026-11-07). Une panne n'arrête rien."""
    if not JETON_HA:
        return
    try:
        _script_ha("aria_reveil")
    except Exception as e:
        log.warning("Home Assistant : aria_reveil a échoué (%s)", e)


async def script_ha(nom: str) -> None:
    """Lance un script de HA (packages/aria.yaml) ; une panne n'arrête rien."""
    if not JETON_HA:
        return
    try:
        await asyncio.to_thread(_script_ha, nom)
        log.info("Home Assistant : %s", nom)
    except Exception as e:
        log.warning("Home Assistant : %s a échoué (%s)", nom, e)


def rms(trame: rtc.AudioFrame) -> float:
    x = np.frombuffer(trame.data, dtype=np.int16).astype(np.float32)
    return float(np.sqrt(np.mean(x * x))) if len(x) else 0.0


def lire_jeton() -> str:
    dossier = os.environ.get("CREDENTIALS_DIRECTORY")
    chemin = os.path.join(dossier, "jeton") if dossier else os.environ["ARIA_JETON_FICHIER"]
    with open(chemin, encoding="ascii") as f:
        return f.read().strip()


def relire_cartes() -> None:
    """PortAudio fige la liste des cartes à son ouverture : sans ça, une
    conférencière branchée après le démarrage du service resterait
    invisible jusqu'au prochain redémarrage. Appelé entre deux
    conversations, quand aucun flux n'est ouvert."""
    sd._terminate()
    sd._initialize()


def trouver(morceau: str, sens: str) -> tuple[int, int] | None:
    """(index sounddevice, canaux) de la carte dont le nom contient morceau."""
    if not morceau:
        return None
    cle = "max_input_channels" if sens == "entrée" else "max_output_channels"
    for i, d in enumerate(sd.query_devices()):
        if morceau.lower() in d["name"].lower() and d[cle] > 0:
            log.info("%s : %s", sens, d["name"])
            return i, min(d[cle], 2)
    return None


def choisir(morceau: str, sens: str) -> tuple[int, int]:
    trouve = trouver(morceau, sens)
    if trouve is None:
        noms = ", ".join(d["name"] for d in sd.query_devices())
        raise SystemExit(f"carte d'{sens} introuvable (« {morceau} ») parmi : {noms}")
    return trouve


def taux_commun(e: int, ce: int, s: int, cs: int) -> int:
    for taux in TAUX_POSSIBLES:
        try:
            sd.check_input_settings(device=e, channels=ce, dtype="int16", samplerate=taux)
            sd.check_output_settings(device=s, channels=cs, dtype="int16", samplerate=taux)
            return taux
        except Exception:
            continue
    raise SystemExit(f"aucun taux commun au micro et au haut-parleur parmi {TAUX_POSSIBLES}")


class Audio:
    """Micro et haut-parleur pendant une conversation, autour de l'APM."""

    def __init__(self, loop: asyncio.AbstractEventLoop, relire: bool = True) -> None:
        self._loop = loop
        self._a_jouer: collections.deque = collections.deque()
        self._dispo = 0  # échantillons en attente dans _a_jouer
        self._amorce = True  # on refait la réserve avant de jouer
        self.trous = 0
        self.jetes_ms = 0.0
        self.pertes_alsa = 0
        self._verrou = threading.Lock()
        self._micro: asyncio.Queue = asyncio.Queue(maxsize=50)
        self.sourdine = False
        # Ce qui suit « Ok Bob » (voir prendre_suite) : gardé jusqu'à ce que
        # Bob écoute la piste d'aria (abonne_bob), puis envoyé en rattrapant.
        self._retard: collections.deque = collections.deque()
        self._rattrape = False
        self._bob_ecoute = asyncio.Event()
        self.rattrape_ms = 0.0
        # Après « Ok Bob », PortAudio vient d'être relu par l'éveil, et le
        # relire fermerait son micro sous lui : relire=False.
        if relire:
            relire_cartes()
        conf_e = trouver(CONFERENCIERE, "entrée")
        conf_s = trouver(CONFERENCIERE, "sortie")
        if conf_e and conf_s:
            (e, self._canaux_e), (s, self._canaux_s) = conf_e, conf_s
            # Elle annule l'écho elle-même : pas d'APM.
            self._apm = None
            log.info("conférencière : son tel quel, l'écho est annulé par elle")
        else:
            e, self._canaux_e = choisir(MICRO, "entrée")
            s, self._canaux_s = choisir(HAUT_PARLEUR, "sortie")
            self._apm = rtc.AudioProcessingModule(
                echo_cancellation=True,
                noise_suppression=True,
                high_pass_filter=True,
                # Pas d'AGC (2026-11-01) : dans une pièce calme, il remontait
                # le fond d'environ 10 dB, la télé avec ; Bob la prenait pour
                # quelqu'un qui parle sans arrêt. Le niveau du micro est réglé
                # une fois pour toutes (mixeur de la ReSpeaker).
                auto_gain_control=False,
            )
        self.taux = taux_commun(e, self._canaux_e, s, self._canaux_s)
        bloc = self.taux // 100  # 10 ms : le pas de l'AudioProcessingModule
        self.taux_sortie, bloc_sortie = self.taux, bloc
        if self._apm is None:
            for taux in TAUX_SORTIE_CONF:
                try:
                    sd.check_output_settings(device=s, channels=self._canaux_s,
                                             dtype="int16", samplerate=taux)
                except Exception:
                    continue
                self.taux_sortie = taux
                break
            bloc_sortie = self.taux_sortie // 50  # 20 ms
        self._reserve = int(RESERVE_S * self.taux_sortie)
        self._max = int(RETARD_MAX_S * self.taux_sortie)
        self.source = rtc.AudioSource(self.taux, 1)
        self._entree = sd.InputStream(
            device=e, samplerate=self.taux, channels=self._canaux_e, dtype="int16",
            blocksize=bloc, callback=self._capte,
        )
        self._sortie = sd.OutputStream(
            device=s, samplerate=self.taux_sortie, channels=self._canaux_s, dtype="int16",
            blocksize=bloc_sortie, callback=self._joue,
        )

    @property
    def conference(self) -> bool:
        """La conférencière fait micro et haut-parleur (pas d'APM)."""
        return self._apm is None

    def demarrer(self) -> None:
        self._sortie.start()
        self._entree.start()
        # L'écho revient au micro après la latence de sortie plus celle
        # d'entrée ; l'AEC3 l'affine lui-même, ceci n'est que son point de
        # départ.
        if self._apm is None:
            log.info("audio ouvert : micro à %d Hz, haut-parleur à %d Hz, réserve %.0f ms",
                     self.taux, self.taux_sortie, RESERVE_S * 1000)
            return
        delai = int((self._sortie.latency + self._entree.latency) * 1000)
        self._apm.set_stream_delay_ms(delai)
        log.info("audio ouvert à %d Hz, délai d'écho estimé %d ms", self.taux, delai)

    def arreter(self) -> None:
        for flux in (self._entree, self._sortie):
            try:
                flux.stop()
                flux.close()
            except Exception:
                log.exception("fermeture audio")

    def vider(self) -> None:
        """Jette ce qui restait à jouer (Bob interrompu au bouton)."""
        with self._verrou:
            self._a_jouer.clear()
            self._dispo = 0
            self._amorce = True

    def jouer(self, donnees: np.ndarray) -> None:
        """Un bloc de 10 ms de Bob (int16 mono), du fil asyncio."""
        with self._verrou:
            self._a_jouer.append(donnees)
            self._dispo += len(donnees)
            while self._dispo > self._max:
                vieux = self._a_jouer.popleft()
                self._dispo -= len(vieux)
                self.jetes_ms += len(vieux) * 1000 / self.taux_sortie

    def _prendre(self, n: int) -> np.ndarray:
        """n échantillons de la réserve, ou du silence pendant qu'elle se
        refait. Sous le verrou."""
        if self._amorce:
            if self._dispo < self._reserve:
                return np.zeros(n, dtype=np.int16)
            self._amorce = False
        if self._dispo < n:
            # La réserve est vide au milieu de la voix : un trou.
            self.trous += 1
            self._amorce = True
        morceaux, reste = [], n
        while reste and self._a_jouer:
            tete = self._a_jouer[0]
            if len(tete) <= reste:
                morceaux.append(self._a_jouer.popleft())
                reste -= len(tete)
            else:
                morceaux.append(tete[:reste])
                self._a_jouer[0] = tete[reste:]
                reste = 0
        self._dispo -= n - reste
        if reste:
            morceaux.append(np.zeros(reste, dtype=np.int16))
        return np.concatenate(morceaux)

    def bilan(self) -> None:
        log.info("lecture : %d trous, %.0f ms jetés, %d pertes ALSA",
                 self.trous, self.jetes_ms, self.pertes_alsa)

    def _joue(self, sortie, n, temps, statut) -> None:
        if statut.output_underflow:
            self.pertes_alsa += 1
        with self._verrou:
            bloc = self._prendre(n)
        sortie[:] = bloc.reshape(-1, 1)
        # Ce qui part au haut-parleur est la référence de l'annulation d'écho.
        if self._apm is not None:
            self._apm.process_reverse_stream(rtc.AudioFrame(bloc.tobytes(), self.taux, 1, n))

    def _capte(self, entree, n, temps, statut) -> None:
        mono = entree.mean(axis=1).astype(np.int16) if entree.shape[1] > 1 else entree[:, 0].copy()
        trame = rtc.AudioFrame(mono.tobytes(), self.taux, 1, n)
        if self._apm is not None:
            self._apm.process_stream(trame)
        if self.sourdine:
            # Le micro passe toujours par l'APM (l'annuleur garde le fil),
            # mais c'est du silence qui part.
            trame = rtc.AudioFrame(bytes(n * 2), self.taux, 1, n)
        self._loop.call_soon_threadsafe(self._pousser, trame)

    def _pousser(self, trame: rtc.AudioFrame) -> None:
        if self._rattrape:
            self._retard.append(trame)
            while len(self._retard) > RETARD_SUITE_MAX:
                self._retard.popleft()
            return
        if self._micro.full():
            self._micro.get_nowait()
        self._micro.put_nowait(trame)

    def prendre_suite(self, taux: int, blocs: list[np.ndarray]) -> None:
        """Ce que le micro de la conférencière a entendu depuis « Ok Bob »,
        pendant qu'aria rejoignait la salle (« ok bob, quelle heure est-il »
        d'une traite). Gardé, avec le micro qui suit, jusqu'à ce que Bob
        écoute la piste d'aria : avant, LiveKit le jetterait."""
        if not blocs:
            return
        if taux != self.taux:
            log.info("suite de « Ok Bob » à %d Hz, micro à %d Hz : jetée", taux, self.taux)
            return
        for b in blocs:
            self._retard.append(rtc.AudioFrame(b.tobytes(), taux, 1, len(b)))
        self._rattrape = True
        log.info("suite de « Ok Bob » : %.0f ms gardées", sum(len(b) for b in blocs) * 1000 / taux)

    def abonne_bob(self) -> None:
        self._bob_ecoute.set()

    async def envoyer(self) -> None:
        if self._rattrape:
            # La source de LiveKit envoie au rythme du temps réel : rejouer
            # la suite tel quel laisserait Bob en retard pour toute la
            # conversation. On rattrape en sautant les silences : au-delà
            # de SILENCE_GARDE_BLOCS blocs calmes d'affilée (150 ms, de quoi
            # garder la fin d'une phrase pour Bob), un bloc calme est sauté.
            # Calme : sous le double du fond, le 20e centile de la suite.
            try:
                await asyncio.wait_for(self._bob_ecoute.wait(), ATTENTE_BOB_S)
            except asyncio.TimeoutError:
                pass
            niveaux = [rms(f) for f in list(self._retard)]
            fond = 2 * float(np.percentile(niveaux, 20)) if niveaux else 0.0
            calmes = 0
            while self._retard:
                f = self._retard.popleft()
                calme = rms(f) < fond
                calmes = calmes + 1 if calme else 0
                if calme and calmes > SILENCE_GARDE_BLOCS and self._retard:
                    self.rattrape_ms += f.samples_per_channel * 1000 / f.sample_rate
                    continue
                await self.source.capture_frame(f)
            # Plus rien en retard : le micro reprend le chemin ordinaire.
            # (_pousser tourne dans ce même fil asyncio : pas de course.)
            self._rattrape = False
            log.info("suite de « Ok Bob » envoyée, %.0f ms de silence sautées", self.rattrape_ms)
        while True:
            await self.source.capture_frame(await self._micro.get())

    def bip(self) -> None:
        """Bob écoute (après « Ok Bob », où il ne dit plus « Oui, c'est
        Bob ») : un bip court et doux au haut-parleur."""
        n = int(BIP_S * self.taux_sortie)
        t = np.arange(n) / self.taux_sortie
        enveloppe = np.minimum(1.0, np.minimum(t, BIP_S - t) / 0.015)
        onde = BIP_VOLUME * 32767 * enveloppe * np.sin(2 * np.pi * BIP_HZ * t)
        self.jouer(onde.astype(np.int16))

    async def recevoir(self, piste: rtc.Track) -> None:
        flux = rtc.AudioStream(piste, sample_rate=self.taux_sortie, num_channels=1, frame_size_ms=10)
        async for ev in flux:
            self.jouer(np.frombuffer(ev.frame.data, dtype=np.int16).copy())


class Dels:
    """Les 3 APA102 de la HAT. Un fil à part les rafraîchit : une couleur
    fixe est envoyée une fois, une respiration l'est 25 fois par seconde."""

    NB = 3

    def __init__(self) -> None:
        self._req = gpiod.request_lines(
            PUCE,
            consumer="aria-bob-dels",
            config={
                (DEL_DONNEES, DEL_HORLOGE): gpiod.LineSettings(
                    direction=Direction.OUTPUT, output_value=Value.INACTIVE
                )
            },
        )
        self._etat = "repos"
        self._jusqu_a: float | None = None  # fin d'un état temporaire
        self._change = threading.Event()
        self._fin = False
        self._fil = threading.Thread(target=self._boucle, name="dels", daemon=True)
        self._fil.start()

    def etat(self, nom: str, duree: float | None = None) -> None:
        if nom == self._etat and duree is None and self._jusqu_a is None:
            return
        self._etat = nom
        self._jusqu_a = time.monotonic() + duree if duree else None
        self._change.set()

    def arreter(self) -> None:
        self._fin = True
        self._change.set()
        self._fil.join(timeout=1)
        self._montrer((0, 0, 0))
        self._req.release()

    def _envoyer(self, octets: list[int]) -> None:
        h, b = Value.ACTIVE, Value.INACTIVE
        for o in octets:
            for i in range(7, -1, -1):
                # La DEL lit la donnée au front montant de l'horloge.
                self._req.set_values({DEL_DONNEES: h if (o >> i) & 1 else b, DEL_HORLOGE: b})
                self._req.set_values({DEL_HORLOGE: h})
        self._req.set_values({DEL_HORLOGE: b})

    def _montrer(self, rgb: tuple[int, int, int], facteur: float = 1.0) -> None:
        r, g, bl = (int(c * facteur) for c in rgb)
        trame = [0, 0, 0, 0]
        for _ in range(self.NB):
            trame += [0xE0 | DEL_LUMINOSITE, bl, g, r]
        self._envoyer(trame + [0, 0, 0, 0])

    def _boucle(self) -> None:
        while not self._fin:
            self._change.clear()
            if self._jusqu_a and time.monotonic() >= self._jusqu_a:
                self._etat, self._jusqu_a = "repos", None
            rgb, respire = ETATS_DEL.get(self._etat, ETATS_DEL["repos"])
            if respire:
                # De 15 % à 100 % et retour, en 2 s.
                t = time.monotonic()
                self._montrer(rgb, 0.15 + 0.85 * (0.5 - 0.5 * math.cos(math.pi * t)))
                self._change.wait(0.04)
            else:
                self._montrer(rgb)
                attente = self._jusqu_a - time.monotonic() if self._jusqu_a else None
                self._change.wait(max(attente, 0) if attente is not None else None)


class Bouton:
    """Le bouton de la HAT, tiré vers le haut : l'appui met la ligne à 0
    (front descendant), le relâcher la remet à 1 (front montant ; un appui
    franc dure ~130 ms, mesuré le 2026-11-01). Un appui donne « court » au
    relâcher, ou « long » dès qu'il dure APPUI_LONG_S, sans attendre qu'on
    lâche."""

    def __init__(self, loop: asyncio.AbstractEventLoop) -> None:
        self._loop = loop
        self._req = gpiod.request_lines(
            PUCE,
            consumer="aria-bob",
            config={
                BOUTON: gpiod.LineSettings(
                    edge_detection=Edge.BOTH,
                    bias=Bias.PULL_UP,
                    debounce_period=timedelta(milliseconds=30),
                )
            },
        )
        self._appuis: asyncio.Queue[str] = asyncio.Queue()
        self._enfonce_depuis: float | None = None
        self._long: asyncio.TimerHandle | None = None
        self._court: asyncio.TimerHandle | None = None
        loop.add_reader(self._req.fd, self._lire)

    def _lire(self) -> None:
        for ev in self._req.read_edge_events():
            if ev.event_type == gpiod.EdgeEvent.Type.FALLING_EDGE:
                if self._enfonce_depuis is None:
                    self._enfonce_depuis = time.monotonic()
                    self._long = self._loop.call_later(APPUI_LONG_S, self._appui_long)
            elif self._enfonce_depuis is not None:
                self._enfonce_depuis = None
                if self._long is not None:
                    # Relâché avant le délai : un appui court, ou le second
                    # d'un double appui.
                    self._long.cancel()
                    self._long = None
                    if self._court is not None:
                        self._court.cancel()
                        self._court = None
                        self._appuis.put_nowait("double")
                    else:
                        self._court = self._loop.call_later(DOUBLE_S, self._appui_court)

    def _appui_court(self) -> None:
        self._court = None
        self._appuis.put_nowait("court")

    def _appui_long(self) -> None:
        self._long = None
        self._appuis.put_nowait("long")

    def pousser(self, nom: str) -> None:
        """Un appui venu d'ailleurs (les boutons du Jabra)."""
        self._appuis.put_nowait(nom)

    def oublier(self) -> None:
        if self._court is not None:
            self._court.cancel()
            self._court = None
        while not self._appuis.empty():
            self._appuis.get_nowait()

    async def attendre(self) -> str:
        return await self._appuis.get()


class Jabra:
    """L'anneau et les boutons du Jabra, par /dev/hidraw. Branché, débranché :
    on le cherche à chaque changement d'état ; absent, tout est sans effet."""

    def __init__(self, loop: asyncio.AbstractEventLoop, bouton: Bouton) -> None:
        self._loop = loop
        self._bouton = bouton
        self._fd: int | None = None
        self._chemin: str | None = None
        self.en_ligne = False
        self._dernier: bytes | None = None
        # Sa sourdine à lui (son micro coupé dans l'appareil, anneau rouge) :
        # chaque appui sur son bouton la bascule ; en veille, l'éveil la
        # recale sur le son (recaler).
        self.coupe = False
        self._surveiller()

    def recaler(self, coupe: bool) -> None:
        """L'éveil entend (ou n'entend plus) le micro : c'est la vérité."""
        if coupe != self.coupe:
            self.coupe = coupe
            log.info("Jabra : micro %s (vu au son)", "coupé" if coupe else "ouvert")

    def _surveiller(self) -> None:
        # Branché après le démarrage : ses boutons marchent dans les 30 s,
        # et l'anneau prend l'état d'aria.
        if self._fd is None and self._ouvrir():
            self.lumiere(self.en_ligne)
        self._loop.call_later(30, self._surveiller)

    @staticmethod
    def _trouver() -> str | None:
        base = "/sys/class/hidraw"
        try:
            noms = sorted(os.listdir(base))
        except OSError:
            return None
        for nom in noms:
            try:
                with open(os.path.join(base, nom, "device", "uevent")) as f:
                    uevent = f.read()
            except OSError:
                continue
            if f":{JABRA_VENDEUR}:" in uevent.upper():
                return "/dev/" + nom
        return None

    def _ouvrir(self) -> bool:
        if self._fd is not None:
            return True
        chemin = self._trouver()
        if chemin is None:
            return False
        try:
            self._fd = os.open(chemin, os.O_RDWR | os.O_NONBLOCK)
        except OSError as e:
            log.warning("Jabra : %s inaccessible (%s)", chemin, e)
            return False
        self._chemin = chemin
        self._dernier = None
        self._loop.add_reader(self._fd, self._lire)
        log.info("Jabra : anneau et boutons par %s", chemin)
        return True

    def _fermer(self) -> None:
        if self._fd is None:
            return
        try:
            self._loop.remove_reader(self._fd)
            os.close(self._fd)
        except OSError:
            pass
        self._fd = None
        log.info("Jabra : %s perdu", self._chemin)

    def lumiere(self, en_ligne: bool) -> None:
        self.en_ligne = en_ligne
        if not self._ouvrir():
            return
        bits = JABRA_EN_LIGNE if en_ligne else 0
        try:
            os.write(self._fd, bytes([JABRA_RAPPORT, bits, 0]))
        except OSError as e:
            log.warning("Jabra : anneau pas changé (%s)", e)
            self._fermer()

    def _lire(self) -> None:
        try:
            r = os.read(self._fd, 64)
        except BlockingIOError:
            return
        except OSError:
            self._fermer()
            return
        if not r or r == self._dernier:
            return
        avant, self._dernier = self._dernier, r
        # Le rapport brut, pour régler sur pièces (le Speak2 40 MS a aussi
        # des rapports de vendeur, 4 et 0x9b).
        log.info("Jabra : rapport %s", r.hex())
        if r[0] != JABRA_RAPPORT or len(r) < 2:
            return
        crochet = bool(r[1] & JABRA_CROCHET)
        sourdine = bool(r[1] & JABRA_SOURDINE_BOUTON)
        sourdine_avant = bool(avant and avant[0] == JABRA_RAPPORT and avant[1] & JABRA_SOURDINE_BOUTON)
        if sourdine and not sourdine_avant:
            # Il coupe (ou rouvre) son micro lui-même, aria ne peut rien y
            # faire : elle tient le compte.
            self.coupe = not self.coupe
            log.info("Jabra : bouton sourdine (micro %s)", "coupé" if self.coupe else "rouvert")
            if self.en_ligne:
                self._bouton.pousser("jabra")
        elif crochet != self.en_ligne:
            log.info("Jabra : %s", "décroché" if crochet else "raccroché")
            self._bouton.pousser("long" if self.en_ligne else "court")


def nom_raison(raison) -> str:
    try:
        return rtc.DisconnectReason.Name(raison)
    except Exception:
        return str(raison)


async def conversation(jeton: str, bouton: Bouton, dels: Dels, jabra: Jabra,
                       eveil: "Eveil | None" = None) -> None:
    """Une conversation avec Bob. eveil : réveillé par « Ok Bob » (son micro
    est encore ouvert, il garde ce qui suit) ; None : par un bouton.
    « Ok Bob » demande un tour à Bob (MODE_TOUR : il répond, puis ferme la
    salle ; « ok bob, discutons » le fait passer en discussion), le bouton
    une discussion (MODE_DISCUSSION). C'est l'agent qui décide de la fin ;
    aria lui dit seulement d'où vient le réveil (RPC « mode »)."""
    loop = asyncio.get_running_loop()
    salle = rtc.Room()
    mode = MODE_TOUR if eveil is not None else MODE_DISCUSSION
    audio: Audio | None = None
    pistes_bob: list = []  # reçues avant que l'audio soit ouvert
    taches: list[asyncio.Task] = []
    fin = asyncio.Event()
    etat = {"agent": None, "ecoute_depuis": None, "parle": False, "erreur": False,
            "reconnexion": False, "bob": None, "bip": mode == MODE_TOUR,
            "sourdine_vue": False}

    def sourdine_vue() -> bool:
        """Le micro est-il coupé, par aria (double appui) ou au Jabra ?"""
        return jabra.coupe or (audio is not None and audio.sourdine)

    def montrer_sourdine() -> None:
        """DEL et télé suivent la sourdine vue (la télé reprend le son tant
        que le micro est coupé)."""
        vue = sourdine_vue()
        if vue == etat["sourdine_vue"]:
            return
        etat["sourdine_vue"] = vue
        taches.append(asyncio.ensure_future(
            script_ha("aria_tele_son" if vue else "aria_tele_sourdine")))
        if not etat["reconnexion"]:
            dels.etat("sourdine" if vue else DEL_AGENT.get(etat["agent"], "connexion"))

    async def annoncer_mode(bob: str) -> None:
        # L'agent enregistre « mode » dès sa connexion ; s'il n'est pas
        # encore prêt (ou s'il est d'avant ce mode), on réessaie un peu,
        # puis on laisse faire : un vieil agent salue et discute.
        for essai in range(5):
            try:
                await salle.local_participant.perform_rpc(
                    destination_identity=bob, method="mode", payload=mode,
                    response_timeout=2.0,
                )
                log.info("mode annoncé à Bob : %s", mode)
                return
            except rtc.RpcError as e:
                if e.code != rtc.RpcError.ErrorCode.UNSUPPORTED_METHOD:
                    log.warning("mode pas reçu par Bob (%s)", e.message)
                    return
            except Exception as e:
                log.warning("mode pas reçu par Bob (%s)", e)
                return
            await asyncio.sleep(0.3)
        log.warning("Bob ne connaît pas « mode » : il discute")

    def maj_etat(participant: rtc.RemoteParticipant) -> None:
        if participant.kind != rtc.ParticipantKind.PARTICIPANT_KIND_AGENT:
            return
        if etat["bob"] is None:
            taches.append(asyncio.ensure_future(annoncer_mode(participant.identity)))
        etat["bob"] = participant.identity
        e = participant.attributes.get(ETAT_AGENT)
        if e == etat["agent"]:
            return
        etat["agent"] = e
        log.info("Bob : %s", e)
        # « listening » : Bob attend qu'on lui parle. Le compteur de silence
        # repart chaque fois qu'il y revient.
        etat["ecoute_depuis"] = time.monotonic() if e == "listening" else None
        if e in ("thinking", "speaking"):
            etat["parle"] = True
        if e == "listening" and etat["bip"] and audio is not None:
            # « Ok Bob » : Bob ne dit plus « Oui, c'est Bob », un bip dit
            # qu'il écoute (une seule fois).
            etat["bip"] = False
            audio.bip()
        if not etat["reconnexion"] and not sourdine_vue() and e in DEL_AGENT:
            dels.etat(DEL_AGENT[e])

    salle.on("participant_attributes_changed", lambda changes, p: maj_etat(p))
    salle.on("participant_connected", maj_etat)

    def deconnecte(raison) -> None:
        nom = nom_raison(raison)
        log.info("salle quittée (%s)", nom)
        if nom not in FINS_NORMALES:
            etat["erreur"] = True
        fin.set()

    def reconnexion() -> None:
        log.warning("connexion perdue, LiveKit se reconnecte")
        etat["reconnexion"] = True
        dels.etat("erreur")

    def reconnecte() -> None:
        log.info("connexion retrouvée")
        etat["reconnexion"] = False
        dels.etat("sourdine" if sourdine_vue() else DEL_AGENT.get(etat["agent"], "connexion"))

    salle.on("disconnected", deconnecte)
    salle.on("reconnecting", reconnexion)
    salle.on("reconnected", reconnecte)

    def abonne(piste, publication, participant) -> None:
        if piste.kind == rtc.TrackKind.KIND_AUDIO:
            log.info("voix de %s reçue", participant.identity)
            if audio is None:
                pistes_bob.append(piste)
            else:
                taches.append(asyncio.ensure_future(audio.recevoir(piste)))

    salle.on("track_subscribed", abonne)
    # Bob écoute la piste d'aria : ce qu'on gardait depuis « Ok Bob » peut partir.
    salle.on("local_track_subscribed", lambda piste: audio is not None and audio.abonne_bob())

    debut = time.monotonic()
    try:
        await salle.connect(URL, jeton, rtc.RoomOptions(auto_subscribe=True))
    finally:
        # Le micro de l'éveil a écouté pendant la connexion ; la
        # conversation le prend maintenant (une carte ALSA, un seul flux).
        suite = eveil.taire() if eveil is not None else []
    log.info("dans la salle %s (%s)", salle.name, mode)
    jabra.lumiere(True)
    taches.append(asyncio.ensure_future(script_ha("aria_conversation_debut")))
    try:
        audio = Audio(loop, relire=eveil is None)
        if eveil is not None:
            audio.prendre_suite(eveil.taux, suite)
    except BaseException:
        await salle.disconnect()
        await script_ha("aria_conversation_fin")
        jabra.lumiere(False)
        raise
    source = audio.source
    montrer_sourdine()  # le Jabra était peut-être déjà coupé
    for piste in pistes_bob:
        taches.append(asyncio.ensure_future(audio.recevoir(piste)))
    audio.demarrer()
    taches.append(asyncio.ensure_future(audio.envoyer()))
    piste = rtc.LocalAudioTrack.create_audio_track("micro", source)
    await salle.local_participant.publish_track(
        piste, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE)
    )
    for p in salle.remote_participants.values():
        maj_etat(p)
    async def interrompre() -> None:
        audio.vider()
        if etat["bob"] is None:
            return
        try:
            r = await salle.local_participant.perform_rpc(
                destination_identity=etat["bob"], method="interrompre", payload="",
                response_timeout=3.0,
            )
            log.info("bouton : Bob interrompu (%s)", r)
        except Exception as e:
            log.warning("bouton : interruption pas reçue (%s)", e)

    bouton.oublier()
    appui = asyncio.ensure_future(bouton.attendre())
    partie = asyncio.ensure_future(fin.wait())
    try:
        while not fin.is_set():
            if appui.done():
                if appui.result() == "long":
                    log.info("bouton (long) : fin de la conversation")
                    dels.etat("repos")
                    break
                if appui.result() == "double":
                    if audio.conference:
                        # Une seule sourdine (Ludo, 2026-11-03) : avec le
                        # Jabra, c'est la sienne, à son bouton ; aria ne
                        # peut ni la mettre ni l'enlever.
                        log.info("bouton (double) : avec le Jabra, la sourdine est à son bouton")
                    else:
                        audio.sourdine = not audio.sourdine
                        log.info("bouton (double) : micro %s",
                                 "en sourdine" if audio.sourdine else "rouvert")
                        montrer_sourdine()
                elif appui.result() == "jabra":
                    montrer_sourdine()  # Jabra.coupe vient de basculer
                elif etat["agent"] in ("speaking", "thinking"):
                    taches.append(asyncio.ensure_future(interrompre()))
                else:
                    log.info("bouton (court) : Bob écoute déjà")
                appui = asyncio.ensure_future(bouton.attendre())
            maintenant = time.monotonic()
            if etat["agent"] is None and maintenant - debut > ATTENTE_BOB_S:
                log.warning("Bob n'est pas venu en %.0f s", ATTENTE_BOB_S)
                etat["erreur"] = True
                break
            if SILENCE_S and etat["ecoute_depuis"] and maintenant - etat["ecoute_depuis"] > SILENCE_S:
                log.info("%.0f s sans qu'on parle à Bob : fin", SILENCE_S)
                break
            if maintenant - debut > MAX_S:
                log.warning("conversation de plus de %.0f s : fin", MAX_S)
                break
            await asyncio.wait({appui, partie}, timeout=0.5, return_when=asyncio.FIRST_COMPLETED)
    finally:
        appui.cancel()
        partie.cancel()
        for t in taches:
            t.cancel()
        audio.arreter()
        audio.bilan()
        jabra.lumiere(False)
        await salle.disconnect()
        await source.aclose()
        if eveil is not None:
            eveil.taire()
        await script_ha("aria_conversation_fin")
        log.info("conversation finie après %.0f s", time.monotonic() - debut)
        if etat["erreur"]:
            dels.etat("erreur", ERREUR_S)
        elif jabra.coupe:
            # Coupé au Jabra, il le reste : « Ok Bob » serait sourd. Dit tout
            # de suite (l'éveil le redira après MUET_S).
            log.warning("conversation finie avec le Jabra coupé : rouvrir le micro à son bouton")
            dels.etat("micro_muet")
        else:
            dels.etat("repos")


class Decimateur:
    """Ramène le micro à 16 kHz (microWakeWord n'accepte que ça) par un
    facteur entier : filtre passe-bas (sinc fenêtré, coupure 7 kHz), puis un
    échantillon sur facteur. L'état passe d'un bloc à l'autre."""

    def __init__(self, facteur: int) -> None:
        self.facteur = facteur
        n = 32 * facteur + 1
        t = np.arange(n) - (n - 1) / 2
        fc = 7000 / (16000 * facteur)
        h = 2 * fc * np.sinc(2 * fc * t) * np.hamming(n)
        self._h = (h / h.sum()).astype(np.float32)
        self._reste = np.zeros(n - 1, dtype=np.float32)
        self._phase = 0

    def __call__(self, bloc: np.ndarray) -> np.ndarray:
        x = np.concatenate([self._reste, bloc.astype(np.float32)])
        y = np.convolve(x, self._h, mode="valid")
        self._reste = x[len(x) - (len(self._h) - 1):]
        sortie = y[self._phase::self.facteur]
        self._phase = (self._phase - len(y)) % self.facteur
        return np.clip(sortie, -32768, 32767).astype(np.int16)


class Eveil:
    """« Ok Bob » au micro de la conférencière, entre les conversations.
    Le son va du rappel de PortAudio à un fil à part (le modèle n'y est
    pas appelé), qui pose « eveil » dans une file asyncio."""

    def __init__(self, loop: asyncio.AbstractEventLoop, signaler_muet=None, entendu=None) -> None:
        from pymicro_wakeword import MicroWakeWord, MicroWakeWordFeatures

        self._loop = loop
        self._Features = MicroWakeWordFeatures
        self._modele = MicroWakeWord.from_config(EVEIL_MODELE)
        self._detections: asyncio.Queue[str] = asyncio.Queue()
        self._son: queue.Queue = queue.Queue(maxsize=200)
        self._flux = None
        self._verrou = threading.Lock()  # le modèle : ce fil-ci et _analyser
        self._tele = False
        self._sans_conf_dit = False
        # Le micro après « Ok Bob » (None : on ne garde rien), et son taux.
        self._suite: list | None = None
        self.taux = 16000
        # Micro muet : depuis quand il ne rend rien d'utile, et si c'est dit.
        self._signaler_muet = signaler_muet or (lambda muet: None)
        self._entendu = entendu or (lambda: None)  # du son, bloc par bloc
        self._utile_depuis = time.monotonic()
        self._muet = False
        # Les AVANT_S dernières secondes à 16 kHz, pour garder un réveil.
        self._jeton_depot = lire_jeton_depot()
        self._avant: collections.deque = collections.deque()
        self._avant_n = 0
        # Le réveil qui attend son après (la suite, rendue par taire) :
        # (avant, score, seuil, télé), ou None.
        self._a_deposer: tuple | None = None
        threading.Thread(target=self._analyser, daemon=True).start()
        threading.Thread(target=self._suivre_tele, daemon=True).start()
        log.info("« Ok Bob » : modèle %s, seuil %.2f (%.2f quand la télé joue)",
                 self._modele.wake_word, EVEIL_SEUIL, EVEIL_SEUIL_TELE)

    def seuil(self) -> float:
        return EVEIL_SEUIL_TELE if self._tele else EVEIL_SEUIL

    def ecouter(self) -> bool:
        """Ouvre le micro de la conférencière ; False si elle n'est pas là."""
        if self._flux is not None:
            return True
        relire_cartes()
        trouve = trouver(CONFERENCIERE, "entrée")
        if trouve is None:
            if not self._sans_conf_dit:
                log.info("« Ok Bob » : pas de conférencière, le bouton seul réveille Bob")
                self._sans_conf_dit = True
            return False
        self._sans_conf_dit = False
        e, canaux = trouve
        taux = None
        for t in (16000, 48000, 32000):
            try:
                sd.check_input_settings(device=e, channels=canaux, dtype="int16", samplerate=t)
                taux = t
                break
            except Exception:
                continue
        if taux is None:
            log.warning("« Ok Bob » : le micro de la conférencière refuse 16, 32 et 48 kHz")
            return False
        with self._verrou:
            self._decimer = Decimateur(taux // 16000) if taux != 16000 else None
            self._features = self._Features()
            self._modele.reset()
            self._sourd_jusqua = time.monotonic() + EVEIL_REPOS_S
            self._suite = None
            self.taux = taux
            self._utile_depuis = time.monotonic()
            self._muet = False
        # Une détection restée en file (le bouton a gagné) ne doit pas
        # relancer Bob à la fin de la conversation.
        while not self._detections.empty():
            self._detections.get_nowait()
        self._flux = sd.InputStream(
            device=e, samplerate=taux, channels=canaux, dtype="int16",
            blocksize=taux // 100, callback=self._capte,
        )
        self._flux.start()
        log.info("« Ok Bob » : à l'écoute (%d Hz)", taux)
        return True

    def taire(self) -> list:
        """Ferme le micro, et rend ce qu'il a entendu depuis « Ok Bob »
        (des blocs de 10 ms à self.taux ; vide si rien n'a été gardé)."""
        suite, self._suite = self._suite or [], None
        if self._flux is None:
            self._deposer(suite)
            return suite
        try:
            self._flux.stop()
            self._flux.close()
        except Exception:
            log.exception("« Ok Bob » : fermeture du micro")
        self._flux = None
        while not self._son.empty():
            self._son.get_nowait()
        self._deposer(suite)
        return suite

    def _deposer(self, suite: list) -> None:
        """Envoie le réveil en attente : son avant, puis au plus APRES_S de
        la suite (ramenée à 16 kHz). La suite n'est pas touchée : Bob la reçoit."""
        attente, self._a_deposer = self._a_deposer, None
        if attente is None:
            return
        avant, prob, seuil, tele = attente
        apres = np.zeros(0, dtype=np.int16)
        if suite:
            brut = np.concatenate(suite)
            if self.taux != 16000:
                brut = Decimateur(self.taux // 16000)(brut)
            apres = brut[:int(APRES_S * 16000)]
        threading.Thread(target=deposer_reveil, daemon=True,
                         args=(np.concatenate([avant, apres]), self._jeton_depot, prob, seuil, tele,
                               EVEIL_VERSION, len(apres))).start()

    async def attendre(self) -> str:
        # Une conférencière branchée plus tard est vue dans les 30 s.
        while not self.ecouter():
            await asyncio.sleep(30)
        return await self._detections.get()

    def _capte(self, entree, n, temps, statut) -> None:
        mono = entree.mean(axis=1).astype(np.int16) if entree.shape[1] > 1 else entree[:, 0].copy()
        suite = self._suite
        if suite is not None and len(suite) < RETARD_SUITE_MAX:
            suite.append(mono)
        try:
            self._son.put_nowait(mono)
        except queue.Full:
            pass

    def _surveiller_micro(self, bloc: np.ndarray | None) -> None:
        """Des zéros purs, ou plus aucun bloc, pendant MUET_S : on le dit
        (journal + DEL rouges qui respirent) ; le son revenu, on le dit aussi."""
        maintenant = time.monotonic()
        if bloc is not None and bloc.any():
            self._utile_depuis = maintenant
            self._entendu()
            if self._muet:
                self._muet = False
                log.info("« Ok Bob » : le micro de la conférencière entend de nouveau")
                self._signaler_muet(False)
        elif not self._muet and maintenant - self._utile_depuis > MUET_S:
            self._muet = True
            log.warning("« Ok Bob » : le micro de la conférencière est muet depuis %.0f s (%s) ; "
                        "appuyer sur ses boutons le débloque",
                        MUET_S, "que des zéros" if bloc is not None else "plus aucun son")
            self._signaler_muet(True)

    def _analyser(self) -> None:
        pic, pic_depuis = 0.0, time.monotonic()
        while True:
            try:
                bloc = self._son.get(timeout=1.0)
            except queue.Empty:
                bloc = None
            if self._flux is None:
                continue
            self._surveiller_micro(bloc)
            if bloc is None:
                continue
            with self._verrou:
                if self._decimer is not None:
                    bloc = self._decimer(bloc)
                probs = self._probabilites(bloc)
            if self._jeton_depot:
                self._avant.append(bloc)
                self._avant_n += len(bloc)
                while self._avant and self._avant_n - len(self._avant[0]) >= AVANT_S * 16000:
                    self._avant_n -= len(self._avant.popleft())
            for prob in probs:
                maintenant = time.monotonic()
                if maintenant < self._sourd_jusqua:
                    continue
                seuil = self.seuil()
                if prob > seuil:
                    log.info("« Ok Bob » entendu (%.3f, seuil %.2f, télé %s)",
                             prob, seuil, "allumée" if self._tele else "éteinte")
                    self._sourd_jusqua = maintenant + 3600
                    # Ce qui suit est pour Bob : on le garde (« ok bob,
                    # discutons » d'une traite).
                    self._suite = []
                    if self._jeton_depot and self._avant:
                        # Envoyé par taire(), avec l'après, quand Bob prend le
                        # micro ; posé avant de signaler le réveil.
                        son = np.concatenate(list(self._avant))[-int(AVANT_S * 16000):]
                        self._a_deposer = (son, prob, seuil, self._tele)
                    threading.Thread(target=prevenir_reveil, daemon=True).start()
                    self._loop.call_soon_threadsafe(self._detections.put_nowait, "eveil")
                    self._avant.clear()
                    self._avant_n = 0
                    pic = 0.0
                elif prob > pic:
                    pic = prob
                if maintenant - pic_depuis >= 5:
                    if pic >= EVEIL_TRACE:
                        log.info("« Ok Bob » presque : %.3f (seuil %.2f, télé %s)",
                                 pic, seuil, "allumée" if self._tele else "éteinte")
                    pic, pic_depuis = 0.0, maintenant

    def _probabilites(self, bloc: np.ndarray) -> list[float]:
        """bloc : déjà à 16 kHz (décimé dans _analyser)."""
        return [
            self._modele.process_streaming_prob(f) or 0.0
            for f in self._features.process_streaming(bloc.tobytes())
        ]

    def _suivre_tele(self) -> None:
        while True:
            etat = etat_ha(EVEIL_TELE) if EVEIL_TELE else None
            tele = bool(
                etat
                and etat.get("state") in ("playing", "on", "buffering")
                and not etat.get("attributes", {}).get("is_volume_muted", False)
            )
            if tele != self._tele:
                self._tele = tele
                log.info("« Ok Bob » : télé %s, seuil %.2f",
                         "allumée" if tele else "éteinte", self.seuil())
            time.sleep(20)


async def premier(*attentes) -> str:
    taches = [asyncio.ensure_future(a) for a in attentes]
    fini, reste = await asyncio.wait(taches, return_when=asyncio.FIRST_COMPLETED)
    for t in reste:
        t.cancel()
    return next(iter(fini)).result()


async def principal() -> None:
    loop = asyncio.get_running_loop()
    global JETON_HA
    jeton = lire_jeton()
    JETON_HA = lire_jeton_ha()
    # Au démarrage, la conférencière suffit : sans elle, la HAT et la petite
    # carte USB doivent être là (le petit haut-parleur débranché, aria-bob
    # ne démarrait plus, 2026-11-02).
    if not (trouver(CONFERENCIERE, "entrée") and trouver(CONFERENCIERE, "sortie")):
        choisir(MICRO, "entrée")
        choisir(HAUT_PARLEUR, "sortie")
    bouton = Bouton(loop)
    dels = Dels()
    jabra = Jabra(loop, bouton)
    jabra.lumiere(False)
    eveil = None
    if EVEIL_MODELE:
        try:
            def signaler_muet(muet: bool) -> None:
                dels.etat("micro_muet" if muet else "repos")
                if muet:
                    jabra.recaler(True)

            eveil = Eveil(loop, signaler_muet, lambda: jabra.recaler(False))
        except Exception:
            log.exception("« Ok Bob » indisponible : le bouton seul réveille Bob")
    log.info("prêt : un appui sur le bouton%s réveille Bob", " ou « Ok Bob »" if eveil else "")
    try:
        while True:
            if eveil is None:
                cause = await bouton.attendre()
            else:
                cause = await premier(bouton.attendre(), eveil.attendre())
                # La conversation prend la conférencière : le mot d'éveil la
                # lâche, tout de suite pour un bouton ; après « Ok Bob », la
                # conversation la lui prend une fois dans la salle, et ce
                # qu'il a entendu entre-temps va à Bob.
                if cause != "eveil":
                    eveil.taire()
            if cause == "jabra":
                continue  # un appui de sourdine resté en file : pas un réveil
            if cause == "eveil":
                log.info("« Ok Bob » : Bob, réveille-toi (un tour)")
            else:
                log.info("bouton : Bob, réveille-toi")
            dels.etat("connexion")
            try:
                await conversation(jeton, bouton, dels, jabra,
                                   eveil if cause == "eveil" else None)
            except Exception:
                log.exception("conversation interrompue")
                dels.etat("erreur", ERREUR_S)
                await asyncio.sleep(2)
    finally:
        dels.arreter()


def demo_dels() -> None:
    """« aria_bob.py dels » : chaque état 3 s, pour voir les couleurs."""
    dels = Dels()
    try:
        for nom in ("connexion", "ecoute", "reflexion", "parole", "erreur"):
            print(nom, flush=True)
            dels.etat(nom)
            time.sleep(3)
    finally:
        dels.arreter()


class SansFlux(logging.Filter):
    """Le SDK annonce chaque flux de l'agent qu'aria n'écoute pas
    (transcriptions, état de session) : des centaines de lignes par
    conversation, dans Loki pour rien."""

    def filter(self, r: logging.LogRecord) -> bool:
        return not r.getMessage().startswith("ignoring ")


if __name__ == "__main__":
    logging.basicConfig(
        level=logging.INFO,
        stream=sys.stdout,
        format="%(levelname)s %(name)s: %(message)s",
    )
    for h in logging.getLogger().handlers:
        h.addFilter(SansFlux())
    if sys.argv[1:2] == ["appareils"]:
        print(sd.query_devices())
    elif sys.argv[1:2] == ["dels"]:
        demo_dels()
    else:
        asyncio.run(principal())
