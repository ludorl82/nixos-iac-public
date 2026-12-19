#!/usr/bin/env python3
"""claude.ai chats deposited by chat_deposer: the night's summary and verdict.

Reads labo/conversations/*.md (a clone given as argument) and, for each conversation
NOT YET JUDGED (header `resume: non`, not `sensible: oui`, not modified for MIN_AGE
seconds: it may still be in progress):

  1. judges EACH EXCHANGE (one turn of Ludo's and Claude's answer): a conversation named
     after the date covers several things, and a single private passage must not get the
     rest thrown away. An exchange that is sensitive or hits a guard goes under
     « ## Écartés »: it stays in the (private) repo but is never read again by the model
     that summarizes, nor published. An exchange that carries a marker (« ### <n> · <HH:MM> »,
     chat_deposer since 2026-12) gets its verdict right under it: « > nuit : gardé » or
     « > nuit : écarté — <reason> »;
  2. writes a summary of the KEPT exchanges ONLY (« ## Résumé »);
  3. sets `publiable: oui|non` (oui if kept exchanges remain AND the model says so),
     `jugement: nuit`, `raison:` and `resume: oui`.

The file format is French and parsed by others (labo-mcp's chat_deposer and
chat_publiable, the labodeludo.dev snapshot scripts/console/instantane.mjs, chats-bench.py):
header keys and values, section titles, verdict lines and the `raison:` text stay French.

Judging is NOT publishing: `publiable: oui` puts nothing online. Publishing is a separate
step, with its own guards and Ludo's PR.

THE MODEL IS LOCAL, always (bob, qwen4): these conversations can touch the private life of
Ludo and his family; they do not go to a third party. No hosted fallback. Model unreachable
= nothing written, exit code 1.

WHEN IN DOUBT, NO, exchange by exchange: an exchange is kept only if the guards find
nothing (the labo's private denylist, patterns for secrets, addresses, emails) AND the
model does not call it sensitive; an unreadable answer drops it. A `sensible: oui` file
(set by hand) is never read nor judged. Only unjudged files are touched: what Ludo set by
hand (or through chat_publiable) is never changed.

Usage: night-chats.py <labo-clone> <public-denylist.txt>
Output: one summary line on stdout, details on stderr (no chat content).
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

# bob's OpenAI API (/v1/chat/completions) since 2026-12-10, no longer /api/chat: the same
# route serves Ollama today and llama.cpp tomorrow (qwen4 moving to 256k). Neither
# keep_alive nor num_ctx: Ollama ignores them on /v1 (OLLAMA_KEEP_ALIVE=-1 and
# OLLAMA_CONTEXT_LENGTH on bob do the job), llama.cpp does not know them.
# reasoning_effort "none" turns thinking off on both engines (« off » is understood only
# by llama.cpp, think:false only by Ollama's native API).
BASE = os.environ.get("BOB_V1", "http://192.0.2.129:11434/v1")
MODEL = os.environ.get("BOB_MODEL", "qwen4")
NUM_PREDICT = 900
TIMEOUT = 300
MIN_AGE = int(os.environ.get("CHATS_MIN_AGE", "7200"))
MAX_TEXT = 45_000
MAX_SUMMARY = 4000

# Both prompts come from Ludo's gold set (labo nuit/or-chats.tsv, 50 conversations labelled
# on 2026-12-10): 24/50 agreement with the old ones, 44/50 with these (chats-bench.py).
# To Ludo, « publiable » means ON THE BLOG'S TOPIC, not « nothing private »; work is
# sensitive. Changing a prompt = rerun chats-bench.py before the PR.
PROMPT = """You read selected exchanges between Ludo and Claude (claude.ai app), for a private journal. Each one has already been checked one by one: do not judge whether they are sensitive, only write the summary and say whether they are on the blog's topic.
Answer ONLY with a JSON object:
{"summary": "...", "publishable": true|false, "reason": "..."}

- summary: IN FRENCH, 3 to 10 sentences, in the third person: the topic, what was decided or understood, what is left to do. No password, token or number.
- publishable: true if the exchanges are ON THE TOPIC of the labodeludo.dev blog, which tells the story of Ludo's lab:
  - the lab itself (k3s, NixOS, network, pfSense, Home Assistant, Bob, the night sessions, Cronicle, the repos);
  - AI and models (Claude, Claude Code, Qwen, costs, GPUs, scheduled tasks, MCP servers);
  - the tools and sites Ludo builds, automation;
  - hardware for the lab or for talking to the AI (graphics cards, headphones, microphones).
  The names of the lab's machines, PR, session or task numbers and costs are NOT private: they do not make an exchange unpublishable.
  false if the topic is elsewhere: video games, cooking, house and DIY, restaurants and outings, cars, sports, personal purchases.
  When the conversation mixes both, the main topic decides.
