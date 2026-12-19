#!/usr/bin/env python3
"""traps.py <pieges.md> <claims.json> [max-chars]: the known traps that
touch THESE claims, as text, at most max-chars characters (default 5000).

Why (2026-12-09): the night gave qwen4 the first 6,000 characters of
labo/nuit/pieges.md. The file was 6,238 long and grows every morning (Opus adds
what it finds to it); the OpenVPN trap (`disabled: ""`) was on line 84 and
qwen4 fell into it again twice that very evening. Here: if the whole file fits, all of it is
given, as before; otherwise, the traps whose terms (between backticks, or
words of 5 letters or more) are found in the batch's claims, the most
related first. A trap unrelated to the batch teaches the model nothing.
"""
import json, re, sys

# French stopwords: the traps file (labo/nuit/pieges.md) is written in French
STOPWORDS = set("""cette celui celle ceux dans depuis entre jamais toujours alors encore aussi
avant après autre autres comme quand lequel laquelle leurs parce pendant seulement même
n'est c'est qu'il qu'on aujourd'hui fichier lecture lectures fausse piège pièges""".split())


def entries(text):
    """The file's « - **…** » entries, each with its continuation lines."""
    out, cur = [], None
    for l in text.split("\n"):
        if l.startswith("- "):
            if cur:
                out.append(cur)
            cur = l
        elif cur is not None and l.startswith("  "):
            cur += "\n" + l
        elif cur is not None:
            out.append(cur); cur = None
    if cur:
        out.append(cur)
    return out


def terms(e):
    code = {t.lower() for t in re.findall(r"`([^`]{2,60})`", e)}
    words = {m.lower() for m in re.findall(r"[\w.:-]{5,}", re.sub(r"`[^`]*`", " ", e))} - STOPWORDS
    return code, words


def select(text, batch, maxc=5000):
    if len(text) <= maxc:
        return text.strip()
    target = " ".join(a.get("text", "") for a in batch).lower()
    scores = []
    for i, e in enumerate(entries(text)):
        code, words = terms(e)
        s = 3 * sum(1 for t in code if t in target) + sum(1 for m in words if re.search(r"(?<!\w)" + re.escape(m) + r"(?!\w)", target))
        if s:
            scores.append((-s, i, e))
    taken, n = [], 0
    for _, i, e in sorted(scores):
        if n + len(e) + 1 > maxc:
            continue
        taken.append((i, e)); n += len(e) + 1
    return "\n".join(e for _, e in sorted(taken))


if __name__ == "__main__":
    t = open(sys.argv[1]).read()
    batch = json.load(open(sys.argv[2]))
    print(select(t, batch, int(sys.argv[3]) if len(sys.argv) > 3 else 5000))
