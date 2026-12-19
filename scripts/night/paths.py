#!/usr/bin/env python3
"""paths.py <repo> <old> <new>

The files changed between two commits of a private repo THAT DESERVE to give
their words to the night's delta (night_words → selection.py, priority 1), one per
line. The others are dropped, and named on stderr with the reason.

Why (2026-12-10). The delta goes before the rotation: a word touched tonight
gets the claims that name it judged first. Yet a good share of the fleet's
commits say nothing the document claims: Renovate and iac-gate bumping an
image tag, a README, a test, flake.lock, a reworded comment.
`frigate/deployment.yaml` going from 0.16.1 to 0.16.2 put at the top all the
claims that name "frigate", and pushed the rotation back by as much. Nothing is
skipped for all that: those claims stay in the rotation, in their turn.

Dropped:
  - by path: README*, CHANGELOG*, LICENSE*, tests (tests/ or test/ directory,
    *-test.sh, *_test.*, test_*), flake.lock, .github/, renovate.json*;
  - by content: a file in which every added or removed line is empty,
    a comment, or an image reference (image:, tag:, newTag:, digest:,
    image = "…") — the version bump a bot makes.

A file added, deleted or renamed keeps its words: its very existence is
a fact the document may claim. When in doubt (unreadable diff,
binary), the file is kept: dropping only means postponing, but
keeping never costs a claim.
"""
import re
import subprocess
import sys

PATHS = re.compile(
    r"(^|/)(readme|changelog|license)[^/]*$"
    r"|(^|/)tests?/"
    r"|(^|/)[^/]*[-_]test\.[^/]+$"
    r"|(^|/)test_[^/]+$"
    r"|(^|/)flake\.lock$"
    r"|^\.github/"
    r"|(^|/)renovate\.json5?$",
    re.I,
)
COMMENT = re.compile(r"^\s*(#|//|;|/\*|<!--)")
IMAGE = re.compile(
    r"""^\s*-?\s*["']?(image|tag|newTag|newName|digest)["']?\s*[:=]"""
    r"""|^\s*([\w"-]+\.)*image\s*=\s*["']""",   # Nix: x.image = "…", image = "…"
    re.I,
)


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], capture_output=True,
                          text=True, check=True).stdout


def noise(repo, old, new, path):
    """True when every changed line of the file is empty, a comment or an image."""
    try:
        d = git(repo, "diff", "-U0", "--no-color", f"{old}..{new}", "--", path)
    except subprocess.CalledProcessError:
        return None
    seen = 0
    for l in d.splitlines():
        if l.startswith(("+++", "---", "@@", "diff ", "index ", "Binary ")):
            if l.startswith("Binary "):
                return None
            continue
        if not l[:1] in ("+", "-"):
            continue
        body = l[1:]
        seen += 1
        if body.strip() and not COMMENT.match(body) and not IMAGE.match(body):
            return None
    if seen == 0:
        return None
    return "image or comment only"


def main(repo, old, new):
    try:
        statuses = git(repo, "diff", "--name-status", "--no-renames", f"{old}..{new}")
    except subprocess.CalledProcessError as e:
        print(f"paths: unreadable diff ({e.stderr.strip()})", file=sys.stderr)
        sys.exit(1)
    for line in statuses.splitlines():
        status, _, path = line.partition("\t")
        if not path:
            continue
        if PATHS.search(path):
            print(f"paths: dropped {path} (path)", file=sys.stderr)
            continue
        if status == "M":
            r = noise(repo, old, new, path)
            if r:
                print(f"paths: dropped {path} ({r})", file=sys.stderr)
                continue
        print(path)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
