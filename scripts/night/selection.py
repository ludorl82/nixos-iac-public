#!/usr/bin/env python3
"""selection.py <all.json> <doc> <words.txt> <cursor-file> <out.json>

Chooses the claims the night session will judge tonight, in this order:

  0. THE CHANGED LINES of the document since the last pass ("@ligne:<a>-<b>"
     in words.txt), at most MAX_LINES;
  1. THE DELTA: the claims that name a word touched by tonight's commits
     (words.txt, one per line: hosts, apps, changed files). A word is kept
     only if it appears in 1 to MAX_PER_WORD claims: "nix" or "modules" would
     select the whole document, hence nothing.
  2. THE ROTATION: from the cursor on, the other claims in document order.
     One night cannot judge everything (1,300 claims at ~20 s = 7 h); the
     rotation covers the document in a few nights, and it is what replaces the
     old "full pass".

Output: the ordered list [{..., "rotation": bool}]; the driver judges in batches
as long as its time budget holds, then calls `advance` to move the cursor by the
number of rotation claims actually judged.

    selection.py advance <cursor-file> <n-judged> <total>   → "round" if the document
                                                              has been covered entirely
"""
import json, re, sys

MAX_PER_WORD = 60
MAX_LINES = 150
STOPWORDS = {"nix", "nixos", "modules", "module", "scripts", "default", "configuration", "hosts",
             "guests", "apps", "base", "flake", "lock", "readme", "test", "tests", "data", "config",
             "yaml", "json", "values", "templates", "kustomization", "common", "lib", "src", "docs",
             "cp-1", "main", "secrets", "the", "and"}


def advance(cursor, n, total):
    try:
        c = int(open(cursor).read().strip() or 0)
    except (OSError, ValueError):
        c = 0
    c += int(n)
    total = int(total)
    full_round = total > 0 and c >= total
    open(cursor, "w").write(str(c % total if total else 0))
    print("round" if full_round else "")


def main(all_f, doc, words_f, cursor, out):
    claims = json.load(open(all_f))
    try:
        c = int(open(cursor).read().strip() or 0)
    except (OSError, ValueError):
        c = 0
    if claims:
        c %= len(claims)
    words, ranges = set(), []
    try:
        for m in open(words_f).read().split():
            m = m.strip().lower()
            # a changed range of the document: "@ligne:<a>-<b>" (French marker, written by
            # docs-and-drawings.sh)
            if m.startswith("@ligne:"):
                a_, _, b_ = m[7:].partition("-")
                if a_.isdigit() and b_.isdigit():
                    ranges.append((int(a_), int(b_)))
                continue
            if len(m) >= 3 and m not in STOPWORDS and not m.isdigit():
                words.add(m)
    except OSError:
        pass
    # 0. the claims of the document's changed lines, first (at most MAX_LINES:
    #    a 300-line rewrite must not take the whole night from the rotation)
    def lines(a):
        d, _, f = str(a.get("lines", "")).partition("-")
        return (int(d), int(f or d)) if d.isdigit() and (f or d).isdigit() else None
    touched = [a["num"] for a in claims if (l := lines(a)) and any(l[0] <= b and pa <= l[1] for pa, b in ranges)]
    delta, kept = touched[:MAX_LINES], ([f"{len(touched)} changed line(s)"] if touched else [])
    for m in sorted(words):
        pat = re.compile(r"(?<![\w-])" + re.escape(m) + r"(?![\w-])", re.I)
        hits = [a["num"] for a in claims if pat.search(a["seen"])]
        if 1 <= len(hits) <= MAX_PER_WORD:
            kept.append(m)
            delta += hits
    seen = set()
    sel = []
    for a in claims:
        if a["num"] in delta and a["num"] not in seen:
            sel.append({**a, "rotation": False}); seen.add(a["num"])
    for a in claims[c:] + claims[:c]:
        if a["num"] not in seen:
            sel.append({**a, "rotation": True}); seen.add(a["num"])
    json.dump(sel, open(out, "w"), ensure_ascii=False, indent=1)
    print(f"{sum(not x['rotation'] for x in sel)} {len(claims)} {','.join(kept)}")


if __name__ == "__main__":
    if sys.argv[1] == "advance":
        advance(*sys.argv[2:5])
    else:
        main(*sys.argv[1:6])
