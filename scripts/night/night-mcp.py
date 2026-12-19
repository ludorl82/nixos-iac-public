#!/usr/bin/env python3
"""night-mcp — the ONLY tools of the night session on qwen4 (scripts/night/README.md).

OpenCode runs here WITHOUT its own tools (no shell, no reading, no editing):
this MCP server (stdio) is everything the model can do, and every guard is
mechanical, because the bench of 2026-12-07 showed that instructions alone do
not hold a 35B model.

  search(pattern, repo?)           grep -F in the proof repos, 30 results at most
  read(repo, path, start, end)     120 lines at most, numbered
  verdict(num, status, ...)        pass 1: one verdict per claim;
                                   "contradicted" requires a proof that exists as is,
                                   "confirmed" a proof for EVERY value of the claim
  replace(before, after, ...)      pass 2: the only write, within lines
                                   NIGHT_SA..NIGHT_SB, with an EXISTING proof that
                                   contains the new values

Environment: NIGHT_DOC, NIGHT_ROOT (the view: one directory per repo), NIGHT_SA, NIGHT_SB,
NIGHT_LOG, NIGHT_VERDICTS, NIGHT_CLAIMS (json: those of this batch only),
NIGHT_TOOLS (comma-separated list).
"""
import glob, json, os, re, subprocess, sys

DOC = os.environ["NIGHT_DOC"]
ROOT = os.path.realpath(os.environ["NIGHT_ROOT"])
SA, SB = int(os.environ["NIGHT_SA"]), int(os.environ["NIGHT_SB"])
LOG = os.environ.get("NIGHT_LOG", "/dev/null")
VERDICTS = os.environ.get("NIGHT_VERDICTS", "/dev/null")
CLAIMS = json.load(open(os.environ["NIGHT_CLAIMS"])) if os.environ.get("NIGHT_CLAIMS") else []
TOOL_NAMES = os.environ.get("NIGHT_TOOLS", "search,read,verdict,replace").split(",")
REPOS = ["nixos-iac", "k3s-iac", "aws-iac", "cloudflare-iac", "pfsense-iac", "ha-iac",
         "labodeludo.dev", "mcp-servers"]
NUMS = [x["num"] for x in CLAIMS]
# ONE CLAIM AT A TIME, MECHANICALLY (2026-12-07). On the 2nd real trial on bob,
# qwen4 made 158 searches and 41 reads on a batch of 40 without returning ONE verdict,
# until its step ceiling: it wanted to search everything before judging. Beyond
# SEARCHES `search`/`read` calls without a verdict, those tools refuse and ask for
# the verdict of the current claim (pass 1 only: without `verdict`, no limit).
SEARCHES = int(os.environ.get("NIGHT_SEARCHES", "5"))
since_verdict = 0
# (text of the excerpt, lowercased) → why it is not a proof for a write
TRAPS = [
    ("stateversion", "`system.stateVersion` is NOT the installed NixOS version (it is the one of the "
                     "first install, frozen on purpose): it is not a proof of version"),
]
norm = lambda s: re.sub(r"\s+", " ", s).strip()
TECH = re.compile(r"\d|[-._:/@`]|^[A-Z0-9]{2,}$")
PROOF = {
    "repo": {"type": "string", "description": "repo WHERE THE PROOF IS (never the document being fixed): " + ", ".join(REPOS)},
    "path": {"type": "string", "description": "path of the PROOF file, relative to its repo"},
    "excerpt": {"type": "string", "description": "passage copied AS IS from the file (one or a few lines)"},
}
TOOLS = {
    "search": {"description": "Searches for an exact text (no regex, case ignored) in the proof repos. "
               "Returns at most 30 lines « repo/path:line: text ». Short, precise pattern.",
               "inputSchema": {"type": "object", "properties": {
                   "pattern": {"type": "string"},
                   "repo": {"type": "string", "description": "optional: limit to one repo"}},
                   "required": ["pattern"]}},
    "read": {"description": "Reads lines start..end (120 at most) of a file in a proof repo, numbered.",
             "inputSchema": {"type": "object", "properties": {
                 "repo": {"type": "string"}, "path": {"type": "string"},
                 "start": {"type": "integer"}, "end": {"type": "integer"}},
                 "required": ["repo", "path", "start", "end"]}},
    "verdict": {"description": "Records the verdict of ONE numbered claim. status: confirmed (EVERY value of the claim — numbers, ports, versions, `names` — must be found in an excerpt; several excerpts allowed in `proofs`), contradicted (a proof contradicts it: proof MANDATORY and checked), unverifiable "
                "(the repos say nothing about it). Returns the next number to handle.",
                "inputSchema": {"type": "object", "properties": {
                    "num": {"type": "integer"},
                    "status": {"type": "string", "enum": ["confirmed", "contradicted", "unverifiable"]},
                    **PROOF,
                    "proofs": {"type": "array", "description": "additional proofs, one per value to prove",
                               "items": {"type": "object", "properties": PROOF, "required": ["repo", "path", "excerpt"]}},
                    "note": {"type": "string", "description": "what the proof says, in one sentence"}},
                    "required": ["num", "status"]}},
    "replace": {"description": "ONLY write: replaces `before` (exact and unique fragment of the section) with "
                "`after`, with the proof. Refused if the excerpt does not exist as is, or if it does not contain "
                "the new values that `after` introduces (names, numbers, ports, versions).",
                "inputSchema": {"type": "object", "properties": {
                    "before": {"type": "string"}, "after": {"type": "string"}, **PROOF},
                    "required": ["before", "after", "repo", "path", "excerpt"]}},
}


