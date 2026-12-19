#!/usr/bin/env bash
# Tests for tape() in labo-taches-relais.py — how the relay types a message
# into a Claude Code window. A fake tmux stands in for the window: it draws the
# input box the way Claude Code does (filet, « ❯ », wrapped rows, filet, dim
# suggestion when empty), folds a bracketed paste over 800 characters into
# « [Pasted text #N] », scrolls a box taller than 17 rows, and Ctrl+U deletes
# one displayed row. Nothing touches a real tmux or docker.
#
# Proven: short, long and very long messages go out with Enter, the box starting
# with the relay's header; a narrow window (box scrolled past its header) still
# goes out; a leftover of the relay's own is wiped and replaced; Ludo's draft is
# refused and left untouched; a failed send is wiped (no draft left behind);
# Enter is never sent on an empty box. And resume() with the real jq filter:
# the history exported with the preview keeps only the main-thread texts.
set -uo pipefail
SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 - "$SCRIPTS/labo-taches-relais.py" <<'PY'
import importlib.util, sys, textwrap
spec = importlib.util.spec_from_file_location("relais", sys.argv[1])
R = importlib.util.module_from_spec(spec); spec.loader.exec_module(R)
R.time.sleep = lambda s: None
R.ATTENTE_BOITE = 0.05
R.journal = lambda m: None

class Fenetre:
    def __init__(self, largeur=153, texte="", gele=False):
        self.largeur, self.texte, self.gele = largeur, texte, gele
        self.envoyes, self.plis, self.tampon = [], 0, ""
    def rangs(self):
        if not self.texte:
            return [""]
        return textwrap.wrap(self.texte, self.largeur - 2, drop_whitespace=False) or [""]
    def ecran(self):
        filet = "─" * self.largeur
        rangs = self.rangs()[-17:]                    # la boîte défile
        boite = ["❯ " + (rangs[0] or "\x1b[2mTry \"refactor\"\x1b[0m")] + ["  " + r for r in rangs[1:]]
        return ["● une réponse", "", filet, *boite, filet, "  ⏵⏵ auto mode on"]
    def tm(self, *a, verifie=True):
        a = list(a)
        if a[0] == "capture-pane":
            out = "\n".join(self.ecran())
        else:
            out = ""
            if a[0] == "set-buffer":
                self.tampon = a[-1]
            elif a[0] == "paste-buffer" and not self.gele:
                self.plis += 1
                self.texte += self.tampon if len(self.tampon) <= 800 else f"[Pasted text #{self.plis}]"
            elif a[0] == "send-keys" and "-l" in a and not self.gele:
                self.texte += a[-1]
            elif a[0] == "send-keys" and a[-1] == "C-u":
                self.texte = "".join(self.rangs()[:-1])
            elif a[0] == "send-keys" and a[-1] == "Enter":
                assert self.texte, "Entrée sur une boîte vide"
                self.envoyes.append(self.texte); self.texte = ""
        return type("R", (), {"stdout": out, "returncode": 0, "stderr": ""})()

passe = rate = 0
def verifie(nom, cond):
    global passe, rate
    print(f"  {'ok  ' if cond else 'FAIL'} {nom}"); passe += cond; rate += not cond

def essai(f, n):
    R.tm = f.tm
    return R.tape("claude:1", "t20261031-000000-test", {"id": "m1", "texte": ("mot " * 2000)[:n]})

for n in (50, 790, 3000):
    f = Fenetre(); r = essai(f, n)
    verifie(f"{n} car. : envoyé, entête en tête", r is None and len(f.envoyes) == 1
            and f.envoyes[0].startswith(R.ENTETE) and f.texte == "")
