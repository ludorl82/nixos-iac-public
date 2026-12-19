#!/usr/bin/env python3
"""labo-conso-claude — où Ludo en est de ses limites Claude, et ce que Claude Code a consommé.

    labo-conso-claude [resume]       les limites (5 h, semaine) et la fenêtre en cours
    labo-conso-claude jours [n]      les n derniers jours (défaut 7)
    labo-conso-claude semaines [n]   les n dernières fenêtres de 7 jours (défaut 4)
    labo-conso-claude sessions [n]   les n sessions les plus chères des 7 derniers jours (défaut 10)

Deux sources, parce qu'aucune ne dit tout (Ludo, 2026-10-28) :
  * les LIMITES, celles que /usage montre dans Claude Code : le pourcentage
    de la fenêtre de 5 h et de la semaine, l'heure de la remise à zéro et la
    part de Claude Code, des chats et du reste. C'est le point d'accès que
    Claude Code lui-même appelle (api.anthropic.com/api/oauth/usage), NON
    DOCUMENTÉ : il peut changer sans avis, et alors il ne reste que ccusage.
    Le jeton OAuth de la console est lu ici et ne sort jamais ; on ne le
    renouvelle pas non plus (ce serait faire tourner celui des sessions
    ouvertes), on dit seulement qu'il est échu.
  * le DÉTAIL, de ccusage (épinglé dans modules/console-container.nix) :
    jetons et équivalent en dollars US de l'API, par jour, par fenêtre, par
    session, tirés des journaux de Claude Code de la CONSOLE seulement
    (~/.claude/projects, gardés 30 jours). Le Mac et l'appli n'y sont pas.

« Pro suffirait-il ? » : le forfait vient du profil du compte (côté serveur),
et Pro vaut 1/5 de Max 5x, 1/20 de Max 20x. Quand la semaine en cours a assez de poids (10 % au
moins), les dollars de ccusage divisés par la part de Claude Code dans le
pourcentage donnent ce que vaut une semaine entière du forfait en équivalent
API ; les semaines passées s'y comparent. Une estimation, et biaisée vers le
bas si le Mac a beaucoup codé (sa part compte dans le pourcentage, pas dans
les journaux d'ici).

Lecture seule. labo-mcp l'appelle par sa clé à commande forcée
(labo-lire-distant, mot « conso-claude ») : l'outil claude_conso de l'appli.
"""
import glob
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

ICI = ZoneInfo("America/Montreal")
CCUSAGE = os.environ.get("LABO_CCUSAGE", os.path.expanduser("~/.local/bin/ccusage"))
CREDS = os.path.expanduser("~/.claude/.credentials.json")
PROJETS = os.path.expanduser("~/.claude/projects")
# Le point d'accès répond 429 à quelques appels rapprochés (vu 2026-10-28) : la
# dernière réponse est gardée 5 min, et resservie, datée, s'il refuse.
CACHE = os.path.expanduser("~/.cache/labo-conso-claude/usage.json")
# Le forfait vient du PROFIL du compte (côté serveur), pas de .credentials.json :
# subscriptionType y reste celui de la connexion. Le 2026-10-28, il disait
# « pro » pour un compte Max 5x. Gardé 24 h.
PROFIL = os.path.expanduser("~/.cache/labo-conso-claude/profil.json")
# Combien de semaines Pro tiennent dans une semaine de chaque forfait (ce qu'Anthropic
# annonce : Max 5x = 5 fois Pro, Max 20x = 20 fois Pro).
FACTEUR = {"Pro": 1, "Max 5x": 5, "Max 20x": 20}
PARTS = {"claude_code": "Claude Code", "chat": "les chats", "cowork": "Cowork", "other": "le reste"}
FORFAITS = {"pro": "Pro", "max": "Max", "team": "Team", "enterprise": "Enterprise",
            "claude_pro": "Pro", "claude_max": "Max", "claude_team": "Team", "claude_enterprise": "Enterprise"}


def nom_forfait(typ, tier):
    nom = FORFAITS.get(typ or "", typ or "inconnu")
    return nom + (" 20x" if "20x" in (tier or "") else " 5x" if "5x" in (tier or "") else "")


def appel(chemin, c):
    req = urllib.request.Request("https://api.anthropic.com" + chemin, headers={
        "Authorization": "Bearer " + c["accessToken"], "anthropic-beta": "oauth-2025-04-20"})
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)