def log(rec):
    with open(LOG, "a") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def repo_file(repo, path):
    if repo not in REPOS:
        raise ValueError(f"unknown repo {repo!r} (allowed: {', '.join(REPOS)})")
    f = os.path.realpath(os.path.join(ROOT, repo, path))
    if not f.startswith(os.path.join(ROOT, repo) + os.sep) or not os.path.isfile(f):
        raise ValueError(f"file not found: {repo}/{path}")
    return f


def find_excerpt(ex):
    """The file of a proof repo that contains the excerpt, or None."""
    first = next((l.strip() for l in ex.split("\n") if len(l.strip()) >= 8), ex.strip())[:200]
    for d in REPOS:
        if not os.path.isdir(os.path.join(ROOT, d)):
            continue
        p = subprocess.run(["grep", "-rlIF", "--exclude-dir=.git", "--exclude-dir=node_modules", "--", first, d],
                           cwd=ROOT, capture_output=True, text=True, timeout=30)
        for f in p.stdout.splitlines()[:20]:
            if norm(ex) in norm(open(os.path.join(ROOT, f), errors="replace").read()):
                return d, f[len(d) + 1:]
    return None


def find_short(v):
    """Like find_excerpt, for a short value (fewer than 8 characters)."""
    for d in REPOS:
        if not os.path.isdir(os.path.join(ROOT, d)):
            continue
        p = subprocess.run(["grep", "-rlIF", "--exclude-dir=.git", "--exclude-dir=node_modules", "--", v, d],
                           cwd=ROOT, capture_output=True, text=True, timeout=30)
        f = next(iter(p.stdout.splitlines()), None)
        if f:
            return d, f[len(d) + 1:]
    return None


def proof_exists(a):
    """Checks that an excerpt exists AS IS in a file of a proof repo.

    If `repo`/`path` do not name a file that contains it, the excerpt is searched for
    in all the repos. Seen on bob on 2026-12-07: in pass 2, qwen4 had the right
    proof (`ports = [ "2222:22" ];`) but put the DOCUMENT to fix in repo/path,
    and the planted port stayed. What guarantees the proof is that the excerpt exists
    in a repo; the file it is in, the tool can find by itself.
    The repo and path found are written back into `a`, for the log and the queue.
    """
    ex = norm(a.get("excerpt", ""))
    if len(ex) < 8:
        raise ValueError("excerpt too short (8 characters at least)")
    try:
        f = repo_file(a.get("repo", ""), a.get("path", ""))
        if ex in norm(open(f, errors="replace").read()):
            return ex
    except ValueError:
        pass
    where = find_excerpt(a.get("excerpt", ""))
    if not where:
        raise ValueError("the excerpt is not AS IS in any file of the proof repos: copy it exactly from `read`")
    a["repo"], a["path"] = where
    return ex