- reason: one sentence, IN FRENCH, without quoting the exchanges.

Exchanges:
"""

PROMPT_EXCHANGE = """You read ONE exchange (Ludo's words and Claude's answer) from a conversation in the claude.ai app. You only say whether it is SENSITIVE, that is, whether it must stay out of any reading, even a private one.
Answer ONLY with a JSON object: {"sensitive": true|false}

sensitive: true if the exchange touches:
- the health of Ludo or of someone close (illness, symptoms, medication, care, medical devices);
- his finances (taxes, notices of assessment, insurance, salary, bank);
- his family or people close to him, named or not (« papa », a first name, the children);
- his work: his employer, his clients, or resources that are not in the lab (a bucket, an account, a signed URL belonging to someone else);
- intimacy.
false for everything else, even personal: the lab and its machines, computing, AI, games, cooking, the house, purchases, outings, sports.
When in doubt between health, finances, family or work and something else: true.

Exchange:
"""

SECRETS = re.compile(
    r"(?i)\b(pass(?:word|wd)?|mot de passe|secret|token|jeton|api[_-]?key|nip|pin|cvv)\s*[:=]\s*\S+"
    r"|\b(gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|sk-[A-Za-z0-9_-]{20,}|AKIA[A-Z0-9]{16})\b")
# The labels are written into the French conversation files (« écarté — garde « <label> » »).
GENERIC = [
    ("adresse IP", re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")),
    ("adresse IPv6", re.compile(r"\b(?:[0-9a-f]{1,4}:){3,7}[0-9a-f]{1,4}\b", re.I)),
    ("courriel", re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.-]+\b")),
    ("adresse MAC", re.compile(r"\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b", re.I)),
    ("numéro de téléphone", re.compile(r"\b\(?\d{3}\)?[ .-]\d{3}[ .-]\d{4}\b")),
]


def log(m):
    print(m, file=sys.stderr)


def header(text):
    m = re.match(r"---\n(.*?)\n---\n", text, re.S)
    if not m:
        return {}
    d = {}
    for l in m.group(1).splitlines():
        if ":" in l:
            k, v = l.split(":", 1)
            d[k.strip()] = v.strip()
    return d


def set_key(text, key, value):
    """Sets (or adds) one header key; nothing else moves."""
    m = re.match(r"---\n(.*?)\n---\n", text, re.S)
    lines = m.group(1).splitlines()
    line = f"{key}: {value}"
    for i, l in enumerate(lines):
        if l.split(":", 1)[0].strip() == key:
            lines[i] = line
            break
    else:
        lines.append(line)
    return "---\n" + "\n".join(lines) + "\n---\n" + text[m.end():]


# The denylist is written for JavaScript (u flag): \p{L} and \p{N} work there, not in Python.
# Explicit ranges, a little narrower than Unicode: inside a negative (?<![\p{L}\p{N}]) that
# matches more often, so it refuses more, never less. Any other \p{...} stays an error (fail closed).
PROPERTIES = {"L": "A-Za-zÀ-ÖØ-öø-ɏͰ-ϿЀ-ӿ", "N": "0-9"}


def translate(pattern):
    out, inside, i = [], False, 0
    while i < len(pattern):
        c = pattern[i]
        if c == "\\" and pattern[i + 1:i + 2] == "p" and pattern[i + 2:i + 3] == "{":
            end = pattern.index("}", i)
            span = PROPERTIES.get(pattern[i + 3:end])
            if span is None:
                raise re.error(f"unknown property {pattern[i:end + 1]}")
            out.append(span if inside else f"[{span}]")
            i = end + 1
            continue
        if c == "\\":
            out.append(pattern[i:i + 2])
            i += 2
            continue
        if c == "[" and not inside:
            inside = True
        elif c == "]" and inside:
            inside = False
        out.append(c)
        i += 1
    return "".join(out)


def load_denylist(path):
    out = []
    for l in open(path, encoding="utf-8"):
        l = l.strip()
        if not l or l.startswith("#") or "|" not in l:
            continue
        label, pattern = (x.strip() for x in l.split("|", 1))
        flags = re.I
        if re.search(r"\[u\]\s*$", label):   # « label [u] »: case matters
            label, flags = re.sub(r"\s*\[u\]\s*$", "", label), 0
        try:
            out.append((label, re.compile(translate(pattern), flags)))
        except re.error:
            # French on purpose: the last stderr line becomes the Kuma alert.
            raise SystemExit(f"liste noire : motif illisible pour « {label} »")
    if not out:
        raise SystemExit("liste noire vide ou illisible : pas de jugement moins gardé")
    return out


def guard(text, denylist):
    """Label of the first guard hit, or None (never the passage itself)."""
    for label, pattern in denylist:
        if pattern.search(text):
            return label
    for label, pattern in GENERIC:
        if pattern.search(text):
            return label
    if SECRETS.search(text):
        return "secret"
    return None


def call(prompt, text, valid, tries=2):
    body = json.dumps({"model": MODEL, "stream": False, "reasoning_effort": "none",
                       "response_format": {"type": "json_object"},
                       "messages": [{"role": "user", "content": prompt + text[:MAX_TEXT]}],
                       "max_tokens": NUM_PREDICT, "temperature": 0.2}).encode()
    for _ in range(tries):
        req = urllib.request.Request(BASE + "/chat/completions", data=body,
                                     headers={"content-type": "application/json"})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
            answer = json.load(r)["choices"][0]["message"]["content"] or ""
        try:
            d = json.loads(answer)
        except json.JSONDecodeError:
            m = re.search(r"\{.*\}", answer, re.S)
            d = json.loads(m.group(0)) if m else None
        if isinstance(d, dict) and valid(d):
            return d
    return None


def ask(text):
    return call(PROMPT, text, lambda d: isinstance(d.get("summary"), str) and d["summary"].strip()
                and isinstance(d.get("publishable"), bool))


def ask_exchange(text):
    return call(PROMPT_EXCHANGE, text, lambda d: isinstance(d.get("sensitive"), bool))


def age(clone, path):
    t = subprocess.run(["git", "-C", clone, "log", "-1", "--format=%ct", "--", path],
                       capture_output=True, text=True).stdout.strip()
    return time.time() - int(t) if t else 0


def one_line(s, n=200):
    return " ".join(str(s or "").replace("---", "—").split())[:n]


HEADER = re.compile(r"---\n.*?\n---\n", re.S)
T_EXCHANGES = re.compile(r"(?m)^## Échanges[^\n]*\n")
T_DROPPED = re.compile(r"(?m)^## Écartés[^\n]*\n")


# One marker per exchange, written by chat_deposer since 2026-12: « ### <n> · <HH:MM> », then,
# under it, the verdict (« > nuit : gardé », « > nuit : écarté — sensible », « > dépôt : sensible »).
# They are not words spoken: neither the guards nor the model read them (words()), and the site's
# snapshot strips them too (labodeludo.dev scripts/console/instantane.mjs).
MARKER = re.compile(r"^### \d+ · \d{2}:\d{2}\s*$")
VERDICT = re.compile(r"^> (?:nuit|dépôt) : ")
SPEAKER = re.compile(r"^(?:Ludo|Claude)(?: \(vocal\))? :")


def exchanges(text):
    """The exchanges of a section. With markers (since 2026-12): from one marker to the next,
    everything in between. Without markers (before): an exchange starts at each « Ludo : », and
    text before any spoken line stands alone."""
    groups, marked = [], False   # marked: the current group started with a marker
    for line in text.split("\n"):
        if MARKER.match(line):
            groups.append([line]); marked = True
        elif groups and marked:
            groups[-1].append(line)
        elif line.startswith("Ludo") and SPEAKER.match(line):
            groups.append([line])
        elif groups:
            groups[-1].append(line)
        elif line.strip():
            groups.append([line])
    return [g for g in ("\n".join(x).strip("\n") for x in groups) if g.strip()]


def words(exchange):
    """The exchange without its marker or verdict: what the guards and the model read."""
    return "\n".join(l for l in exchange.split("\n") if not MARKER.match(l) and not VERDICT.match(l)).strip("\n")


def with_verdict(exchange, verdict):
    """Writes « > nuit : <verdict> » under the marker (replacing one from an earlier night); an
    exchange without a marker stays as it is."""
    lines = exchange.split("\n")
    if not MARKER.match(lines[0]):
        return exchange
    rest = [l for l in lines[1:] if not l.startswith("> nuit : ")]
    return "\n".join([lines[0], f"> nuit : {verdict}"] + rest)


def judge(text, denylist):
    """(new text, 'publiable'|'non') or None if the model gave nothing usable."""
    head_m = HEADER.match(text)
    body = text[head_m.end():]
    m = T_EXCHANGES.search(body)
    if not m:
        return None
    after = body[m.end():]
    dm = T_DROPPED.search(after)
    to_judge, earlier = (after[:dm.start()], after[dm.end():]) if dm else (after, "")
    kept, dropped = [], []
    # The verdict texts below are written into the French conversation files: they stay French.
    for g in exchanges(to_judge):
        p = words(g)
        if (q := guard(p, denylist)) is not None:   # a guard hit: dropped, without even asking the model
            dropped.append(with_verdict(g, f"écarté — garde « {q} »"))
            continue
        d = ask_exchange(p)
        if d is None:
            dropped.append(with_verdict(g, "écarté — réponse illisible du modèle"))
        elif d["sensitive"]:
            dropped.append(with_verdict(g, "écarté — sensible"))
        else:
            kept.append(with_verdict(g, "gardé"))
    summary, publishable, reason = None, False, "aucun échange gardé"
    if kept:
        d = ask("\n\n".join(words(g) for g in kept))
        if d is None:
            return None
        # Sensitivity was already judged exchange by exchange: here, only the summary and publishable.
        summary = d["summary"].strip()[:MAX_SUMMARY]
        if (g := guard(summary, denylist)) is not None:   # a summary that hits a guard is not written
            log(f"  summary dropped, guard « {g} »")
            return None
        publishable = d["publishable"]
        reason = one_line(d.get("reason"))
        if guard(reason, denylist):
            reason = ""
    # chats-bench.py parses « <n> échange(s) gardé » and « <n> écarté » out of this line.
    reason = " ; ".join(x for x in (f"{len(kept)} échange(s) gardé(s), {len(dropped)} écarté(s)", reason) if x)
    out = ""
    if summary:
        out += f"## Résumé\n\n{summary}\n\n"
    out += "## Échanges\n\n" + "\n\n".join(kept) + "\n"
    not_kept = [x for x in (earlier.strip("\n"), "\n\n".join(dropped)) if x]
    if not_kept:
        out += "\n## Écartés\n\n" + "\n\n".join(not_kept) + "\n"
    t = text[:head_m.end()] + "\n" + out
    for k, v in (("resume", "oui"), ("publiable", "oui" if publishable else "non"), ("jugement", "nuit"),
                 ("raison", reason)):
        t = set_key(t, k, v)
    return t, "publiable" if publishable else "non"


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    clone, denylist_file = sys.argv[1], sys.argv[2]
    denylist = load_denylist(denylist_file)
    folder = os.path.join(clone, "conversations")
    if not os.path.isdir(folder):
        print("nothing to judge (no conversations/ folder)")
        return 0
    # The keys make up the « bilan » line, which night-chats.sh sends to Kuma: French on purpose.
    tally = {"publiable": 0, "non": 0, "trop récentes": 0, "échecs": 0}
    written = []
    for name in sorted(os.listdir(folder)):
        if not re.fullmatch(r"\d{4}-\d{2}-\d{2}-\d{4}-[a-z0-9-]+\.md", name):
            continue
        path = os.path.join(folder, name)
        text = open(path, encoding="utf-8").read()
        h = header(text)
        if h.get("resume") != "non" or h.get("sensible", "non").lower() in ("oui", "yes", "true"):
            continue
        if age(clone, f"conversations/{name}") < MIN_AGE:
            tally["trop récentes"] += 1
            continue
        try:
            r = judge(text, denylist)
        except (OSError, ValueError, KeyError) as ex:
            log(f"{name}: model unreachable or unreadable ({type(ex).__name__}) — nothing written")
            print("modèle injoignable", file=sys.stderr)   # French on purpose: the Kuma alert reason
            return 1
        if r is None:
            log(f"{name}: no usable verdict, left as it is")
            tally["échecs"] += 1
            continue
        new, verdict = r
        open(path, "w", encoding="utf-8").write(new)
        written.append(f"conversations/{name}")
        tally[verdict] += 1
        log(f"{name}: {verdict}")
    for p in written:
        print("WROTE " + p)
    print("bilan : " + ", ".join(f"{v} {k}" for k, v in tally.items() if v) if any(tally.values()) else "bilan : rien à juger")
    return 1 if tally["échecs"] else 0


if __name__ == "__main__":
    sys.exit(main())