def garde_ecrit(chemin, obj):
    try:
        os.makedirs(os.path.dirname(chemin), exist_ok=True)
        with open(chemin + ".tmp", "w") as f:
            json.dump(obj, f)
        os.replace(chemin + ".tmp", chemin)
    except OSError:
        pass


def forfait_du_compte(c):
    """Le forfait selon le serveur ; celui de .credentials.json en dernier recours."""
    try:
        if time.time() - os.path.getmtime(PROFIL) < 86400:
            o = json.load(open(PROFIL))
            return nom_forfait(o["organization_type"], o["rate_limit_tier"])
    except (OSError, ValueError, KeyError):
        pass
    try:
        o = appel("/api/oauth/profile", c)["organization"]
        garde_ecrit(PROFIL, {k: o.get(k) for k in ("organization_type", "rate_limit_tier")})
        return nom_forfait(o["organization_type"], o["rate_limit_tier"])
    except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError):
        return nom_forfait(c.get("subscriptionType"), c.get("rateLimitTier")) + " (selon la connexion locale)"
JOURS = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]
MOIS = ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août", "septembre", "octobre",
        "novembre", "décembre"]


def quand(t):
    t = t.astimezone(ICI)
    return f"{JOURS[t.weekday()]} {t.day} {MOIS[t.month - 1]} à {t.hour} h {t.minute:02d}".replace(" h 00", " h")


def jour(d):
    return f"{JOURS[d.weekday()]} {d.day} {MOIS[d.month - 1]}"


def dollars(x):
    return f"{x:,.0f} $".replace(",", " ") if x >= 10 else f"{x:.2f} $".replace(".", ",")


def jetons(n):
    return f"{n / 1e6:.1f} M".replace(".", ",") if n >= 1e6 else f"{n / 1e3:.0f} k"


def limites():
    """(forfait, réponse du point d'accès) ; la réponse est None avec une raison si elle manque."""
    try:
        c = json.load(open(CREDS))["claudeAiOauth"]
    except (OSError, ValueError, KeyError):
        return None, None, "pas de connexion Claude dans la console (~/.claude/.credentials.json)"
    forfait = forfait_du_compte(c) if c.get("expiresAt", 0) / 1000 > time.time() else \
        nom_forfait(c.get("subscriptionType"), c.get("rateLimitTier")) + " (selon la connexion locale)"
    try:
        age = time.time() - os.path.getmtime(CACHE)
        garde = json.load(open(CACHE))
    except (OSError, ValueError):
        age, garde = None, None
    if garde and age < 300:
        return forfait, garde, None
    if c.get("expiresAt", 0) / 1000 < time.time():
        raison = "le jeton de la console est échu ; il se renouvelle dès qu'une session Claude Code y travaille"
        if garde and age < 6 * 3600:
            garde["_age"] = age
            return forfait, garde, None
        return forfait, None, raison
    try:
        u = appel("/api/oauth/usage", c)
    except (urllib.error.URLError, OSError, ValueError) as e:
        if garde and age < 6 * 3600:
            garde["_age"] = age
            return forfait, garde, None
        return forfait, None, f"Anthropic n'a pas donné les limites ({getattr(e, 'code', None) or e})"
    garde_ecrit(CACHE, u)
    return forfait, u, None


def ccusage(vue, depuis):
    r = subprocess.run([CCUSAGE, "claude", vue, "--json", "--offline", "--timezone", "America/Montreal",
                        "--since", depuis.strftime("%Y%m%d")], capture_output=True, text=True, timeout=120)
    if r.returncode:
        raise RuntimeError(f"ccusage a échoué : {r.stderr.strip()[-300:]}")
    return json.loads(r.stdout)


def par_jour(depuis):
    return {datetime.strptime(d["date"], "%Y-%m-%d").date(): d for d in ccusage("daily", depuis).get("daily", [])}


def depuis_remise(debut):
    """Le coût depuis la remise, à quelques heures près : les blocs de 5 h de ccusage, celui qui
    chevauche la remise au prorata de son activité (les journées, elles, chevauchent de 14 h)."""
    cout = 0.0
    for b in ccusage("blocks", debut.astimezone(ICI).date() - timedelta(days=1)).get("blocks", []):
        if b.get("isGap") or not b.get("costUSD"):
            continue
        a = datetime.fromisoformat(b["startTime"].replace("Z", "+00:00"))
        z = datetime.fromisoformat((b.get("actualEndTime") or b["endTime"]).replace("Z", "+00:00"))
        if a >= debut:
            cout += b["costUSD"]
        elif z > debut:
            cout += b["costUSD"] * (z - debut) / (z - a)
    return cout