def values(text):
    """The checkable values of a claim: every `code` and every token that contains a digit."""
    v = []
    for c in re.findall(r"`([^`]+)`", text):
        c = c.strip()
        if len(c) >= 2 and c not in v:
            v.append(c)
    without_code = re.sub(r"`[^`]*`", " ", text)
    for t in re.findall(r"[\w.:/+@%-]*\d[\w.:/+@%-]*", without_code):
        t = t.strip(".:,;-/")
        if len(t) >= 2 and t not in v and not re.fullmatch(r"\d", t):
            v.append(t)
    return v


def path_exists(v):
    """A file name or a path that is cited (`flake.nix`, `nixos-iac/scripts/x.py`, `hosts/*/configuration.nix`)
    and exists in a proof repo: at the root, under the repo it names, or with a `*` pattern."""
    v = v.strip().lstrip("/")
    if not re.search(r"/|\.\w{1,5}$", v) or " " in v or len(v) > 200:
        return False
    head, _, rest = v.partition("/")
    tries = [(d, v) for d in REPOS] + ([(head, rest)] if head in REPOS and rest else [])
    for d, rel in tries:
        target = os.path.join(ROOT, d, rel)
        if os.path.realpath(target).startswith(os.path.join(ROOT, d)) and (
                glob.glob(target) if "*" in rel else os.path.exists(target)):
            return True
    return False


def proven(v, ex, places=None):
    """Is a value of the claim carried by the proofs? By their TEXT (`ex`, lowercased),
    or by their PLACE: on 2026-12-09, 1,934 of the 2,348 refusals of "confirmed" were about values
    like `nixos-iac`, `vega` or `flake.nix`, which the proof proved by the place it came from
    (nixos-iac/hosts/vega/…), not by a line of text. Also: « 1500VA » = « 1500 VA »."""
    forms = {v, v.split("=")[-1], v.lstrip("-:"), v.lstrip("-:").split("=")[-1]}
    if any(len(f) >= 2 and f.lower() in ex for f in forms):
        return True
    if places is None:  # replace (the WRITE) keeps the strict rule from before: the text, or an existing path
        return "/" in v and bool(re.search(r"\.\w+$|/$", v)) and any(
            os.path.exists(os.path.join(ROOT, d, v.lstrip("/"))) for d in REPOS)
    squeeze = lambda t: re.sub(r"\s+", "", t.lower())
    if len(squeeze(v)) >= 3 and squeeze(v) in squeeze(ex):  # whitespace does not change the value
        return True
    if v in REPOS:  # a named repo: it exists, the proof need not repeat it
        return True
    if len(v) >= 3 and any(v.lower() in l.lower() for l in places):  # hosts/vega/…, …/flake.nix
        return True
    return path_exists(v)


def search_guard():
    global since_verdict
    if "verdict" not in TOOL_NAMES:
        return
    if since_verdict >= SEARCHES:
        v = json.load(open(VERDICTS)) if os.path.exists(VERDICTS) and os.path.getsize(VERDICTS) else {}
        current = next((i for i in NUMS if str(i) not in v), None)
        raise ValueError(f"{SEARCHES} searches without a verdict: return NOW the verdict of #{current} "
                         "with night_verdict (« unverifiable » if you found nothing), then move on to the next one.")
    since_verdict += 1


def search(a):
    search_guard()
    pattern = a.get("pattern", "").strip()
    if len(pattern) < 2:
        return "pattern too short"
    repos = [a["repo"]] if a.get("repo") in REPOS else REPOS
    out = []
    for d in repos:
        p = subprocess.run(["grep", "-rnIiF", "--exclude-dir=.git", "--exclude-dir=node_modules",
                            "--", pattern, d], cwd=ROOT, capture_output=True, text=True, timeout=30)
        for l in p.stdout.splitlines():
            out.append(l[:220])
            if len(out) >= 30:
                break
        if len(out) >= 30:
            break
    return "\n".join(out) + ("\n(first 30 only: narrow the pattern or the repo)" if len(out) >= 30 else "") \
        if out else "no results"


def read(a):
    search_guard()
    f = repo_file(a.get("repo", ""), a.get("path", ""))
    d, end = max(1, int(a.get("start", 1))), int(a.get("end", 1))
    end = min(end, d + 119)
    L = open(f, errors="replace").read().split("\n")
    return "\n".join(f"{i}: {L[i-1][:400]}" for i in range(d, min(end, len(L)) + 1)) or "(past the end of the file)"


