#!/usr/bin/env python3
"""triage.py — what the night writes itself, and what it leaves to Opus.

    triage.py to-fix <sel.json> <verdicts.json>
        → the "contradicted" numbers that are SIMPLE FACTS, one per line: those
          go to pass 2 (correction with proof).

    triage.py uncertain <sel.json> <verdicts.json> <p2-dir> <incertitudes.md> <label> <doc>
        → appends to incertitudes.md every contradiction the night DID NOT write, with
          the reason; prints the number of entries added.

    triage.py neighbours <sel.json> <verdicts.json> <root> <incertitudes.md> <label> <doc> <already-seen>
        → MECHANICAL CHECK, without a model (2026-12-09). For each claim that qwen4
          neither confirmed nor contradicted: a value containing digits that exists in
          NO repo under <root>, while a value of the same shape ONE character away
          does exist there (X15SRA / X11SRA, arcade6 / arcade2), goes to the queue. The
          recall test of 2026-12-09: the 4 planted errors qwen4 missed were all of
          this kind. A value is reported only once (<already-seen>).

The split comes from the bench of 2026-12-07 (qwen4, guided OpenCode): on a simple fact
(a port, a region, a version) the model finds and fixes; on a RELATION (who calls
whom, who listens) it read the right proof and concluded the opposite. A relation
is therefore never written at night: it goes to the queue, which Opus 5.5 settles
once a week (labo/nuit/README.md).

What this script writes into incertitudes.md stays FRENCH, byte for byte: it is a
French document of the labo repo, read by scripts/prompts/night-queue.md
(which names the « Vérification mécanique » entries), night-queue.sh counts its
entries by their `## ` heading, recall.py greps « … » n'existe dans aucun dépôt, and
the tests grep the reasons.
"""
import json, os, re, subprocess, sys
from datetime import date

REPOS = ["nixos-iac", "k3s-iac", "aws-iac", "cloudflare-iac", "pfsense-iac", "ha-iac",
         "labodeludo.dev", "mcp-servers"]
TOKEN = re.compile(r"[A-Za-z0-9][\w.:/-]*\d[\w.:/-]*|\d[\w.:/-]*")
# Values that almost always have a neighbour one character away without it being an
# error: dates, durations and sizes (23s, 128k), hexadecimal, decimals, ranges,
# numbers of fewer than 4 digits. Measured over the nights of 12-08 to 12-09: 16 alerts
# the first time, 6 of them this noise.
NOISE = (r"\d{4}-\d{2}(-\d{2})?(T[\d:]+Z?)?|\d+[a-zA-Z]{1,2}|0x[0-9a-fA-F]+|\d+\.\d+|\d+-\d+|\d{1,3}")
BINARIES = (".png", ".jpg", ".jpeg", ".webp", ".gif", ".pdf", ".ico", ".woff", ".woff2", ".gz", ".zip", ".cast")

# Words that make a claim a RELATION. "on <host>" (where a VM is placed) is NOT one:
# it is a simple fact, whose value (the host's name) must be in the proof, and Ludo
# wants the night to fix a moved VM by itself.
RELATION = re.compile(
    r"\b(dial(s|led|ling)?|listen(s|ing)?|initiat\w*|connects?\s+(to|out)|reach(es|ed)?|"
    r"behind|via|through|proxie[sd]|proxy|forward(s|ed|ing)?|rout(es|ed|ing)|upstream|downstream|"
    r"inbound|outbound|egress|ingress|pull(s|ed)?\s+from|push(es|ed)?\s+to|depends?\s+on)\b"
    r"|→|->|←|<-|↔", re.I)

# The queue's header, written only when the file is empty or missing (French: see above).
HEADER = """# Incertitudes de la nuit

File d'attente PRIVÉE. La session de nuit (qwen4 sur bob, `nixos-iac/scripts/night/`)
n'écrit dans les documents que les faits simples qu'elle prouve. Tout ce qu'elle
juge faux sans pouvoir l'écrire avec certitude arrive ici, avec sa raison.

Opus 5.5 vide cette file une fois par semaine (tâche planifiée de l'appli Claude) :
il vérifie chaque entrée dans les dépôts, corrige le document ou l'écarte, et
retire l'entrée. Un piège trouvé (une lecture fausse qui reviendra) va dans
`nuit/pieges.md`, que la nuit donne au modèle.
"""


def relation(text):
    return bool(RELATION.search(text))


def load(p, default):
    try:
        return json.load(open(p)) if os.path.getsize(p) else default
    except (OSError, ValueError):
        return default


def to_fix(sel, ver):
    claims = {a["num"]: a for a in load(sel, [])}
    v = load(ver, {})
    for k, x in sorted(v.items(), key=lambda kv: int(kv[0])):
        a = claims.get(int(k))
        if a and x.get("status") == "contradicted" and not relation(a["text"]):
            print(k)


