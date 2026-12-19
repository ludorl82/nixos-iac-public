#!/usr/bin/env python3
"""labo-tache-fin — une session Claude Code rend compte d'une tâche confiée de vive voix.

    labo-tache-fin <id> "résumé en deux ou trois phrases, avec les liens des PR"

La tâche vient de l'appli Claude (labo-mcp, confier_a_claude_code) par le
relais de coquille (labo-taches-relais.py), qui a ouvert la session avec
cette commande dans sa consigne. Le résumé va dans la ConfigMap
labo-mcp/labo-taches, où Claude le relit dans l'appli avec
taches_claude_code. Appelée deux fois, la seconde remplace le résumé : une
session qui reprend après une réponse de Ludo peut le mettre à jour.
"""
import json
import re
import subprocess
import sys
from datetime import datetime, timezone

ID = re.compile(r"^t\d{8}-\d{6}-[a-z0-9_-]{4}$")


def kubectl(*args):
    return subprocess.run(["kubectl", "-n", "labo-mcp", *args], capture_output=True, text=True, timeout=30)


def main():
    if len(sys.argv) != 3:
        sys.exit('usage : labo-tache-fin <id> "résumé"')
    tid, resume = sys.argv[1], " ".join(sys.argv[2].split())
    if not ID.match(tid):
        sys.exit(f"labo-tache-fin : identifiant invalide « {tid} »")
    if not resume or len(resume) > 1500:
        sys.exit("labo-tache-fin : le résumé doit faire entre 1 et 1500 caractères")
    # Relire, modifier, remplacer avec resourceVersion : le relais écrit aussi
    # cette entrée (le lien Remote Control), et un patch à l'aveugle l'effaçait.
    for _ in range(5):
        r = kubectl("get", "configmap", "labo-taches", "-o", "json")
        if r.returncode != 0:
            sys.exit(f"labo-tache-fin : file illisible : {r.stderr.strip()[:200]}")
        cm = json.loads(r.stdout)
        data = cm.get("data") or {}
        if tid not in data:
            sys.exit(f"labo-tache-fin : aucune tâche {tid}")
        tache = json.loads(data[tid])
        tache.update(etat="terminee", resume=resume,
                     fin=datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds"))
        tache.pop("erreur", None)
        data[tid] = json.dumps(tache, ensure_ascii=False)
        r = subprocess.run(["kubectl", "replace", "-f", "-"], input=json.dumps(cm, ensure_ascii=False),
                           capture_output=True, text=True, timeout=30)
        if r.returncode == 0:
            break
        if "Conflict" not in r.stderr and "modified" not in r.stderr:
            sys.exit(f"labo-tache-fin : écriture ratée : {r.stderr.strip()[:200]}")
    else:
        sys.exit("labo-tache-fin : cinq conflits d'écriture de suite")
    print(f"Tâche {tid} marquée terminée ; Ludo verra le résumé dans l'appli Claude.")


if __name__ == "__main__":
    main()