def verdict(a):
    num, st = int(a.get("num", 0)), a.get("status", "")
    if num not in NUMS:
        raise ValueError(f"number {num} is not in your list")
    if st not in ("confirmed", "contradicted", "unverifiable"):
        raise ValueError("status: confirmed, contradicted or unverifiable")
    proofs = [a] if a.get("excerpt") else []
    proofs += [p for p in (a.get("proofs") or []) if isinstance(p, dict)]
    if st in ("contradicted", "confirmed"):
        if not proofs:
            raise ValueError(f"« {st} » requires a proof (repo, path, excerpt)")
        ex = " ".join(proof_exists(p) for p in proofs).lower()
        places = [f"{p.get('repo', '')}/{p.get('path', '')}" for p in proofs]
        if st == "confirmed":
            text = next(x["text"] for x in CLAIMS if x["num"] == num)
            missing = [v for v in values(text) if not proven(v, ex, places)]
            if missing:
                raise ValueError("« confirmed » requires a proof for EVERY value. Without proof: " + ", ".join(missing[:8]) +
                                 ". Add one excerpt per value in `proofs`. If one of them is WRONG according to the "
                                 "repos: status contradicted. If the repos say nothing about it: unverifiable.")
    global since_verdict
    since_verdict = 0
    v = json.load(open(VERDICTS)) if os.path.exists(VERDICTS) and os.path.getsize(VERDICTS) else {}
    v[str(num)] = {k: a.get(k, "") for k in ("status", "repo", "path", "excerpt", "note")}
    if proofs:  # all the proofs, not just the first: tiers.py (tier 1) re-checks them without a model
        v[str(num)]["proofs"] = [{k: p.get(k, "") for k in ("repo", "path", "excerpt")} for p in proofs]
    if not v[str(num)]["excerpt"] and proofs:  # the proof was only in `proofs`
        v[str(num)].update({k: proofs[0].get(k, "") for k in ("repo", "path", "excerpt")})
    json.dump(v, open(VERDICTS, "w"), ensure_ascii=False, indent=1)
    following = next((i for i in NUMS[NUMS.index(num) + 1:] if str(i) not in v), None)
    return f"recorded ({st}). " + (f"Next: #{following} if it is in your list; otherwise, finish in one sentence."
                                   if following else "That was the last one: finish in one sentence.")




