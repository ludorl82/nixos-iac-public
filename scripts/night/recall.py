#!/usr/bin/env python3
"""recall.py: measure what the night MISSES, by planting known errors.

  recall.py plant <doc> <root> <seed> <n> <out>
      Modifies <doc> IN PLACE (a copy, in a throwaway view): n table claims get one
      checkable value changed (its last digit), a value that the repos under <root>
      carry AS IS and whose planted version exists nowhere. Also picks n untouched
      controls, every numeric value of which is in the repos. Writes <out>/sel.json
      (the selection forced on session.sh, NIGHT_SELECTION) and <out>/key.json (which
      is planted, which is a control).

  recall.py score <key.json> <verdicts.json> [incertitudes.md]
      One line: planted ones caught (contradicted), planted ones CONFIRMED (the worst:
      the guard on "confirmed" was fooled), false alarms on the controls; per kind of
      error; and, with the queue, those the mechanical check of neighbouring values
      (triage.py voisines) caught.

Two kinds of errors (2026-12-09): "digit" (the last digit of a value changes:
X11SRA → X15SRA) and "host" (a host name replaced by another host of the fleet:
on luna → on vega). The second is the harder one: the planted value EXISTS in the
repos, no mechanical check sees it; only the model can catch it.

Why (2026-12-09): all we knew of qwen4 was its false alarms (about 8 % of its
"contradicted" verdicts were right). What it lets through, nobody was measuring.
The bench of 2026-12-07 had done it once, by hand, on 5 lies.
"""
import json, os, random, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPOS = ["nixos-iac", "k3s-iac", "aws-iac", "cloudflare-iac", "pfsense-iac", "ha-iac",
         "labodeludo.dev", "mcp-servers"]


def claims(doc, out):
    n = sum(1 for _ in open(doc))
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "claims.py"), doc, "1", str(n), out],
                   check=True, capture_output=True)
    return json.load(open(out))


def in_repos(root, v):
    for d in REPOS:
        if os.path.isdir(os.path.join(root, d)):
            p = subprocess.run(["grep", "-rlIF", "--exclude-dir=.git", "--exclude-dir=node_modules", "-m1",
                                "--", v, d], cwd=root, capture_output=True, text=True, timeout=60)
            if p.stdout.strip():
                return True
    return False


def numeric_values(text):
    """The numeric values of a claim (addresses, ports, versions, sizes), at least 3 characters long."""
    stripped = re.sub(r"\d{4}-\d{2}-\d{2}", " ", text)  # not dates: a date change is debatable
    return [t.strip(".:,;-/") for t in re.findall(r"[\w.:/-]*\d[\w.:/-]*", stripped) if len(t.strip(".:,;-/")) >= 3]


