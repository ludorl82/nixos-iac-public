#!/usr/bin/env python3
"""casefile.py <root> <claims.json> <budget-characters> <output.txt>

The CASEFILE of a batch of claims (tier 2 of the night, tiers.py): the excerpts of the proof
repos that talk about THESE claims, numbered the way night_read returns them, under
"=== repo/path (lines a-b of N) ===" headers.

No subject fixed in advance (the prototype of 2026-12-11 took "everything that names bob"):
a batch mixes hosts and services, so the casefile is built from the batch's WORDS.
  1. an inverted index word → files over the proof repos, once per call;
  2. each word of each claim weighs its idf (log N/df); words that are too common
     (present in more than a quarter of the files, and in more than 5) and stopwords weigh nothing;
  3. for EACH claim, its TOP_PER_CLAIM best files: none is forgotten
     in favour of the wordiest ones;
  4. in a selected file: ±WINDOW lines around each line that carries a word of the
     batch, neighbouring ranges merged, at most MAX_LINES lines; a file
     hosts/<x>/… whose <x> is a word of 3 claims or more is given WHOLE (the prototype
     showed it: the host's own file proves the most), up to MAX_WHOLE lines;
  5. the files by decreasing score, up to the budget.
Output: one summary line on stdout.
"""
import json, math, os, re, subprocess, sys

REPOS = ["nixos-iac", "k3s-iac", "aws-iac", "cloudflare-iac", "pfsense-iac", "ha-iac", "mcp-servers"]
IGNORE = re.compile(r"lock|\.json$|(^|/)tests?/|(^|/)test_|\.svg$|\.cast$|\.png$|\.jpe?g$|\.gif$|\.ico$|\.woff2?$"
                    r"|\.pdf$|\.gz$|\.zip$|\.kdbx$|node_modules/|^\.git/")
MAX_BYTES = 400_000       # a bigger file is not a proof file
TOP_PER_CLAIM = 10
RARE = 20
WINDOW = 3
MAX_LINES = 24
MAX_WHOLE = 400
# French AND English stopwords: the claims come from a French document, the repos are English
STOPWORDS = set("""le la les un une des de du et ou en au aux est sont pour par sur dans avec sans que qui ne pas plus
the and for with from that this are not has have its via per all any one two nix nixos modules module scripts default
configuration hosts guests apps base flake readme test tests data config yaml values templates common lib src docs
cp-1 main secrets true false none null note notes only also when then than into over onto each both""".split())
WORD = re.compile(r"[a-z0-9][a-z0-9_.:-]*[a-z0-9]|[a-z0-9]", re.I)


def words(text):
    """The (lowercase) words of a text: the whole forms (`k3s-iac`, `198.18.10.1`) and their pieces."""
    out = set()
    for m in WORD.findall(text.lower()):
        m = m.strip(".:-_")
        if len(m) >= 3:
            out.add(m)
        for p in re.split(r"[-_.:/]", m):
            if len(p) >= 3:
                out.add(p)
    return out


def files(root):
    """[(repo, relative path, lines)] of the text files tracked by git in each proof repo."""
    out = []
    for d in REPOS:
        base = os.path.join(root, d)
        if not os.path.isdir(base):
            continue
        ls = subprocess.run(["git", "-C", base, "ls-files"], capture_output=True, text=True).stdout.splitlines()
        for f in ls:
            if IGNORE.search(f) or (f.endswith(".md") and not f.endswith("README.md")):
                continue
            p = os.path.join(base, f)
            try:
                if os.path.getsize(p) > MAX_BYTES:
                    continue
                L = open(p, errors="replace").read().split("\n")
            except OSError:
                continue
            out.append((d, f, L))
    return out


def build_index(root):
    """(files, index word → files, hash of each file): the basis of `fingerprint`."""
    import hashlib
    fs = files(root)
    index, hashes = {}, []
    for k, (_, _, L) in enumerate(fs):
        txt = "\n".join(L)
        hashes.append(hashlib.sha1(txt.encode(errors="replace")).hexdigest()[:10])
        for w in words(txt):
            index.setdefault(w, set()).add(k)
    return fs, index, hashes