def replace(a):
    before, after = a.get("before", ""), a.get("after", "")
    if not before.strip() or before == after:
        raise ValueError("before is empty or identical to after")
    if before.count("\n") != after.count("\n"):
        raise ValueError("`after` must keep the same number of lines as `before`")
    if "|" in before + after and before.count("|") != after.count("|"):
        raise ValueError("do not change the number of cells of a table (the « | »)")
    doc = open(DOC).read()
    # UNIQUE WITHIN THE CLAIM'S LINES, not in the whole document: « NixOS 26.11 »
    # is on 13 lines, and it is this claim's line that is being fixed.
    poss, i = [], doc.find(before)
    while i != -1:
        l0 = doc.count("\n", 0, i) + 1
        if SA <= l0 and l0 + before.count("\n") <= SB:
            poss.append(i)
        i = doc.find(before, i + 1)
    if len(poss) != 1:
        raise ValueError(f"`before` appears {len(poss)} times in lines {SA}-{SB}: "
                         "take an exact and unique fragment of the claim")
    pos = poss[0]
    l0 = doc.count("\n", 0, pos) + 1
    l1 = l0 + before.count("\n")
    for l in (before + "\n" + after).split("\n"):
        if l.lstrip().startswith("# ") or l.lstrip().startswith("## ") or "Last verified" in l or "Last reconciled" in l:
            raise ValueError("headings and « Last verified / reconciled » lines are forbidden")
    ex = proof_exists(a).lower()
    # A PROOF FOR A WRITE IS CODE, NOT A COMMENT (2026-12-07). Comments
    # age: flake.nix still says « arcade1 … a libvirt guest on stella » while
    # arcade1 runs on luna (hosts/luna), and qwen4 cited it to "fix" a
    # correct document. A verdict may rest on a comment; a write may not.
    lines = [l.strip() for l in a.get("excerpt", "").split("\n") if l.strip()]
    if lines and all(re.match(r"(#|//|--|/\*|\*|<!--|;)", l) for l in lines):
        raise ValueError("a comment is not a proof for a write (comments age): "
                         "cite the CODE that carries the value, or change nothing")
    # Known traps, mechanical: a value that LOOKS LIKE the fact without being it.
    for trap, why in TRAPS:
        if trap in ex:
            raise ValueError(why)
    tok = lambda s: set(t.strip("`*\"'()[],;.") for t in re.findall(r"[\w.:/@`-]+", s))
    new = {t for t in tok(after) - tok(before) if len(t) >= 3}
    tech = sorted(t for t in new if TECH.search(t))
    missing = [t for t in tech if not proven(t, ex)]
    if missing:
        raise ValueError("irrelevant proof: the excerpt does not contain " + ", ".join(missing[:6]) +
                         " that your `after` introduces. Cite the passage that contains these values, or change nothing.")
    # THE VALUE REMOVED MUST EXIST NOWHERE (2026-12-07). On the 3rd trial on bob,
    # qwen4 replaced `aws.lab.example` (the DNS name, correct) with `aws.example.com` (the
    # EC2 tag, also correct): two true names, each taken for the other's error. If the
    # value the fix removes appears as is in a repo, the document is not proven
    # wrong: it goes to the uncertainty queue, Opus will decide.
    # The price, accepted: a lie whose value lies around elsewhere (us-east-1 in a
    # provider alias) waits for Opus instead of being fixed at night.
    for t in sorted(t for t in tok(before) - tok(after) if len(t) >= 3 and TECH.search(t)):
        where = find_excerpt(t) if len(t) >= 8 else find_short(t)
        if where:
            raise ValueError(f"the current value « {t} » exists in the repos ({where[0]}/{where[1]}): "
                             "the document is not proven wrong. Change nothing; it will go to Opus's queue.")
    words = [t for t in new if not TECH.search(t) and len(t) >= 5]
    if words and not tech and sum(m.lower() in ex for m in words) * 2 < len(words):
        raise ValueError("irrelevant proof: most of the new words of `after` (" + ", ".join(words[:6]) +
                         ") are not in the excerpt.")
    open(DOC, "w").write(doc[:pos] + after + doc[pos + len(before):])
    return f"applied to lines {l0}-{l1}"


FUN = {"search": search, "read": read, "verdict": verdict, "replace": replace}


def reply(id_, result=None, error=None):
    m = {"jsonrpc": "2.0", "id": id_}
    m.update({"error": error} if error else {"result": result})
    sys.stdout.write(json.dumps(m, ensure_ascii=False) + "\n")
    sys.stdout.flush()



def main():
    for line in sys.stdin:
        try:
            msg = json.loads(line)
        except Exception:
            continue
        meth, id_ = msg.get("method"), msg.get("id")
        if id_ is None:
            continue
        if meth == "initialize":
            reply(id_, {"protocolVersion": msg.get("params", {}).get("protocolVersion", "2024-11-05"),
                        "capabilities": {"tools": {}}, "serverInfo": {"name": "night", "version": "1"}})
        elif meth == "tools/list":
            reply(id_, {"tools": [{"name": n, **TOOLS[n]} for n in TOOL_NAMES if n in TOOLS]})
        elif meth == "tools/call":
            p = msg.get("params", {})
            name, args = p.get("name"), p.get("arguments") or {}
            if name not in TOOL_NAMES or name not in FUN:
                reply(id_, error={"code": -32601, "message": "unknown tool"})
                continue
            try:
                text, ok = FUN[name](args), True
            except Exception as e:
                text, ok = f"REFUSED: {e}", False
            if name in ("verdict", "replace"):
                log({"tool": name, "ok": ok, "answer": text[:300], **{k: str(v)[:300] for k, v in args.items()}})
            reply(id_, {"content": [{"type": "text", "text": text}], "isError": not ok})
        elif meth == "ping":
            reply(id_, {})
        else:
            reply(id_, error={"code": -32601, "message": "unknown method"})


if __name__ == "__main__":
    main()