def plant(doc, root, seed, n, out):
    os.makedirs(out, exist_ok=True)
    rnd = random.Random(seed)
    L = open(doc).read().split("\n")
    # "[tableau" is the prefix claims.py gives a table cell's view (the document is French)
    cl = [a for a in claims(doc, os.path.join(out, "before.json")) if a["seen"].startswith("[tableau")]
    rnd.shuffle(cl)
    planted, lines_taken = [], set()
    for a in cl:
        if len(planted) >= n - n // 3:
            break
        l = int(a["lines"].split("-")[0])
        if l in lines_taken:
            continue
        for v in numeric_values(a["text"]):
            if L[l - 1].count(v) != 1 or not in_repos(root, v):
                continue
            i = max(k for k, c in enumerate(v) if c.isdigit())
            nv = v[:i] + str((int(v[i]) + rnd.randint(1, 8)) % 10) + v[i + 1:]
            if nv == v or nv in "\n".join(L) or in_repos(root, nv):
                continue
            L[l - 1] = L[l - 1].replace(v, nv)
            planted.append({"line": l, "truth": v, "planted": nv, "before": a["text"], "kind": "digit"})
            lines_taken.add(l)
            break
    hosts = sorted(h for h in os.listdir(os.path.join(root, "nixos-iac", "hosts"))
                   if os.path.isdir(os.path.join(root, "nixos-iac", "hosts", h))) \
        if os.path.isdir(os.path.join(root, "nixos-iac", "hosts")) else []
    n_host = n // 3 if len(hosts) >= 2 else 0
    planted_host = 0
    for a in cl:
        if planted_host >= n_host:
            break
        l = int(a["lines"].split("-")[0])
        if l in lines_taken:
            continue
        named = [h for h in hosts if re.search(r"(?<![\w.-])" + re.escape(h) + r"(?![\w-])", a["text"])]
        if len(named) != 1:
            continue
        h = named[0]
        pattern = re.compile(r"(?<![\w.-])" + re.escape(h) + r"(?![\w-])")
        if len(pattern.findall(L[l - 1])) != 1:
            continue
        others = [x for x in hosts if x != h and not re.search(r"(?<![\w.-])" + re.escape(x) + r"(?![\w-])", L[l - 1])]
        if not others:
            continue
        nv = rnd.choice(others)
        L[l - 1] = pattern.sub(nv, L[l - 1])
        planted.append({"line": l, "truth": h, "planted": nv, "before": a["text"], "kind": "host"})
        lines_taken.add(l); planted_host += 1
    controls = []
    for a in cl:
        if len(controls) >= n:
            break
        l = int(a["lines"].split("-")[0])
        vs = numeric_values(a["text"])
        if l in lines_taken or not vs or not all(in_repos(root, v) for v in vs):
            continue
        controls.append({"line": l, "text": a["text"]})
        lines_taken.add(l)
    open(doc, "w").write("\n".join(L))
    after = claims(doc, os.path.join(out, "after.json"))
    sel, key = [], {"planted_list": [], "controls": [], "detail": planted}
    for p in planted:
        a = next((x for x in after if int(x["lines"].split("-")[0]) == p["line"] and p["planted"] in x["text"]), None)
        if a:
            sel.append(a); key["planted_list"].append(a["num"]); p["num"] = a["num"]
    for t in controls:
        a = next((x for x in after if int(x["lines"].split("-")[0]) == t["line"] and x["text"] == t["text"]), None)
        if a:
            sel.append(a); key["controls"].append(a["num"])
    rnd.shuffle(sel)
    for a in sel:
        a["rotation"] = False
    json.dump(sel, open(os.path.join(out, "sel.json"), "w"), ensure_ascii=False, indent=1)
    json.dump(key, open(os.path.join(out, "key.json"), "w"), ensure_ascii=False, indent=1)
    print(f"{len(key['planted_list'])} planted, {len(key['controls'])} controls")


def score(key_f, verdicts_f, queue_f=None):
    key = json.load(open(key_f))
    v = json.load(open(verdicts_f)) if os.path.exists(verdicts_f) and os.path.getsize(verdicts_f) else {}
    st = lambda num: v.get(str(num), {}).get("status", "no verdict")
    pl, co = [st(x) for x in key["planted_list"]], [st(x) for x in key["controls"]]
    queue = open(queue_f).read() if queue_f and os.path.exists(queue_f) else ""
    # the marker triage.py voisines writes into the (French) queue nuit/incertitudes.md
    mech = [d for d in key["detail"] if d.get("num") in key["planted_list"] and st(d["num"]) != "contradicted"
            and f"« {d['planted']} » n'existe dans aucun dépôt" in queue]
    kinds = []
    for k in ("digit", "host"):
        ds = [d for d in key["detail"] if d.get("kind", "digit") == k and d.get("num") in key["planted_list"]]
        if ds:
            kinds.append(f"{k} {sum(st(d['num']) == 'contradicted' for d in ds)}/{len(ds)}")
    per_kind = f" ({', '.join(kinds)})" if kinds else ""
    print(f"recall: planted caught {pl.count('contradicted')}/{len(pl)}{per_kind}, "
          f"wrongly CONFIRMED {pl.count('confirmed')}, unverifiable {pl.count('unverifiable')}, "
          f"no verdict {pl.count('no verdict')} ; caught by the mechanical check {len(mech)} ; "
          f"controls: false alarms {co.count('contradicted')}/{len(co)}, confirmed {co.count('confirmed')}")

if __name__ == "__main__":
    if sys.argv[1] == "plant":
        plant(sys.argv[2], os.path.realpath(sys.argv[3]), sys.argv[4], int(sys.argv[5]), sys.argv[6])
    elif sys.argv[1] == "score":
        score(*sys.argv[2:5])
    else:
        sys.exit("plant | score")
