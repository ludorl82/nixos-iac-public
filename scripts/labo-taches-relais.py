#!/usr/bin/env python3
"""labo-taches-relais — une tâche confiée de vive voix devient une session Claude Code.

Dans l'appli Claude, l'outil confier_a_claude_code de labo-mcp (k3s-iac)
dépose une tâche dans la ConfigMap labo-mcp/labo-taches. Ce relais, sur
coquille, passe aux 20 s (labo-taches-relais.timer) et, pour chaque tâche
« en_file », ouvre une fenêtre dans la session tmux `claude` de la console,
exactement comme `claude-ctl add` : Claude Code en Remote Control, l'id de
session fixé au lancement et posé sur la fenêtre (@claude_session_id), donc
restaurable après un démarrage à froid. La demande est son premier message.
Si la tâche nomme un modèle (champ « modele »), il passe en --model ; sinon
la session prend le modèle par défaut de Claude Code.

Pourquoi un relais qui TIRE plutôt qu'un pod qui pousse : le pod de labo-mcp
est joignable d'Internet (derrière OAuth) ; lui donner ssh vers la console,
c'était donner la console à quiconque volerait un jeton. Ici le pod ne peut
écrire qu'UNE ConfigMap de son namespace, et c'est la console, qui a déjà
kubectl, qui décide de ce qu'elle lance. La tâche est du TEXTE : écrite dans
un fichier, passée à Claude par "$(cat …)", jamais interprétée par un shell.

La session finit avec `labo-tache-fin <id> "résumé"` (console), que Claude
relit dans l'appli avec taches_claude_code. Le relais note aussi le lien
Remote Control de la session dès qu'il apparaît dans son transcript, et marque
« erreur » une tâche dont la fenêtre a été fermée sans résumé.

Ludo répond aussi à une session sans Remote Control, au volant : l'outil
ecrire_a_claude_code de labo-mcp ajoute un message à la tâche (champ
« messages »), et ce relais le TAPE dans la fenêtre (tmux send-keys -l, puis
Entrée), comme si Ludo l'avait écrit ; un long texte est collé (paste-buffer
-p) pour que Claude Code le replie derrière l'entête. Un envoi raté s'efface
(Ctrl+U) : le relais ne laisse jamais de brouillon, et remplace le reste d'un
des siens ; le brouillon de Ludo, lui, n'est jamais touché. Seulement dans
une fenêtre que ce relais a ouverte : son nom ET son @claude_session_id
doivent être ceux de la tâche.
Le texte part toujours précédé d'une entête qui dit d'où il vient et s'il vaut
accord de fusion ; jamais un « / » ou un « ! » en tête, donc jamais une
commande. Un dialogue à l'écran (question ou approbation) : un message le
ferme par Échap et répond en clair ; un « choix » tape le numéro d'une option.
Chaque message est noté dans la tâche (tapé, refusé et pourquoi) et au journal.

En retour, le relais exporte un aperçu de chaque session ouverte (champ
« apercu ») : travaille, attend un message, ou attend au dialogue (avec le
texte du dialogue), le dernier message de Claude et les derniers échanges
(« echanges » : les messages de Ludo, même tapés directement dans Remote
Control, et les réponses texte de Claude, sans les outils), tirés du
transcript. lire_claude_code de labo-mcp le relit, pour que Claude le lise à
Ludo.

Les sessions que Ludo ouvre lui-même (claude-ctl add, le bouton de HA, une
fenêtre restaurée) ont aussi leur @claude_session_id, mais aucune tâche. Le
relais les inscrit dans la même ConfigMap, sous la clé s-<id de session>
(« manuelle »), et les retire quand la fenêtre se ferme : labo-mcp les liste,
les lit et y écrit comme une tâche, avec la même vérification nom ET id avant
de taper. Une fenêtre de tâche dont la tâche a quitté la ConfigMap redevient
ainsi une session manuelle.

Ludo ferme aussi une session depuis l'appli (fermer_claude_code de labo-mcp,
champ « fermeture ») : le relais tue la fenêtre seulement si c'est la même
(nom ET id, revérifié juste avant), si la session ne travaille pas, si ce
n'est pas la dernière fenêtre de `claude` et si la demande a moins de 10 min.
Une tâche fermée passe « terminee » (sa place se libère), une session
manuelle quitte la ConfigMap.

Les fenêtres FIXES (LABO_FENETRES_FIXES, « backlog alertes-matinales » sur
coquille, mis par Nix) sont protégées ICI, pas seulement dans labo-mcp : le
relais refuse de les fermer ou de les renommer, quoi que dise la demande, et
ne donne jamais leur nom ni leur numéro (1, 2…) à une session confiée. C'est
console-claude-session qui les crée à ces numéros, à la création de la
session `claude`.

Ludo renomme aussi une session depuis l'appli (renommer_claude_code, champ
« renommage ») : même vérification que la fermeture (nom ET id, au repos,
demande de moins de 10 min, boîte de saisie vide), et le nouveau nom ne doit
être ni pris ni fixe. Le relais renomme la fenêtre, tape `/rename <nom>` dans
Claude Code (le nom Remote Control suit) et écrit le nouveau nom dans la
tâche (« fenetre »), donc lire_claude_code et ecrire_a_claude_code la
trouvent sous ce nom dès le passage suivant.

Silencieux quand il n'y a rien à faire : une ligne de journal par geste.
"""
import json
import os
import re
import subprocess
import sys
import time
import unicodedata
import uuid
from datetime import datetime, timezone