def fingerprint(text, base):
    """The fingerprint of what the repos say about a claim: for each RARE word of the claim
    (in at most RARE files, or in none), the list of its files with the content of each.
    An "unverifiable" verdict (the repos say nothing about it) holds as long as the fingerprint is the same:
    it takes only one file that names one of its words changing, or a new one naming it, for it
    to change and for the claim to be judged again by a model. Cautious on purpose: a neighbouring
    file that changed makes it change without the verdict being wrong."""
    import hashlib
    fs, index, hashes = base
    parts = []
    for w in sorted(words(text)):
        if w in STOPWORDS:
            continue
        ks = index.get(w, ())
        if len(ks) <= RARE:
            parts.append(w + ":" + ",".join(sorted(f"{fs[k][0]}/{fs[k][1]}@{hashes[k]}" for k in ks)))
    return hashlib.sha1("\n".join(parts).encode()).hexdigest()[:16]


def build(root, claims, budget):
    fs = files(root)
    n = len(fs)
    index = {}
    for k, (_, _, L) in enumerate(fs):
        for w in words("\n".join(L)):
            index.setdefault(w, set()).add(k)
    per_claim = [words(a["text"]) for a in claims]
    n_claims = {}
    for ws in per_claim:
        for w in ws:
            n_claims[w] = n_claims.get(w, 0) + 1
    def idf(w):
        df = len(index.get(w, ()))
        return 0.0 if w in STOPWORDS or df == 0 or df > max(n / 4, 5) else math.log(n / df)
    score, wanted = {}, set()
    for ws in per_claim:
        loc = {}
        for w in ws:
            wt = idf(w)
            if wt:
                wanted.add(w)
                for k in index[w]:
                    loc[k] = loc.get(k, 0.0) + wt
        for k, s in sorted(loc.items(), key=lambda x: -x[1])[:TOP_PER_CLAIM]:
            score[k] = score.get(k, 0.0) + s
        # a RARE word (in at most RARE files) names what must be seen: all its files, even if
        # other words of the claim push other files up (n8n: 16 files, including
        # n8n/pvc.yaml, the proof of the host it runs on, lost behind bob's files)
        for w in ws:
            if 0 < len(index.get(w, ())) <= RARE and idf(w):
                for k in index[w]:
                    score[k] = score.get(k, 0.0) + idf(w)
    parts, total, seen = [], 0, 0
    for k, s in sorted(score.items(), key=lambda x: -x[1]):
        d, f, L = fs[k]
        whole = False
        m = re.match(r"hosts/([^/]+)/", f)
        if m and n_claims.get(m.group(1), 0) >= 3 and len(L) <= MAX_WHOLE:
            spans = [(1, len(L))]
            whole = True
        else:
            hits = [i + 1 for i, l in enumerate(L) if any(w in l.lower() for w in wanted if w in index and k in index[w])]
            spans = []
            for h in hits:
                a, b = max(1, h - WINDOW), min(len(L), h + WINDOW)
                if spans and a <= spans[-1][1] + 1:
                    spans[-1] = (spans[-1][0], b)
                else:
                    spans.append((a, b))
            taken, kept = 0, []
            for a, b in spans:
                if taken >= MAX_LINES:
                    break
                b = min(b, a + MAX_LINES - taken - 1)
                kept.append((a, b))
                taken += b - a + 1
            spans = kept
        block = []
        for a, b in spans:
            body = "\n".join(f"{i}: {L[i - 1][:300]}" for i in range(a, b + 1))
            block.append(f"=== {d}/{f} (lines {a}-{b} of {len(L)}) ===\n{body}")
        size = sum(len(x) + 2 for x in block)
        if not block or total + size > budget:
            continue
        parts += block
        total += size
        seen += 1
    return "\n\n".join(parts), seen, len(fs)


if __name__ == "__main__":
    root, claims_f, budget, output = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
    txt, seen, n = build(root, json.load(open(claims_f)), budget)
    open(output, "w").write(txt)
    print(f"casefile: {seen} files of {n}, {len(txt)} characters (~{len(txt) // 3500}k tokens)")