def uncertain(sel, ver, p2, output, label, doc):
    claims = {a["num"]: a for a in load(sel, [])}
    v = load(ver, {})
    existing = open(output).read() if os.path.exists(output) else ""
    additions = []
    for k, x in sorted(v.items(), key=lambda kv: int(kv[0])):
        a = claims.get(int(k))
        if not a or x.get("status") != "contradicted":
            continue
        if relation(a["text"]):
            why = "relation (qui appelle qui, qui écoute, par où ça passe) : jamais écrite la nuit"
        else:
            log = os.path.join(p2, f"{k}.log.jsonl")
            attempts = []
            if os.path.exists(log):
                for l in open(log):
                    try:
                        e = json.loads(l)
                    except ValueError:
                        continue
                    if e.get("tool") == "replace":
                        attempts.append(e)
            if any(e.get("ok") for e in attempts):
                continue  # written: the commit's diff is its trace
            if not attempts and os.environ.get("NIGHT_WRITE", "0") != "1":
                why = "écriture coupée la nuit (depuis le 2026-12-08) : à trancher par Opus"
            elif attempts:
                why = "remplacement refusé par les gardes : " + attempts[-1].get("answer", "")[:240]
            else:
                why = "aucun remplacement proposé en passe 2 (le modèle a douté ou a manqué de temps)"
        text = " ".join(a["text"].split())
        if f"« {text} »" in existing:
            continue  # already in the queue, not settled yet
        proof = ""
        if x.get("repo") and x.get("path"):
            proof = f"{x['repo']}/{x['path']} : « {' '.join(str(x.get('excerpt', '')).split())[:300]} »"
        additions.append("\n".join([
            f"## {date.today().isoformat()} · {label} · {doc} l. {a['lines']}",
            f"- Affirmation : « {text} »",
            f"- Verdict de qwen4 : contredit — {' '.join(str(x.get('note', '')).split())[:400]}",
            f"- Preuve citée : {proof or '(aucune)'}",
            f"- Pas écrit parce que : {why}",
        ]))
    if additions:
        os.makedirs(os.path.dirname(output) or ".", exist_ok=True)
        body = existing if existing.strip() else HEADER
        open(output, "w").write(body.rstrip("\n") + "\n\n" + "\n\n".join(additions) + "\n")
    print(len(additions))


def shape(v):
    return len(v), re.sub(r"\d", "#", v)


def vocabulary(root):
    voc = set()
    for d in REPOS:
        base = os.path.join(root, d)
        if not os.path.isdir(base):
            continue
        for dp, dn, fn in os.walk(base):
            dn[:] = [x for x in dn if x not in (".git", "node_modules", "dist", ".astro")]
            for f in fn:
                p = os.path.join(dp, f)
                if f.endswith(BINARIES) or not os.path.isfile(p) or os.path.getsize(p) > 2_000_000:
                    continue
                try:
                    t = open(p, errors="ignore").read()
                except OSError:
                    continue
                voc.update(m.strip(".:,;-/") for m in TOKEN.findall(t))
    by_shape = {}
    for w in voc:
        by_shape.setdefault(shape(w), []).append(w)
    return voc, by_shape


def values(text):
    for m in TOKEN.findall(text):
        v = m.strip(".:,;-/")
        if len(v) < 3 or re.fullmatch(NOISE, v):
            continue
        yield v


def neighbours(sel, ver, root, output, label, doc, seen_f):
    claims = load(sel, [])
    v = load(ver, {})
    targets = [a for a in claims if v.get(str(a["num"]), {}).get("status") not in ("confirmed", "contradicted")]
    already_seen = set(open(seen_f).read().split("\n")) if os.path.exists(seen_f) else set()
    if not targets:
        print(0); return
    voc, by_shape = vocabulary(root)
    existing = open(output).read() if os.path.exists(output) else ""
    additions, new = [], []
    for a in targets:
        found = []
        for val in dict.fromkeys(values(a["text"])):
            if val in voc or val in already_seen or val in new:
                continue
            close = sorted(w for w in by_shape.get(shape(val), []) if sum(x != y for x, y in zip(val, w)) == 1)
            if close:
                found.append((val, close[:3]))
        if not found:
            continue
        text = " ".join(a["text"].split())
        x = v.get(str(a["num"]), {})
        new += [val for val, _ in found]
        what = " ; ".join(f"« {val} » n'existe dans aucun dépôt, mais « {' », « '.join(p)} » oui" for val, p in found)
        additions.append("\n".join([
            f"## {date.today().isoformat()} · {label} · {doc} l. {a['lines']}",
            f"- Affirmation : « {text} »",
            f"- Vérification mécanique (sans modèle) : {what}",
            f"- Verdict de qwen4 : {x.get('status', 'aucun')} — {' '.join(str(x.get('note', '')).split())[:300]}",
            "- Pas écrit parce que : valeur introuvable, à un caractère d'une valeur des dépôts : "
            "faute de frappe ou erreur du document, ou simple homonyme ; à trancher par Opus",
        ]))
    if additions:
        os.makedirs(os.path.dirname(output) or ".", exist_ok=True)
        body = existing if existing.strip() else HEADER
        open(output, "w").write(body.rstrip("\n") + "\n\n" + "\n\n".join(additions) + "\n")
        with open(seen_f, "a") as f:
            f.write("".join(n + "\n" for n in new))
    print(len(additions))


if __name__ == "__main__":
    {"to-fix": to_fix, "uncertain": uncertain, "neighbours": neighbours}[sys.argv[1]](*sys.argv[2:])