DOCKER = "docker"
HOME = "/home/ludorl82"
CLAUDE = f"{HOME}/.local/bin/claude"
ETAT = f"{HOME}/.local/state/labo-taches"
# Le transcript d'une session lancée dans ~/tmp, nommé par l'id qu'on lui fixe.
TRANSCRIPTS = f"{HOME}/.claude/projects/-home-ludorl82-tmp"
ID = re.compile(r"^t\d{8}-\d{6}-[a-z0-9_-]{4}$")
SID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
MANUELLE = re.compile(r"^s-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
LIEN = re.compile(r"https://claude\.ai/code/session_[A-Za-z0-9]+")
# L'écran de Claude Code : une option de dialogue (« ❯ 1. Oui »), un filet
# horizontal, la boîte de saisie (« ❯ » suivi d'une espace insécable).
OPTION = re.compile(r"^\s*(?:❯\s*)?(\d)\.\s")
OPTION_ACTIVE = re.compile(r"^\s*❯\s*\d\.\s")
FILET = re.compile(r"^\s*[─━]{20,}")
SAISIE = re.compile(r"^❯\s?(.*)$")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# Le texte grisé (dim) dans la boîte est une suggestion de Claude Code, pas un
# brouillon : Entrée sur une boîte vide l'ACCEPTERAIT (« Fusionne la PR » vu le
# 2026-10-28). On tape donc toujours avant Entrée, et on vérifie.
GRISE = re.compile(r"\x1b\[2m.*?(?=\x1b\[(?:0|22)m|$)")
# Le même motif que labo-mcp : le modèle entre dans une ligne de commande shell,
# alors un champ qui n'y répond pas met la tâche en erreur, rien n'est lancé.
MODELE = re.compile(r"^(?:fable|opus|sonnet|haiku|claude-[a-z0-9]+(?:-[a-z0-9]+){1,5})$")
# Les fenêtres fixes, dans l'ordre de leur numéro (la première au 1). Même
# liste que console-claude-session (homelab.console.claudeFixedWindows).
FIXES = os.environ.get("LABO_FENETRES_FIXES", "backlog alertes-matinales").split()
NOM = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
MESSAGE_VALIDE = 600          # secondes : un « oui vas-y » d'il y a une heure ne part plus
FUSION = re.compile(r"(?i)\b(merge|fusion|fusionn)")
# Le début de l'entête de chaque message tapé : ce qui commence ainsi dans la
# boîte est au relais (il peut le remplacer), tout le reste est à Ludo.
ENTETE = "[Message de Ludo, dicté dans l'appli Claude ("
PLIE = re.compile(r"\[Pasted text #\d+[^\]]*\]")
ATTENTE_BOITE = 10            # secondes : une session occupée peut lire son entrée en retard

CONSIGNE = """Tâche confiée par Ludo depuis l'appli Claude, souvent de vive voix : la \
transcription peut contenir des erreurs de reconnaissance. Elle arrive par labo-mcp \
(confier_a_claude_code). Identifiant : {id}.

Titre : {titre}

Demande :
{tache}

Avant toute chose, envoie à Ludo une notification sur son téléphone (outil PushNotification) : \
« Session « {fenetre} » lancée ». C'est par elle qu'il ouvre la session : lancée avec cette \
consigne comme premier message, la session ne reçoit pas l'avis « session is ready » de \
Remote Control, que Claude Code n'envoie qu'à une session restée sans message.

Travaille comme d'habitude dans le labo : worktree à toi, PR, vérification. Ne fusionne \
rien et ne fais aucun geste irréversible ou visible de l'extérieur sans l'accord explicite \
de Ludo ; il te suit par Remote Control (session « {fenetre} ») et peut te répondre. Si la \
demande est ambiguë, pose la question avant d'agir.

Quand tu as fini, ou si tu attends Ludo pour continuer, termine par :
  labo-tache-fin {id} "<résumé en deux ou trois phrases, avec les liens des PR>"
"""


def journal(msg):
    print(f"labo-taches-relais: {msg}", flush=True)


def console(*args, entree=None, verifie=True):
    r = subprocess.run([DOCKER, "exec", "-i", "-u", "ludorl82", "console", *args], input=entree,
                       capture_output=True, text=True, timeout=60)
    if verifie and r.returncode != 0:
        raise RuntimeError(f"{args[0]} : {r.stderr.strip()[:300]}")
    return r


def tm(*args, verifie=True):
    return console("tmux", "-L", "console", *args, verifie=verifie)


def ecrit(modifie):
    """Relire, modifier, remplacer avec resourceVersion : un conflit relit.

    Trois écrivains touchent la même entrée (le pod, ce relais, labo-tache-fin
    dans la session). Un patch à l'aveugle a effacé le lien Remote Control
    pendant l'essai : labo-tache-fin avait lu l'entrée une seconde avant que le
    relais l'écrive, et l'a réécrite sans lui. Rend les données écrites.
    """
    for _ in range(5):
        cm = json.loads(console("kubectl", "-n", "labo-mcp", "get", "configmap", "labo-taches", "-o", "json").stdout)
        cm["data"] = cm.get("data") or {}
        modifie(cm["data"])   # rejoué sur la relecture : un message ajouté entre-temps n'est pas perdu
        r = console("kubectl", "replace", "-f", "-", entree=json.dumps(cm, ensure_ascii=False), verifie=False)
        if r.returncode == 0:
            return cm["data"]
        if "Conflict" not in r.stderr and "modified" not in r.stderr:
            raise RuntimeError(f"kubectl replace : {r.stderr.strip()[:300]}")
    raise RuntimeError("labo-taches : cinq conflits d'écriture de suite")


def maj(tid, change=None, **champs):
    def modifie(data):
        tache = json.loads(data[tid])
        tache.update(champs)
        if change:
            change(tache)
        data[tid] = json.dumps(tache, ensure_ascii=False)
    return json.loads(ecrit(modifie)[tid])


def manuelles(taches, sessions):
    """Inscrit les fenêtres sans tâche (s-<id>), retire celles qui sont fermées."""
    prises = {(t.get("fenetre"), t.get("session")) for k, t in taches.items()
              if ID.match(k) and t.get("etat") in ("lancee", "terminee")}
    vues = {f"s-{sid}": nom for nom, sid in sessions.items() if SID.fullmatch(sid) and (nom, sid) not in prises}
    connues = {k: t.get("fenetre") for k, t in taches.items() if MANUELLE.match(k)}
    if vues == connues:
        return taches

    def modifie(data):
        for k in [k for k in data if MANUELLE.match(k) and k not in vues]:
            del data[k]
        for k, nom in vues.items():
            t = json.loads(data[k]) if k in data else {"etat": "lancee", "manuelle": True,
                                                       "session": k[2:], "lancee": maintenant()}
            t.update(titre=f"session ouverte à la main « {nom} »", fenetre=nom)
            data[k] = json.dumps(t, ensure_ascii=False)
    data = ecrit(modifie)
    for k in sorted(set(vues) - set(connues)):
        journal(f"session manuelle « {vues[k]} » inscrite ({k})")
    for k in sorted(set(connues) - set(vues)):
        journal(f"session manuelle « {connues[k]} » retirée ({k})")
    for k in sorted(set(vues) & set(connues)):
        if vues[k] != connues[k]:
            journal(f"session manuelle « {connues[k]} » renommée « {vues[k]} » ({k})")
    return {k: json.loads(v) for k, v in data.items()}


def nom_fenetre(titre, prises):
    s = unicodedata.normalize("NFKD", titre).encode("ascii", "ignore").decode().lower()
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")[:32].rstrip("-") or "tache"
    nom, n = s, 2
    while nom in prises or nom in FIXES:
        nom, n = f"{s}-{n}", n + 1
    return nom


def maintenant():
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def ecran(cible, couleurs=False):
    r = tm("capture-pane", "-p", *(["-e"] if couleurs else []), "-t", cible)
    return r.stdout.rstrip("\n").split("\n")


def lit_ecran(lignes):
    """(statut, dialogue, options) d'après le bas de l'écran de Claude Code."""
    bas = lignes[-45:]
    pleines = [l for l in bas if l.strip()]
    i = next((i for i in range(len(bas) - 1, -1, -1) if OPTION_ACTIVE.match(bas[i])), None)
    if i is not None and (not any(SAISIE.match(l) and not OPTION.match(l) for l in bas[i:]) or "esc to cancel" in (pleines[-1] if pleines else "").lower()):
        debut = next((j for j in range(i, -1, -1) if FILET.match(bas[j])), max(0, i - 12))
        texte = [" ".join(l.replace("│", " ").split()) for l in bas[debut:] if not FILET.match(l)]
        texte = "\n".join(l for l in texte if l and "esc to cancel" not in l.lower())
        options = {int(m.group(1)) for l in bas[debut:] if (m := OPTION.match(l))}
        return "dialogue", texte[-1500:], options
    if any("esc to interrupt" in l for l in pleines[-3:]):
        return "travaille", "", set()
    return "attend", "", set()


def boite(cible):
    """Le texte VRAI de la boîte de saisie, TOUTES ses lignes, sans la suggestion
    grisée ; None s'il n'y a pas de boîte à l'écran.

    La boîte est le dernier cadre de l'écran : un filet, « ❯ » et le texte, ses
    lignes de suite, un filet. On ne la cherche plus dans les 12 dernières
    lignes : un long message dans une fenêtre étroite (Ludo attaché depuis son
    téléphone) pousse le « ❯ » plus haut.
    """
    nettes = [ANSI.sub("", GRISE.sub("", l)) for l in ecran(cible, couleurs=True)]
    filets = [i for i, l in enumerate(nettes) if FILET.match(l)]
    if len(filets) < 2 or filets[-1] - filets[-2] < 2:
        return None
    haut, bas = filets[-2], filets[-1]
    m = SAISIE.match(nettes[haut + 1])
    if not m or OPTION.match(nettes[haut + 1]):
        return None
    return " ".join([m.group(1), *nettes[haut + 2:bas]]).strip()


def compact(texte):
    return re.sub(r"\s+", "", texte or "")


def du_relais(texte):
    """Un texte de boîte qui commence par l'entête du relais : c'est le sien."""
    return compact(texte).startswith(compact(ENTETE))


def attend_boite(cible, ok, delai=ATTENTE_BOITE):
    """Relit la boîte jusqu'à ce que ok(texte) soit vrai ; rend le dernier texte lu, ou None."""
    fin = time.monotonic() + delai
    while True:
        b = boite(cible)
        if b is not None and ok(b):
            return b
        if time.monotonic() > fin:
            return None
        time.sleep(0.3)


def vide_boite(cible):
    """Efface un texte TAPÉ PAR LE RELAIS (à n'appeler que là). Rend True si la boîte est vide.

    Ctrl+U efface une ligne affichée de la boîte à la fois (un repli
    « [Pasted text #N] » compris), sans interrompre une session qui travaille.
    """
    for _ in range(120):
        b = boite(cible)
        if b == "":
            return True
        if b is None:
            return False
        tm("send-keys", "-t", cible, "C-u")
        time.sleep(0.2)
    return boite(cible) == ""


# L'historique récent, exporté avec l'aperçu (« echanges ») : les messages de
# Ludo (tapés dans la console, dans Remote Control ou par l'appli) et les
# réponses en texte de Claude, sans les appels d'outils ni leurs résultats.
# Pour que Claude, dans l'appli, sache ce que Ludo a déjà répondu à une session
# directement dans Remote Control. Borné : ECHANGES_TOURS tours (un message de
# Ludo et ce que Claude a écrit ensuite), chaque message tronqué, le tout sous
# ECHANGES_TOTAL caractères : une ConfigMap tient 1 Mio pour toutes les tâches.
ECHANGES_TOURS = 10
ECHANGES_MESSAGE = 3000
ECHANGES_TOTAL = 16000
DERNIER_MAX = 12000
# Rien de sensible dans l'export : jetons et clés connus, en-têtes Authorization,
# JWT, longues suites hex/base64 (≥ 32 car. d'affilée, sans / - _, avec au moins un chiffre).
SECRETS = re.compile(
    r"(?i)\b(?:sk-[a-z0-9_-]{16,}|gh[pousr]_[a-z0-9]{20,}|github_pat_[a-z0-9_]{20,}|xox[a-z]-[a-z0-9-]{10,}"
    r"|AKIA[0-9A-Z]{16}|eyJ[a-z0-9_-]{8,}\.[a-z0-9_-]{8,}\.[a-z0-9_-]{8,})"
    r"|(?i:bearer\s+|authorization:\s*|(?:token|password|passwd|secret|api[_-]?key)\s*[:=]\s*)\S{8,}"
    r"|(?<![A-Za-z0-9+=])(?=[A-Za-z0-9+=]*\d)[A-Za-z0-9+=]{32,}(?![A-Za-z0-9+=])")
LECTURE = 3_000_000           # octets lus en fin de transcript (un tour d'outils pèse lourd)
DEBUT_CONSIGNE = "Tâche confiée par Ludo depuis l'appli Claude"
RAPPEL = re.compile(r"<system-reminder>.*?</system-reminder>", re.S)
# jq, dans la console : réduit le transcript (souvent des centaines de Mo, des
# images en base64) aux seuls textes des tours principaux. Les sous-agents
# (isSidechain), les entrées système (isMeta : skills, rappels) et le résumé
# d'un /compact ne sont pas des échanges ; un tool_result n'a pas de bloc text.
FILTRE = r"""fromjson? | select(type == "object"
  and (.type == "user" or .type == "assistant")
  and (.isSidechain | not) and (.isMeta | not) and (.isCompactSummary | not))
| {de: .type, quand: .timestamp, texte: (.message.content
    | if type == "string" then .
      elif type == "array" then ([.[] | objects | select(.type == "text") | .text]
        + (if any(.[] | objects; .type == "image") then ["[image]"] else [] end) | join("\n"))
      else "" end)}
| select(.texte != "")"""


def transcript(sid):
    """Le fichier du transcript : ~/tmp d'abord, sinon un autre dossier de projet."""
    if not SID.fullmatch(sid or ""):
        return None
    if console("test", "-f", f"{TRANSCRIPTS}/{sid}.jsonl", verifie=False).returncode == 0:
        return f"{TRANSCRIPTS}/{sid}.jsonl"
    r = console("sh", "-c", 'ls -t "$1"/.claude/projects/*/"$2".jsonl 2>/dev/null | head -n 1', "sh", HOME, sid,
                verifie=False)
    return r.stdout.strip() or None


def lit_transcript(sid):
    """Les entrées texte (user/assistant) de la fin du transcript, dans l'ordre."""
    chemin = transcript(sid)
    if not chemin:
        return []
    r = console("sh", "-c", 'tail -c "$1" "$2" | jq -cR "$3"', "sh", str(LECTURE), chemin, FILTRE, verifie=False)
    entrees = []
    for ligne in r.stdout.splitlines():
        try:
            entrees.append(json.loads(ligne))
        except ValueError:
            continue
    return entrees


def caviarde(texte):
    return SECRETS.sub("[caviardé]", texte)


def tronque(texte, n, fin=False):
    if len(texte) <= n:
        return texte
    return "…" + texte[-n:].lstrip() if fin else texte[:n].rstrip() + "…"


def resume(entrees):
    """(dernier message de Claude, échanges récents) tirés des entrées du transcript."""
    dernier, msgs = "", []
    for e in entrees:
        texte = caviarde(str(e.get("texte") or "").strip())
        quand = e.get("quand") or ""
        if e.get("de") == "assistant":
            dernier = texte
            # Les textes de Claude entre deux messages de Ludo font une seule
            # réponse : ce qu'il dit entre ses appels d'outils, puis sa conclusion.
            if msgs and msgs[-1]["de"] == "claude":
                msgs[-1]["texte"] += "\n\n" + texte
            else:
                msgs.append({"de": "claude", "quand": quand, "texte": texte})
            continue
        texte = RAPPEL.sub("", texte).strip()
        # Une commande locale (/compact, /rename…), sa sortie, une notification
        # de tâche de fond ou une interruption : pas un message de Ludo.
        if not texte or texte.startswith(("<", "[Request interrupted")):
            continue
        de = "ludo"
        if texte.startswith(ENTETE):
            de, texte = "appli", texte.split("] ", 1)[-1]
        elif texte.startswith(DEBUT_CONSIGNE):
            de = "consigne"
        msgs.append({"de": de, "quand": quand, "texte": texte})
    tours = [i for i, m in enumerate(msgs) if m["de"] != "claude"]
    msgs = msgs[tours[-ECHANGES_TOURS]:] if len(tours) >= ECHANGES_TOURS else msgs
    for m in msgs:
        m["texte"] = tronque(m["texte"], ECHANGES_MESSAGE, fin=m["de"] == "claude")
    while len(msgs) > 1 and sum(len(m["texte"]) for m in msgs) > ECHANGES_TOTAL:
        msgs.pop(0)
    return tronque(dernier, DERNIER_MAX, fin=True), msgs


def tape(cible, tid, m):
    """Tape un message dans la fenêtre. Rend None si c'est fait, sinon la raison du refus."""
    statut, dialogue, options = lit_ecran(ecran(cible))
    choix = m.get("choix")
    if choix:
        if statut != "dialogue":
            return "aucun dialogue à l'écran : rien à choisir"
        if choix not in options:
            return f"pas d'option {choix} dans le dialogue"
        if FUSION.search(dialogue) and not m.get("accord_fusion"):
            return "le dialogue parle de fusion : il faut l'accord de fusion explicite de Ludo"
        tm("send-keys", "-t", cible, str(choix))
        return None
    if statut == "dialogue":
        # Un dialogue ne prend pas de texte libre : Échap le ferme (Claude voit
        # que Ludo n'a pas choisi) et le message qui suit répond en clair.
        tm("send-keys", "-t", cible, "Escape")
        time.sleep(1.5)
        if lit_ecran(ecran(cible))[0] == "dialogue":
            return "le dialogue ne s'est pas fermé"
    deja = boite(cible)
    if deja is None:
        return "pas de boîte de saisie à l'écran"
    if deja:
        # Le reste d'un envoi raté du relais se remplace ; un vrai brouillon de
        # Ludo, lui, n'est jamais touché.
        if not du_relais(deja):
            return "la boîte de saisie contient déjà un brouillon de Ludo"
        if not vide_boite(cible):
            return "un ancien message du relais reste dans la boîte et ne s'efface pas"
        journal(f"{tid} : ancien message du relais effacé de la boîte avant de taper")
    fusion = ("Ludo donne ici son accord EXPLICITE de fusion." if m.get("accord_fusion")
              else "Ce message ne vaut PAS accord de fusion.")
    texte = " ".join(str(m.get("texte", "")).split())
    entete = f"{ENTETE}{tid}, {m.get('id')}). {fusion}] "
    # L'entête seule d'abord, tapée et attendue à l'écran : la boîte commence
    # toujours par elle. Puis le texte, COLLÉ (paste-buffer -p, collage entre
    # crochets) : Claude Code le montre en clair s'il est court, et le replie en
    # « [Pasted text #N] » au-delà de ~800 caractères. Tapé d'un bloc avec
    # send-keys, un long message était replié ou non selon la vitesse à laquelle
    # la session lisait son entrée, sans l'entête en tête : le relais ne le
    # reconnaissait plus et le laissait dans la boîte comme un brouillon
    # (2026-10-30 et 31). Au-delà de ~17 lignes, la boîte défile et cache même
    # son début : le repli la garde courte.
    tm("send-keys", "-t", cible, "-l", "--", entete)
    if attend_boite(cible, du_relais) is None:
        return echec(cible, "l'entête n'est pas apparue dans la boîte de saisie")
    if texte:
        tm("set-buffer", "-b", "labo-relais", "--", texte)
        tm("paste-buffer", "-p", "-d", "-b", "labo-relais", "-t", cible)
    attendu = compact(entete + texte)
    vu = []

    def complet(b):
        # Le texte entier ; ou, deux lectures pareilles de suite (le texte a fini
        # d'arriver), l'entête suivie d'un repli, ou la FIN de notre texte quand
        # la boîte défile dans une fenêtre étroite (l'entête, vue plus haut, est
        # sortie de l'écran).
        c = compact(b)
        pareil, vu[:] = vu == [c], [c]
        return c == attendu or (pareil and ((du_relais(b) and PLIE.search(b) is not None)
                                            or (len(c) >= 200 and attendu.endswith(c))))
    if attend_boite(cible, complet) is None:
        return echec(cible, "le texte n'est pas apparu en entier dans la boîte de saisie")
    tm("send-keys", "-t", cible, "Enter")
    return None


def echec(cible, raison):
    """Un envoi raté ne laisse jamais de brouillon : ce que le relais a tapé s'efface."""
    if vide_boite(cible):
        return f"{raison} ; Entrée pas envoyée, boîte effacée"
    return f"{raison} ; Entrée pas envoyée, et la boîte n'a pas pu être effacée"


def messages(tid, t, cible, fermee=""):
    """Les messages en file de la tâche : tapés, ou refusés avec la raison."""
    for m in t.get("messages") or []:
        if m.get("etat") != "en_file":
            continue
        age = (datetime.now(timezone.utc) - datetime.fromisoformat(m.get("demande"))).total_seconds()
        if cible is None:
            raison = fermee
        elif age > MESSAGE_VALIDE:
            raison = f"trop vieux ({int(age // 60)} min) : redemande à Ludo"
        else:
            raison = tape(cible, tid, m)
        champs = {"etat": "refuse", "erreur": raison} if raison else {"etat": "tape"}
        champs["traite"] = maintenant()

        def note(tache, mid=m.get("id"), champs=champs):
            for x in tache.get("messages") or []:
                if x.get("id") == mid:
                    x.update(champs)

        extra = {} if raison else {"etat": "lancee"}   # Ludo a répondu : la session repart
        maj(tid, note, **extra)
        quoi = f"choix {m['choix']}" if m.get("choix") else f"« {str(m.get('texte', ''))[:200]} »"
        journal(f"{tid} : message {m.get('id')} ({quoi}, fusion={bool(m.get('accord_fusion'))}) "
                + (f"refusé : {raison}" if raison else "tapé"))


def protegee(t, cible):
    """La raison du refus si la fenêtre est fixe (par son nom OU son numéro), sinon None."""
    numero = int(cible.split(":")[1]) if cible else 0
    if t.get("fenetre") in FIXES or 1 <= numero <= len(FIXES):
        return (f"« {t.get('fenetre')} » est une fenêtre protégée de la console (fenêtres fixes : "
                + ", ".join(FIXES) + ") : elle ne se ferme ni ne se renomme d'ici, même confirmé")
    return None


def ferme(tid, t, cible, fermee, nb_fenetres):
    """Ferme la fenêtre si la fermeture est demandée et permise. Rend True si fermée."""
    f = t.get("fermeture") or {}
    if f.get("etat") != "en_file":
        return False
    age = (datetime.now(timezone.utc) - datetime.fromisoformat(f.get("demande"))).total_seconds()
    if protegee(t, cible):
        raison = protegee(t, cible)
    elif cible is None:
        raison = fermee
    elif age > MESSAGE_VALIDE:
        raison = f"demande trop vieille ({int(age // 60)} min) : redemande à Ludo"
    elif nb_fenetres <= 1:
        raison = "c'est la dernière fenêtre de la session claude"
    elif tm("display-message", "-p", "-t", cible, "#{@claude_session_id}").stdout.strip() != t.get("session"):
        raison = "la fenêtre a changé (id de session différent)"
    elif lit_ecran(ecran(cible))[0] == "travaille":
        raison = "la session travaille encore"
    else:
        raison = None
    fait = {**f, "traite": maintenant()}
    if raison:
        maj(tid, fermeture={**fait, "etat": "refusee", "erreur": raison})
        journal(f"{tid} : fermeture refusée : {raison}")
        return False
    tm("kill-window", "-t", cible)
    if MANUELLE.match(tid):
        ecrit(lambda data: data.pop(tid, None))
    else:
        maj(tid, lambda tache: tache.pop("apercu", None), etat="terminee", fin=maintenant(),
            fermeture={**fait, "etat": "fermee"},
            resume=t.get("resume") or "Session fermée à la demande de Ludo, sans résumé.")
    journal(f"{tid} : fenêtre {t.get('fenetre')} fermée à la demande de Ludo")
    return True


def renomme(tid, t, cible, fermee, fenetres):
    """Renomme la fenêtre (et la session Claude) si c'est demandé et permis. Rend le nouveau nom, ou None."""
    r = t.get("renommage") or {}
    if r.get("etat") != "en_file":
        return None
    nouveau = str(r.get("nouveau") or "")
    age = (datetime.now(timezone.utc) - datetime.fromisoformat(r.get("demande"))).total_seconds()
    if protegee(t, cible):
        raison = protegee(t, cible)
    elif cible is None:
        raison = fermee
    elif not (NOM.fullmatch(nouveau) and len(nouveau) <= 40):
        raison = f"nom refusé : {nouveau[:60]!r} (minuscules, chiffres et tirets)"
    elif nouveau in FIXES:
        raison = f"« {nouveau} » est le nom d'une fenêtre protégée"
    elif nouveau in fenetres:
        raison = f"le nom « {nouveau} » est déjà pris"
    elif age > MESSAGE_VALIDE:
        raison = f"demande trop vieille ({int(age // 60)} min) : redemande à Ludo"
    elif tm("display-message", "-p", "-t", cible, "#{@claude_session_id}").stdout.strip() != t.get("session"):
        raison = "la fenêtre a changé (id de session différent)"
    elif lit_ecran(ecran(cible))[0] != "attend":
        raison = "la session n'est pas au repos (elle travaille ou montre un dialogue)"
    elif saisie(cible) != "":
        raison = "la boîte de saisie contient déjà un brouillon (ou n'est pas à l'écran)"
    else:
        raison = None
    fait = {**r, "traite": maintenant()}
    if raison:
        maj(tid, renommage={**fait, "etat": "refuse", "erreur": raison})
        journal(f"{tid} : renommage refusé : {raison}")
        return None
    ancien = t.get("fenetre")
    # La fenêtre d'abord (le relais et le cliché la suivent par ce nom), puis
    # la session Claude, comme claude-ctl rename : le nom Remote Control suit.
    tm("rename-window", "-t", cible, nouveau)
    tm("send-keys", "-t", cible, "-l", "--", f"/rename {nouveau}")
    time.sleep(0.8)
    tm("send-keys", "-t", cible, "Enter")
    maj(tid, fenetre=nouveau, renommage={**fait, "etat": "fait", "ancien": ancien})
    journal(f"{tid} : fenêtre {ancien} renommée {nouveau} à la demande de Ludo")
    return nouveau


def apercu(tid, t, cible):
    """Exporte statut, dialogue, dernier message et échanges récents ; n'écrit que si ça a changé."""
    if cible is None:
        if t.get("apercu"):
            maj(tid, lambda tache: tache.pop("apercu", None))
        return
    statut, dialogue, _ = lit_ecran(ecran(cible))
    dernier, echanges = resume(lit_transcript(t.get("session")))
    neuf = {"statut": statut, "dialogue": dialogue, "dernier": dernier, "echanges": echanges}
    vieux = {k: v for k, v in (t.get("apercu") or {}).items() if k != "depuis"}
    if neuf != vieux:
        maj(tid, apercu={**neuf, "depuis": maintenant()})


def main():
    r = console("kubectl", "-n", "labo-mcp", "get", "configmap", "labo-taches", "-o", "json", verifie=False)
    if r.returncode != 0:
        if "NotFound" in r.stderr:
            return 0
        journal(f"lecture de la file ratée : {r.stderr.strip()[:200]}")
        return 1
    taches = {k: json.loads(v) for k, v in (json.loads(r.stdout).get("data") or {}).items()}
    if tm("has-session", "-t", "claude", verifie=False).returncode != 0:
        if any(ID.match(k) and t.get("etat") in ("en_file", "lancee", "terminee") for k, t in taches.items()):
            journal("pas de session tmux `claude` dans la console : les tâches attendent")
        return 0
    fenetres, sessions = {}, {}
    for ligne in tm("list-windows", "-t", "claude", "-F",
                    "#{window_index}|#{@claude_session_id}|#{window_name}").stdout.splitlines():
        i, sid, nom = ligne.split("|", 2)
        fenetres[nom], sessions[nom] = int(i), sid
    taches = manuelles(taches, sessions)

    for tid, t in sorted(taches.items()):
        # Une session manuelle vient d'être vérifiée par manuelles() : sa fenêtre
        # est ouverte, elle suit le chemin d'une tâche « lancee ».
        if not (ID.match(tid) or MANUELLE.match(tid)):
            journal(f"identifiant refusé : {tid!r}")
            continue
        if t.get("etat") == "en_file":
            modele = t.get("modele") or ""
            if modele and not (isinstance(modele, str) and MODELE.fullmatch(modele)):
                maj(tid, etat="erreur", erreur=f"modèle refusé par le relais : {str(modele)[:60]!r}", fin=maintenant())
                journal(f"{tid} : modèle refusé {str(modele)[:60]!r}")
                continue
            fenetre = nom_fenetre(t.get("titre") or "tache", fenetres)
            sid = str(uuid.uuid4())
            consigne = CONSIGNE.format(id=tid, titre=t.get("titre", ""), tache=t.get("tache", ""), fenetre=fenetre)
            fichier = f"{ETAT}/{tid}.md"
            console("sh", "-c", f"umask 077; mkdir -p {ETAT} && cat > {fichier}", entree=consigne)
            # Jamais un numéro de fenêtre fixe, même si l'une d'elles manque.
            n = max(max(fenetres.values(), default=0) + 1, len(FIXES) + 1)
            # -d : ne vole pas la fenêtre active de qui est connecté à la console.
            tm("new-window", "-d", "-t", f"claude:{n}", "-n", fenetre, "-c", f"{HOME}/tmp",
               f'{CLAUDE} --session-id {sid}' + (f" --model {modele}" if modele else "")
               + f' --remote-control {fenetre} "$(cat {fichier})"')
            tm("set-option", "-w", "-t", f"claude:{n}", "@claude_session_id", sid)
            fenetres[fenetre] = n
            maj(tid, etat="lancee", fenetre=fenetre, session=sid, lancee=maintenant())
            journal(f"{tid} lancée dans la fenêtre {fenetre}" + (f" ({modele})" if modele else ""))
        elif t.get("etat") == "lancee":
            fenetre = t.get("fenetre", "")
            if fenetre not in fenetres:
                maj(tid, etat="erreur", erreur="fenêtre fermée sans résumé (labo-tache-fin)", fin=maintenant())
                journal(f"{tid} : fenêtre {fenetre} fermée sans résumé")
            elif not t.get("lien") and re.fullmatch(r"[0-9a-f-]{36}", t.get("session", "")):
                # Dans le transcript, pas à l'écran : Claude Code redessine sa
                # fenêtre sans historique, et une consigne longue pousse la
                # bannière Remote Control hors de l'écran avant notre passage.
                trace = console("grep", "-oE", "-m1", LIEN.pattern,
                                f"{TRANSCRIPTS}/{t['session']}.jsonl", verifie=False).stdout
                m = LIEN.search(trace)
                if m:
                    maj(tid, lien=m.group(0))
                    journal(f"{tid} : lien Remote Control noté")
        if (t.get("etat") in ("lancee", "terminee") or any(m.get("etat") == "en_file" for m in t.get("messages") or [])
                or (t.get("fermeture") or {}).get("etat") == "en_file"
                or (t.get("renommage") or {}).get("etat") == "en_file"):
            # Seulement une fenêtre ouverte par ce relais pour CETTE tâche :
            # même nom ET même id de session, sinon rien n'est tapé nulle part.
            fenetre = t.get("fenetre", "")
            ouverte = (t.get("etat") in ("lancee", "terminee") and fenetre in fenetres
                       and re.fullmatch(r"[0-9a-f-]{36}", t.get("session", ""))
                       and sessions.get(fenetre) == t["session"])
            cible = f"claude:{fenetres[fenetre]}" if ouverte else None
            if t.get("etat") == "terminee" and fenetre and fenetre not in fenetres and not t.get("fenetre_fermee"):
                # Fenêtre fermée à la main (ou fermée avant ce marquage) : labo-mcp
                # ne doit plus la lister comme session ouverte.
                t = maj(tid, fenetre_fermee=True)
                journal(f"{tid} : fenêtre {fenetre} disparue, la tâche n'est plus une session ouverte")
            fermee = ("la session n'est pas ouverte" if t.get("etat") not in ("lancee", "terminee")
                      else "la fenêtre de la session est fermée" if fenetre not in fenetres
                      else "la fenêtre de ce nom n'est pas celle de la tâche (id de session différent)")
            try:
                messages(tid, t, cible, fermee)
                if ferme(tid, t, cible, fermee, len(fenetres)):
                    fenetres.pop(t.get("fenetre"), None)
                    continue
                nouveau = renomme(tid, t, cible, fermee, fenetres)
                if nouveau:
                    fenetres[nouveau] = fenetres.pop(fenetre)
                    sessions[nouveau] = sessions.pop(fenetre)
                    continue   # l'aperçu au passage suivant, sous le nouveau nom
                apercu(tid, t, cible)
            except (RuntimeError, subprocess.TimeoutExpired, ValueError, TypeError) as e:
                journal(f"{tid} : {e}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.TimeoutExpired, ValueError) as e:
        journal(f"échec : {e}")
        sys.exit(1)