def debut_semaine(u):
    """Le début de la fenêtre de 7 jours en cours : la remise moins 7 jours, sinon mardi dernier."""
    try:
        return datetime.fromisoformat(u["seven_day"]["resets_at"]) - timedelta(days=7)
    except (TypeError, KeyError, ValueError):
        t = datetime.now(ICI)
        return (t - timedelta(days=(t.weekday() - 1) % 7)).replace(hour=0, minute=0, second=0, microsecond=0)


def part_code(u):
    for r in ((u or {}).get("seven_day_breakdown") or {}).get("rows") or []:
        if r.get("key") == "claude_code":
            return r.get("percent")
    return None


def valeur_semaine(u, cout_fenetre):
    """L'équivalent API d'une semaine entière du forfait, ou None si la mesure est trop mince."""
    pct, part = ((u or {}).get("seven_day") or {}).get("utilization"), part_code(u)
    if not pct or pct < 10 or not part or cout_fenetre <= 0:
        return None
    return cout_fenetre / (pct / 100 * part / 100)


def resume():
    forfait, u, raison = limites()
    lignes = [f"Forfait : {forfait}." if forfait else "Forfait : inconnu."]
    if u:
        if u.get("_age"):
            lignes.append(f"(Limites lues il y a {u['_age'] / 60:.0f} min : Anthropic refuse un nouvel appel pour l'instant.)")
        for cle, nom in (("five_hour", "Fenêtre de 5 h"), ("seven_day", "Semaine")):
            f = u.get(cle) or {}
            if f.get("utilization") is not None:
                remise = f" ; remise à zéro {quand(datetime.fromisoformat(f['resets_at']))}" if f.get("resets_at") else ""
                lignes.append(f"{nom} : {f['utilization']:.0f} % utilisés{remise}.")
        for l in u.get("limits") or []:
            if l.get("kind") == "weekly_scoped" and l.get("percent"):
                modele = ((l.get("scope") or {}).get("model") or {}).get("display_name") or "un modèle"
                lignes.append(f"Limite propre à {modele} : {l['percent']} % de la semaine.")
        rows = [r for r in (u.get("seven_day_breakdown") or {}).get("rows") or [] if r.get("percent")]
        if rows:
            lignes.append("Part de la semaine : " + ", ".join(f"{PARTS.get(r.get('key'), r.get('display_name'))} {r['percent']} %" for r in rows) + ".")
        x = u.get("extra_usage") or {}
        if x.get("is_enabled"):
            lignes.append(f"Crédits d'appoint : {x.get('used_credits', 0):.2f} sur {x.get('monthly_limit')} {x.get('currency', '')}.")
    else:
        lignes.append(f"Limites indisponibles : {raison}.")
    debut = debut_semaine(u)
    try:
        jours = par_jour(debut.astimezone(ICI).date())
    except (OSError, RuntimeError, ValueError) as e:
        lignes.append(f"Détail de ccusage indisponible : {e}")
        return "\n".join(lignes)
    cout = depuis_remise(debut)
    auj = jours.get(datetime.now(ICI).date())
    lignes.append(f"Claude Code dans la console depuis {'la remise (' + quand(debut) + ')' if u else quand(debut)} : "
                  f"{dollars(cout)} d'équivalent API.")
    lignes.append(f"Aujourd'hui : {dollars(auj['totalCost']) if auj else '0 $'}.")
    v = valeur_semaine(u, cout)
    if v:
        pro = f" ; une semaine de Pro, environ {dollars(v / FACTEUR[forfait])}" if FACTEUR.get(forfait, 1) > 1 else ""
        lignes.append(f"À ce rythme, une semaine entière de {forfait} vaut environ {dollars(v)} d'équivalent API{pro} "
                      "(estimation : la part du Mac n'est pas dans les journaux d'ici).")
    return "\n".join(lignes)


