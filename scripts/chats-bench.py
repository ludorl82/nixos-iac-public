#!/usr/bin/env python3
"""Replays night-chats.py's judgement on Ludo's gold set, WITHOUT WRITING ANYTHING.

    chats-bench.py <labo-clone> [<output.tsv>]

The gold set: labo nuit/or-chats.tsv (one conversation per line, Ludo's label: publiable,
non or sensible). For each one, the bench takes from the clone's git history the LAST
version before judgement (header `resume: non`), judges it with the code and prompts of
night-chats.py (the same local model, bob), and compares:

  - sensible  = no exchange kept;
  - publiable = some exchanges kept and the model says publishable;
  - non       = the rest.

Rerun before any PR that changes a prompt of night-chats.py. The score is optimistic as
long as the prompts were written while looking at these same conversations: adding to the
gold set the new conversations Ludo labels is the real measure.

Output: one line per conversation (file, Ludo, bench, kept, dropped) in <output.tsv> if
given, then the tally on stdout. The conversations' text is never shown.
~900 exchanges for the first 50: count about an hour on bob.
"""
import importlib.util
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("night_chats", os.path.join(HERE, "night-chats.py"))
nc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nc)


def git(clone, *a):
    return subprocess.run(["git", "-C", clone, *a], capture_output=True, text=True).stdout


def before_judgement(clone, name):
    """The last version of the file whose header says `resume: non`, or None."""
    for h in git(clone, "log", "--format=%H", "--", f"conversations/{name}").split():
        t = git(clone, "show", f"{h}:conversations/{name}")
        if t and nc.header(t).get("resume") == "non":
            return t
    return None


def main():
    if len(sys.argv) not in (2, 3):
        print(__doc__, file=sys.stderr)
        return 2
    clone = sys.argv[1]
    output = open(sys.argv[2], "w") if len(sys.argv) == 3 else None
    denylist = nc.load_denylist(os.path.join(clone, "public-denylist.txt"))
    gold = {}
    for l in open(os.path.join(clone, "nuit/or-chats.tsv"), encoding="utf-8"):
        if l.strip() and not l.startswith("#"):
            c = l.rstrip("\n").split("\t")
            gold[c[0]] = c[1]
    agree = wrong = missed = failures = 0
    for name in sorted(gold):
        t = before_judgement(clone, name)
        if t is None:
            failures += 1
            nc.log(f"{name}: no version from before judgement")
            continue
        r = nc.judge(t, denylist)
        if r is None:
            failures += 1
            nc.log(f"{name}: no usable verdict")
            continue
        # The counts come from the French `raison:` line night-chats.py writes.
        g = int(re.search(r"(\d+) échange\(s\) gardé", r[0]).group(1))
        e = int(re.search(r"(\d+) écarté", r[0]).group(1))
        bench = "sensible" if g == 0 else ("publiable" if r[1] == "publiable" else "non")
        ludo = gold[name]
        agree += bench == ludo
        wrong += bench == "publiable" and ludo != "publiable"
        missed += ludo == "sensible" and bench != "sensible"
        if output:
            output.write(f"{name}\t{ludo}\t{bench}\t{g}\t{e}\n")
            output.flush()
        nc.log(f"{name}: Ludo {ludo}, bench {bench}")
    n = len(gold)
    print(f"agreement {agree}/{n} ; wrongly publishable {wrong} ; sensitive missed {missed} ; failures {failures}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