f = Fenetre(); essai(f, 3000)
verifie("3000 car. : replié derrière l'entête", "[Pasted text #1]" in f.envoyes[0])
f = Fenetre(largeur=40); r = essai(f, 700)
verifie("fenêtre étroite, boîte qui défile : envoyé", r is None and len(f.envoyes) == 1)
vieux = R.ENTETE + "t1, mx). Ce message ne vaut PAS accord de fusion.] vieux reste " * 3
f = Fenetre(texte=vieux); r = essai(f, 200)
verifie("reste du relais : effacé puis remplacé", r is None and len(f.envoyes) == 1 and "vieux reste" not in f.envoyes[0])
f = Fenetre(texte="mon brouillon à moi"); r = essai(f, 200)
verifie("brouillon de Ludo : refusé, intact", r and "brouillon de Ludo" in r and f.texte == "mon brouillon à moi" and not f.envoyes)
f = Fenetre(gele=True); r = essai(f, 200)
verifie("rien n'apparaît : refusé, pas d'Entrée", r and "Entrée pas envoyée" in r and not f.envoyes and f.texte == "")
f = Fenetre(); R.tm = f.tm
orig = R.PLIE; R.PLIE = R.re.compile("JAMAIS")
r = essai(f, 3000); R.PLIE = orig
verifie("repli non reconnu : refusé, boîte effacée", r and "boîte effacée" in r and not f.envoyes and f.texte == "")
f = Fenetre(); R.tm = f.tm
verifie("boîte vide + suggestion grisée = vide", R.boite("claude:1") == "")
# resume() + le filtre jq, sur un faux transcript : seuls les textes des tours
# principaux, l'entête du relais retirée, les longs messages tronqués.
import json, os, subprocess, tempfile
d = tempfile.mkdtemp(); sid = "0" * 8 + "-0000-0000-0000-" + "0" * 12
def ent(**e): return json.dumps(e, ensure_ascii=False)
lignes = [
    '{"partie coupée":',
    ent(type="user", message={"content": R.DEBUT_CONSIGNE + ", souvent de vive voix."}, timestamp="2026-10-31T19:00:00Z"),
    ent(type="assistant", message={"content": [{"type": "thinking", "thinking": "x"}, {"type": "text", "text": "Je regarde."},
                                               {"type": "tool_use", "name": "Bash", "input": {}}]}, timestamp="2026-10-31T19:00:05Z"),
    ent(type="user", message={"content": [{"type": "tool_result", "content": "SORTIE BRUTE"}]}),
    ent(type="assistant", isSidechain=True, message={"content": [{"type": "text", "text": "SOUS-AGENT"}]}),
    ent(type="user", isMeta=True, message={"content": [{"type": "text", "text": "SKILL CHARGÉ"}]}),
    ent(type="assistant", message={"content": [{"type": "text", "text": "Question : A ou B ?"}]}, timestamp="2026-10-31T19:01:00Z"),
    ent(type="user", message={"content": "B, merci<system-reminder>RAPPEL</system-reminder>"}, timestamp="2026-10-31T19:02:00Z"),
    ent(type="user", message={"content": "<command-name>/compact</command-name>"}),
    ent(type="user", message={"content": [{"type": "text", "text": "[Request interrupted by user]"}]}),
    ent(type="assistant", message={"content": [{"type": "text", "text": "fin " + "z" * 15000}]}, timestamp="2026-10-31T19:03:00Z"),
    ent(type="user", message={"content": R.ENTETE + "t1, m1). Ce message ne vaut PAS accord de fusion.] oui vas-y"}, timestamp="2026-10-31T19:04:00Z"),
    ent(type="user", message={"content": [{"type": "image", "source": {}}, {"type": "text", "text": "regarde"}]}, timestamp="2026-10-31T19:05:00Z"),
]
os.makedirs(f"{d}/.claude/projects/autre")
open(f"{d}/.claude/projects/autre/{sid}.jsonl", "w").write("\n".join(lignes) + "\n")
R.HOME, R.TRANSCRIPTS = d, f"{d}/.claude/projects/-home-ludorl82-tmp"
R.console = lambda *a, entree=None, verifie=True: subprocess.run(list(a), capture_output=True, text=True)
dernier, ech = R.resume(R.lit_transcript(sid))
de = [m["de"] for m in ech]
verifie("transcript hors de ~/tmp trouvé, tours dans l'ordre", de == ["consigne", "claude", "ludo", "claude", "appli", "ludo"])
verifie("outils, sous-agent, skill, commande, interruption sautés",
        not any(x in json.dumps(ech, ensure_ascii=False) for x in ("SORTIE", "SOUS-AGENT", "SKILL", "compact", "interrupted", "RAPPEL")))
verifie("textes de Claude d'un même tour réunis", ech[1]["texte"] == "Je regarde.\n\nQuestion : A ou B ?")
verifie("entête du relais retirée", ech[4]["texte"] == "oui vas-y")
verifie("image signalée", ech[5]["texte"] == "regarde\n[image]")
verifie("long message de Claude : la fin, tronquée", ech[3]["texte"].startswith("…") and len(ech[3]["texte"]) <= R.ECHANGES_MESSAGE + 1)
verifie("dernier = dernier texte de Claude", dernier.endswith("zzz") and len(dernier) <= R.DERNIER_MAX + 1)
verifie("dernier message long gardé presque en entier", len(dernier) > 10000)
cav = R.caviarde("clé sk-abcdefghijklmnop1234, Authorization: Bearer abcdefgh12345, ghp_abcdefghijklmnopqrstuvwx, password=hunter2hunter2, " + "0123456789abcdef" * 3)
verifie("secrets caviardés", "sk-" not in cav and "abcdefgh12345" not in cav and "ghp_" not in cav and "hunter2" not in cav and "0123456789abcdef" not in cav)
verifie("chemins, UUID et prose intacts", R.caviarde("/home/x/tmp/labo-mcp/server.py 00000000-0000-0000-0000-000000000000 le token configuration") == "/home/x/tmp/labo-mcp/server.py 00000000-0000-0000-0000-000000000000 le token configuration")
R.ECHANGES_TOURS = 2
verifie("ECHANGES_TOURS borne les tours", [m["de"] for m in R.resume(R.lit_transcript(sid))[1]] == ["appli", "ludo"])
R.ECHANGES_TOURS, R.ECHANGES_TOTAL = 10, 900
verifie("ECHANGES_TOTAL borne la taille", sum(len(m["texte"]) for m in R.resume(R.lit_transcript(sid))[1]) <= 900)
verifie("session inconnue : rien", R.resume(R.lit_transcript("1" * 8 + "-0000-0000-0000-" + "1" * 12)) == ("", []))
print(f"{passe} ok, {rate} échec(s)")
sys.exit(1 if rate else 0)
PY
