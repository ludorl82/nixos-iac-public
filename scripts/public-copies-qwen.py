#!/usr/bin/env python3
"""public-copies-qwen.py <repo> <diff> <acceptes.json> — the nightly review of a public copy.

Decided by Ludo on 2026-12-11: the public copies (publish-snapshots.sh) leave every
night, without him; qwen4 (local, on bob) reviews BEFORE, Opus reviews AFTER, every
week (public-copies-audit.sh). This script is the review before.

It reads the diff between today's public copy and the new sanitized copy
(diff -ruN, produced by public-copies.sh), keeps only the files that have ADDED
lines (a removed line publishes nothing), cuts them into chunks and asks qwen4,
for each one, whether it contains something that must not become public.

CLOSED BY DEFAULT. The repo is refused if:
  - qwen4 flags a passage (unless it is in acceptes.json, see below);
  - qwen4 says "sensitive" without saying where (the whole chunk is flagged);
  - qwen4 does not answer, or not in valid JSON, after two tries;
  - a binary file changed (nobody can review it here).
Only a "nothing sensitive" for EVERY chunk publishes.

acceptes.json: the keys of the passages Opus, at its weekly review, judged harmless
(false alarms). A key = sha256 of repo + file + excerpt. The exact passage no longer
blocks; any other passage of the same file still does.

Output (stdout), an ON-DISK format that keeps its French keys on purpose (it is kept
in ~/.local/state/publication-nuit/refus/, which public-copies-audit.sh and Opus read):
{"depot", "verdict": "publier"|"refuser", "morceaux", "fichiers",
"passages": [{"fichier", "extrait", "raison", "cle"}], "erreur"?}
"raison" and "erreur" end up in the Kuma message, so they are written in French.
Exit: 0 = publish, 1 = refuse (passages), 2 = refuse (error).
"""
import hashlib, json, os, re, sys, urllib.request

BASE = os.environ.get("BOB_V1", "http://bob.lab.example:11434/v1")
MODEL = os.environ.get("PUBLIC_COPIES_MODEL", "qwen4")
MAX = int(os.environ.get("PUBLIC_COPIES_CHUNK", "24000"))   # characters per chunk
TIMEOUT = int(os.environ.get("PUBLIC_COPIES_TIMEOUT", "600"))

PROMPT = """You are reviewing, right before it is published on GitHub (public: anyone will be able to read it, forever), a change in the SANITIZED copy of an infrastructure repository of a home lab. The repository's comments and docs are mostly in French.

What is NORMAL and must pass:
- code, configuration, service names, internal ports, technical comments;
- the names of the lab's machines (bob, luna, stella, vega, nova, robin, coquille, aws, worker1 to worker5, arcade1, arcade2, kiosque, win11…), the ludorl82 account, "Ludo" and his full name "Ludovic Lamarre": public on purpose (but NOT his email addresses);
- values ALREADY sanitized: documentation addresses (192.0.2.x, 198.51.100.x, 203.0.113.x, 198.18.x.x, 2001:db8:…), the domains example.com, lab.example, pub.example.com, family.example, the email alerts@example.com, the MAC 02:00:00:00:00:01, all-zero UUIDs, serial numbers "EXAMPLE_…", "vault-user", "REDACTED";
- the sanitizer's REPLACEMENTS, which are there precisely to hide a real value: user01, user02… (a replaced first name), home-device-NN, player-NN, laptop-NN, "HH h" and "HH:00" (a masked hour), 11111111-… and 0000… (a masked identifier), i-0aaaa…, snap-0aaaa…, alias-exemple, bga-alias@example.com, team-exemple, outils, site-exemple, tools.example, 2-Maison, 100000_asterisk, personal@example.com, family-name.example, Lamaro (the old replacement for the name);
- ordinary configuration choices of a lab (which devices exist, how a call is routed, which service talks to which): this is not personal data;
- the NAME of a secret, of a variable or of a secret file, without its value.

What must NOT become public (look for it in the ADDED lines, those starting with "+"):
1. secret: the VALUE of a password, a token, a private key, an API key;
2. person: the name of a person other than Ludo (family, guests, neighbours), a phone number, a personal email address, a postal address;
3. household life: people's schedules and habits (when the house is empty, bedtimes, absences), who is where;
4. security: a real public IP address, a real private domain the sanitizer let through, an account identifier (customer number, SIP identifier, AWS identifier such as i-…, snap-…, vol-…, sg-…, arn:…), a serial number, an access code, a detail that would help an intrusion;
   careful: a sanitized domain (family.example, example.com…) does not excuse what is BEFORE the @: an email alias that looks like a code ("alias-exemple@…") is a secret;
5. Ludo's health, finances or work.

When in doubt about real personal data or a secret, flag it.

Answer in JSON, and nothing else:
{"sensitive": true or false, "passages": [{"file": "path", "excerpt": "the added line, copied verbatim, without the +", "reason": "category: why — written IN FRENCH"}]}

The change:

"""


def key(repo, file, excerpt):
    norm = re.sub(r"\s+", " ", excerpt).strip()
    t = repo + "\0" + file + "\0" + norm
    return hashlib.sha256(t.encode()).hexdigest()[:16]