def jours_(n):
    auj = datetime.now(ICI).date()
    jours = par_jour(auj - timedelta(days=n - 1))
    lignes = [f"Claude Code dans la console, les {n} derniers jours (équivalent API) :"]
    for i in range(n - 1, -1, -1):
        d = auj - timedelta(days=i)
        x = jours.get(d)
        lignes.append(f"  {jour(d)} : " + (f"{dollars(x['totalCost'])}, {jetons(x['totalTokens'])} jetons, "
                                         f"{', '.join(m.removeprefix('claude-') for m in x.get('modelsUsed', []))}"
                                         if x else "rien"))
    lignes.append(f"Total : {dollars(sum(x['totalCost'] for x in jours.values()))}.")
    return "\n".join(lignes)


def semaines(n):
    forfait, u, _ = limites()
    debut = debut_semaine(u).astimezone(ICI).date()
    jours = par_jour(debut - timedelta(days=7 * (n - 1)))
    v = valeur_semaine(u, depuis_remise(debut_semaine(u)))
    lignes = [f"Claude Code dans la console, par fenêtre de 7 jours (à la journée près, équivalent API) :"]
    for i in range(n - 1, -1, -1):
        a = debut - timedelta(days=7 * i)
        cout = sum(x["totalCost"] for d, x in jours.items() if a <= d < a + timedelta(days=7))
        estim = ""
        if v:
            estim = f", environ {cout / v * 100:.0f} % d'une semaine {forfait}"
            if FACTEUR.get(forfait, 1) > 1:
                estim += f", {cout / v * 100 * FACTEUR[forfait]:.0f} % d'une semaine Pro"
            estim += " (Claude Code seul)"
        lignes.append(f"  depuis {jour(a)}{' (en cours)' if i == 0 else ''} : {dollars(cout)}{estim}")
    if v:
        lignes.append(f"Repère : une semaine de {forfait} ≈ {dollars(v)}"
                      + (f", Pro ≈ {dollars(v / FACTEUR[forfait])} (1/{FACTEUR[forfait]}, ce qu'Anthropic annonce)"
                         if FACTEUR.get(forfait, 1) > 1 else "") + ", mesuré sur la semaine en cours "
                      "(la part du Mac n'y est pas : l'estimation penche vers le bas).")
    else:
        lignes.append("Pas encore de repère en % du forfait : la semaine en cours n'a pas 10 % d'utilisation.")
    return "\n".join(lignes)


def titre(projet, sid):
    """Le nom de la session (/rename, ou celui donné par la console), sinon le début de son identifiant."""
    nom = sid[:8]
    for f in glob.glob(os.path.join(PROJETS, projet, sid + ".jsonl")):
        r = subprocess.run(["grep", "-F", '"type":"custom-title"', f], capture_output=True, text=True, timeout=20)
        for ligne in r.stdout.splitlines():
            try:
                nom = json.loads(ligne).get("customTitle") or nom
            except ValueError:
                pass
    return nom


def sessions(n):
    s = ccusage("session", datetime.now(ICI).date() - timedelta(days=6)).get("sessions", [])
    s.sort(key=lambda x: -x["totalCost"])
    lignes = [f"Les sessions Claude Code les plus chères de la console, 7 derniers jours (sur {len(s)}) :"]
    for x in s[:n]:
        fin = datetime.fromisoformat(x["lastActivity"].replace("Z", "+00:00"))
        lignes.append(f"  « {titre(x.get('projectPath', ''), x['sessionId'])} », jusqu'à {quand(fin)} : "
                      f"{dollars(x['totalCost'])}, {', '.join(m.removeprefix('claude-') for m in x.get('modelsUsed', []))}")
    return "\n".join(lignes)


def nombre(args, defaut, maxi):
    if not args:
        return defaut
    if len(args) > 1 or not args[0].isdigit() or not 1 <= int(args[0]) <= maxi:
        sys.exit(f"labo-conso-claude : un nombre de 1 à {maxi}, pas « {' '.join(args)} »")
    return int(args[0])


def main():
    vue, args = (sys.argv[1] if len(sys.argv) > 1 else "resume"), sys.argv[2:]
    if vue == "resume" and not args:
        print(resume())
    elif vue == "jours":
        print(jours_(nombre(args, 7, 30)))
    elif vue == "semaines":
        print(semaines(nombre(args, 4, 5)))
    elif vue == "sessions":
        print(sessions(nombre(args, 10, 30)))
    else:
        sys.exit("usage : labo-conso-claude [resume | jours [n] | semaines [n] | sessions [n]]")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
        sys.exit(f"labo-conso-claude : {e}")
