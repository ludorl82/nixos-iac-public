#!/usr/bin/env bash
# Tests of scripts/night-chats.py without a model: a fake `call` stands in for
# the model. What is tested is the file handling — exchanges cut on their markers
# (« ### <n> · <HH:MM> », written by labo-mcp's chat_deposer since 2026-12), the
# verdict written under each marker, and that neither the guards nor the model
# ever read a marker or a verdict. Files from before the markers stay as they were.
# The fixtures are French because the conversation files are.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
printf 'private name | Zorglub\n' > "$T/denylist.txt"

python3 -I - "$HERE/night-chats.py" "$T/denylist.txt" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("nc", sys.argv[1]); nc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nc)
denylist = nc.load_denylist(sys.argv[2])
seen = []
def call(prompt, text, valid, tries=2):
    seen.append(text)
    if prompt == nc.PROMPT_EXCHANGE:
        return {"sensitive": "santé" in text}
    return {"summary": "Un résumé.", "publishable": True, "reason": "dans le sujet"}
nc.call = call
nc.log = lambda m: None

ok = fail = 0
def check(name, cond):
    global ok, fail
    print(("  ok   " if cond else "  FAIL ") + name); ok += bool(cond); fail += (not cond)

HEAD = "---\nsujet: essai\ndate: 2026-12-10\nsource: claude.ai (texte)\nsensible: non\npubliable: non\nresume: non\n---\n\n"
f = HEAD + """## Échanges

### 1 · 14:00
Ludo : comment va bob?
Claude : bob va bien.

### 2 · 14:05
Ludo : ma santé ce matin
Claude : repose-toi.

### 3 · 14:09
Ludo : parle à Zorglub
Claude : d'accord.

### 4 · 14:12
Ludo : deux paroles
Ludo : de suite
Claude : vu.

## Écartés

### 5 · 14:20
> dépôt : sensible
Ludo : déposé sensible
Claude : ok
"""
new, verdict = nc.judge(f, denylist)
check("kept: the verdict under its marker", "### 1 · 14:00\n> nuit : gardé\nLudo : comment va bob?" in new)
check("sensitive per the model: dropped, with its reason", "### 2 · 14:05\n> nuit : écarté — sensible\nLudo : ma santé" in new)
check("a guard hit: dropped, the guard named", "### 3 · 14:09\n> nuit : écarté — garde « private name »" in new)
check("two « Ludo : » in a row stay in the same exchange",
      "### 4 · 14:12\n> nuit : gardé\nLudo : deux paroles\nLudo : de suite\nClaude : vu." in new)
exch, dropped = new.split("## Échanges", 1)[1].split("## Écartés", 1)
check("dropped ones are under « Écartés », kept ones under « Échanges »",
      "### 2 ·" in dropped and "### 3 ·" in dropped and "### 1 ·" in exch and "### 4 ·" in exch and "### 2 ·" not in exch)
check("one dropped at deposit keeps its deposit verdict, with no night verdict",
      "### 5 · 14:20\n> dépôt : sensible\nLudo : déposé sensible" in new and new.count("> nuit :") == 4)
check("neither marker nor verdict is ever read by the model",
      all("### " not in v and "> nuit" not in v and "> dépôt" not in v for v in seen))
check("one dropped by a guard is never shown to the model", all("Zorglub" not in v for v in seen))
check("the model never sees what was deposited as sensitive", all("déposé sensible" not in v for v in seen))

# judged again (an addition set resume: non back): the verdict is replaced, not doubled
seen.clear()
new2, _ = nc.judge(new.replace("resume: oui", "resume: non"), denylist)
check("judged again: one verdict per exchange", new2.count("### 1 · 14:00\n> nuit : gardé\nLudo") == 1
      and new2.count("> nuit :") == 4)

# before the markers: the file is judged as before, with no verdict written
old = HEAD + "## Échanges\n\nLudo : comment va bob?\nClaude : bien.\n\nLudo : ma santé\nClaude : repose-toi.\n"
n3, _ = nc.judge(old, denylist)
check("no marker: no verdict written", "> nuit" not in n3)
check("no marker: cutting on « Ludo : » still holds",
      "Ludo : ma santé" in n3.split("## Écartés", 1)[1] and "Ludo : comment va bob?" in n3.split("## Écartés", 1)[0])

print(f"\n{ok} passed, {fail} failed")
sys.exit(1 if fail else 0)
PY