def files(diff):
    """[(path, text, n_added, binary)] — one per file of the diff -ruN."""
    out, cur = [], None
    for l in diff.split("\n"):
        # the second Binary form is diff's output in a French locale
        if l.startswith("diff ") or l.startswith("Binary files ") or l.startswith("Les fichiers binaires "):
            if cur:
                out.append(cur)
            cur = None
            if l.startswith("diff "):
                cur = ["", [], 0, False]
            else:
                m = re.search(r" and \S+?-public/(\S+) differ", l) or re.search(r" et \S+?-public/(\S+) sont différents", l)
                out.append([m.group(1) if m else l, l, 0, True])
            continue
        if cur is None:
            continue
        if l.startswith("+++ "):
            path = l[4:].split("\t")[0]
            cur[0] = re.sub(r"^.*?-public/", "", path)
        elif l.startswith("--- "):
            pass
        else:
            cur[1].append(l)
            if l.startswith("+"):
                cur[2] += 1
    if cur:
        out.append(cur)
    return [(c, "\n".join(t) if isinstance(t, list) else t, n, b) for c, t, n, b in out]


def added_lines(chunk):
    """[(file, line without the +)] of a chunk's added lines."""
    out, f = [], "?"
    for l in chunk.split("\n"):
        m = re.match(r"^=== (.+?)(?: \(continued\))? ===$", l)
        if m:
            f = m.group(1)
        elif l.startswith("+") and not l.startswith("+++"):
            out.append((f, l[1:]))
    return out


def anchor(p, added):
    """Ties a passage to the REAL added line it quotes: the key of an accepted false
    alarm must not depend on how qwen4 copies it (it does not always quote the same
    way from one passage to the next, 2026-12-11)."""
    norm = lambda t: re.sub(r"\s+", " ", t).strip()
    e = norm(p["extrait"])
    if len(e) < 6:
        return p
    for f, l in added:
        n = norm(l)
        if n and (e in n or (len(n) >= 6 and n in e)):
            return dict(p, fichier=f, extrait=l.strip())
    return p


def chunks(items):
    """Groups the files into chunks of at most MAX characters; splits a big file."""
    out, buf = [], ""
    for path, text, n, _ in items:
        block = f"=== {path} ===\n{text}\n"
        if len(block) > MAX:
            if buf:
                out.append(buf); buf = ""
            lines, part = block.split("\n"), f"=== {path} (continued) ===\n"
            for l in lines:
                if len(part) + len(l) > MAX:
                    out.append(part); part = f"=== {path} (continued) ===\n"
                part += l[:2000] + "\n"
            out.append(part)
            continue
        if len(buf) + len(block) > MAX:
            out.append(buf); buf = ""
        buf += block
    if buf:
        out.append(buf)
    return out


def ask(text, tries=2):
    body = json.dumps({"model": MODEL, "stream": False, "reasoning_effort": "none",
                       "response_format": {"type": "json_object"},
                       "messages": [{"role": "user", "content": PROMPT + text}],
                       "max_tokens": 4000, "temperature": 0, "seed": 1}).encode()
    for _ in range(tries):
        try:
            req = urllib.request.Request(BASE + "/chat/completions", data=body,
                                         headers={"content-type": "application/json"})
            with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
                rep = json.load(r)["choices"][0]["message"]["content"] or ""
            try:
                d = json.loads(rep)
            except json.JSONDecodeError:
                m = re.search(r"\{.*\}", rep, re.S)
                d = json.loads(m.group(0)) if m else None
            if isinstance(d, dict) and isinstance(d.get("sensitive"), bool) \
               and isinstance(d.get("passages", []), list):
                return d
        except Exception as e:  # network, timeout, JSON: retry once, then refuse
            print(f"public-copies-qwen: try failed: {e}", file=sys.stderr)
    return None


def main():
    repo, diff_path, accepted_path = sys.argv[1:4]
    try:
        accepted = set(json.load(open(accepted_path)))
    except (OSError, ValueError):
        accepted = set()
    items = [i for i in files(open(diff_path, errors="replace").read()) if i[2] > 0 or i[3]]
    res = {"depot": repo, "fichiers": len(items), "morceaux": 0, "passages": []}
    for path, text, _, binary in items:
        if binary:
            p = {"fichier": path, "extrait": "(fichier binaire)", "raison": "binaire : non relu"}
            p["cle"] = key(repo, p["fichier"], p["extrait"])
            if p["cle"] not in accepted:
                res["passages"].append(p)
    texts = [i for i in items if not i[3]]
    blocks = chunks(texts)
    res["morceaux"] = len(blocks)
    for k, block in enumerate(blocks):
        d = ask(block)
        if d is None:
            res.update(verdict="refuser", erreur=f"qwen4 n'a pas rendu de verdict valide (morceau {k + 1}/{len(blocks)})")
            print(json.dumps(res, ensure_ascii=False)); return 2
        ps = [p for p in d.get("passages", []) if isinstance(p, dict)]
        # qwen4's English answer -> the French on-disk keys
        ps = [{"fichier": p.get("file", "?"), "extrait": p.get("excerpt", ""), "raison": p.get("reason", "")} for p in ps]
        if d["sensitive"] and not ps:
            ps = [{"fichier": "(morceau entier)", "extrait": block[:200], "raison": "qwen4 : sensible, sans dire où"}]
        added = added_lines(block)
        for p in ps:
            p = anchor({"fichier": str(p.get("fichier", "?")), "extrait": str(p.get("extrait", "")),
                        "raison": str(p.get("raison", ""))[:300]}, added)
            p["cle"] = key(repo, p["fichier"], p["extrait"])
            p["extrait"] = p["extrait"][:500]
            if p["cle"] not in accepted:
                res["passages"].append(p)
        print(f"public-copies-qwen: {repo} chunk {k + 1}/{len(blocks)}: {len(ps)} passage(s)", file=sys.stderr)
    res["verdict"] = "refuser" if res["passages"] else "publier"
    print(json.dumps(res, ensure_ascii=False))
    return 1 if res["passages"] else 0


if __name__ == "__main__":
    sys.exit(main())
