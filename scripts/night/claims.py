#!/usr/bin/env python3
"""claims.py <doc> <SA> <SB> <out.json>

Splits lines SA..SB (1-indexed) of a document into numbered CLAIMS, the unit the
night session judges one by one (scripts/night/README.md):
  - prose: one sentence, split into clauses if it exceeds 140 characters;
  - table: ONE CELL (the 1st column names the row); a long cell yields one claim
    per sentence, then per clause;
  - diagram (``` block): one non-empty line.
Headings, empty lines, table separators, HTML comments, GENERATED BLOCKS
(`<!-- auto:… -->`, established by a machine) and "Last verified/reconciled" lines
are skipped. The "text" field is ALWAYS an exact excerpt of the document (tested).

Why the cell: on 2026-12-07, a table row of 12 facts judged as one block was
"confirmed" on the single value the model had found (the planted SSH port got
through). A cell carries one value; it is judged alone.

Output: [{"num", "lines", "text" (exact), "seen" (what the model reads)}].
"""
import json, re, sys

doc, SA, SB, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
L = open(doc).read().split("\n")
claims = []
auto = False
SYNTAX = re.compile(r"(end|direction\s+\w+|(flowchart|graph)(\s+\w+)?|classDef\s.*|class\s.*|style\s.*"
                    r"|linkStyle\s.*|%%.*|subgraph\s+\w+)\s*$")


def fragments(t, maxlen=140):
    """Splits a long sentence into clauses, at `; `, ` — `, `: ` and `, ` OUTSIDE parentheses
    and outside `code`, keeping pieces of at least 30 characters. Exact text preserved."""
    if len(t) <= maxlen:
        return [t]
    cuts, depth, code, i = [], 0, False, 0
    while i < len(t):
        ch = t[i]
        # never cut INSIDE an HTML comment: the marker of an inline generated value
        # (`<!-- auto:k3s début : nixos-iac pins.nix … -->`) has a ":" that used to cut
        # the sentence in the middle of the marker (see AUTO_INLINE)
        if t.startswith("<!--", i):
            end = t.find("-->", i)
            if end != -1:
                i = end + 3
                continue
        if ch == "`":
            code = not code
        elif not code and ch in "([":
            depth += 1
        elif not code and ch in ")]":
            depth = max(0, depth - 1)
        elif not code and depth == 0:
            for sep in ("; ", " — ", ": ", ", "):
                if t.startswith(sep, i):
                    cuts.append((i, i + len(sep)))
                    break
        i += 1
    out, start = [], 0
    for a, b in cuts:
        if a - start >= 30 and len(t) - b >= 30:
            out.append(t[start:a]); start = b
    out.append(t[start:])
    return out


# INLINE GENERATED VALUE (2026-12-11): `**k3s <!-- auto:k3s début : … -->1.37.2+k3s1<!-- auto:k3s
# fin sha256=dc7443a9645b -->**`. The model read the markers and "contradicted" the sentence
# because the block's sha256 was not the one of pins.nix. What it reads ("seen") loses the
# markers and keeps the value; the "text" stays the exact excerpt of the document.
AUTO_INLINE = re.compile(r"<!-- auto:[^>]*?-->")


def add(l0, l1, text, seen=None):
    if not text.strip() or "Last verified" in text or "Last reconciled" in text:
        return
    prefix = seen[: len(seen) - len(text)] if seen and seen.endswith(text) else ""
    for f in fragments(text):
        if f.strip():
            v = prefix + f if prefix or not seen else (seen if f == text else f)
            claims.append({"num": len(claims) + 1, "lines": f"{l0}-{l1}" if l1 != l0 else str(l0),
                           "text": f, "seen": AUTO_INLINE.sub("", v)})


cells = lambda l: [c.strip() for c in l.strip().strip("|").split("|")]
i, fence, header, para = SA, None, None, []


def flush_para():
    global para
    if not para:
        return
    l0 = para[0][0]
    raw = "\n".join(t for _, t in para)
    # sentences: cut after . ; ? ! followed by whitespace and a capital letter, a ` or a *
    pos, start = 0, 0
    for m in re.finditer(r"(?<=[.;?!])\s+(?=[A-Z`*(«])", raw):
        piece = raw[start:m.start()]
        if len(piece) >= 25:
            add(l0 + raw.count("\n", 0, start), l0 + raw.count("\n", 0, m.start()), piece)
            start = m.end()
    add(l0 + raw.count("\n", 0, start), para[-1][0], raw[start:])
    para = []


while i <= min(SB, len(L)):
    l = L[i - 1]
    s = l.strip()
    # a GENERATED BLOCK (<!-- auto:… début … --> … <!-- auto:… fin … -->) is established by
    # a machine from its sources (scripts/night/tables.py): nothing to judge
    if s.startswith("<!-- auto:") and " fin " not in s:
        flush_para()
        header, auto = None, True
    elif auto:
        auto = not (s.startswith("<!-- auto:") and " fin " in s)
    elif s.startswith("<!--") and s.endswith("-->"):
        flush_para()
    elif s.startswith("```"):
        flush_para()
        fence = None if fence else (s[3:] or "code")
    elif fence:
        # Mermaid syntax alone (`end`, `direction TB`, `classDef …`) carries no fact:
        # 16 of the 1,554 claims of 2026-12-08, all "unverifiable"
        if s and not SYNTAX.match(s):
            # the view's label stays French: the document is French (recall.py relies on it)
            add(i, i, l, f"[diagramme] {s}")
    elif s.startswith("|"):
        flush_para()
        c = cells(l)
        if all(re.fullmatch(r":?-{2,}:?", x) for x in c if x):
            pass
        elif header is None:
            header = c
        else:
            # one claim per CELL (the 1st column names the row); a long cell
            # (a paragraph) yields one claim per sentence. The text stays exact.
            row = f"{header[0] or '?'} = {c[0]}" if c else "?"
            for h, v in list(zip(header, c))[1:]:
                if not v or v in ("—", "-", "–"):
                    continue
                pieces = [v]
                if len(v) > 160:
                    pieces, start = [], 0
                    for m in re.finditer(r"(?<=[.;])\s+(?=[A-Z`*(«])", v):
                        if m.start() - start >= 25:
                            pieces.append(v[start:m.start()]); start = m.end()
                    pieces.append(v[start:])
                for pc in pieces:
                    if pc.strip():
                        # French label, like "[diagramme]": recall.py selects table cells by "[tableau"
                        add(i, i, pc, f"[tableau, ligne {row}] {h or '?'} : {pc}")
    elif not s or s.startswith("#"):
        flush_para()
        header = None
    elif s.startswith(("- ", "* ", "> ")) or re.match(r"\d+\. ", s):
        flush_para()
        header = None
        para = [(i, l)]
    else:
        header = None
        para.append((i, l))
    i += 1
flush_para()
json.dump(claims, open(out, "w"), ensure_ascii=False, indent=1)
print(len(claims))
