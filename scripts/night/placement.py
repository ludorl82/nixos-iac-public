#!/usr/bin/env python3
"""Where each VM is tonight, read from the VM hosts, never written by hand.

    placement.py --fleet labo/fleet.json --nixos nixos-iac --out vm-placement.json \
        [--read-cmd labo-lire]

The four X11SRA (bob, luna, stella, vega) are `labo.vmHost`s: a VM moves
between them while it runs (vm-move, modules/vm-host.nix), and the host
shutdown evacuates them on its own. So where a VM is is a MEASUREMENT, like a
Kuma state, and fleet.json no longer says it (2026-12-13): a VM that can move
is `"movable": true` and has no `hostedBy`. Only a VM that holds a card of its
host (arcade1, arcade2: PCI passthrough) keeps a `hostedBy`, because the card
pins it there.

Each night, before the tables, this asks every vmHost (a nixos-iac host whose
configuration sets `labo.vmHost`) `virsh list --all`, read-only through
labo-lire, and writes:

    {"measured": "<UTC>", "hosts": {"bob": "answered" | "silent"},
     "vms": {"worker3": {"host": "stella", "state": "running", "seen": "<UTC>"}}}

A VM whose host stayed silent keeps its last entry, with the date it was seen:
an old position is still a position, a blank is not. A domain defined on two
hosts (a move that left its source behind) is placed where it runs.

Problems, one per line on stdout after the summary, exit 1:
  - a movable VM of fleet.json defined on no host, all hosts answering;
  - a pinned VM (hostedBy) found on another host than the one it names;
  - a domain defined on two hosts.
A domain fleet.json does not know is reported in the summary, not a problem:
the hardware rule says fleet.json is the source, and a scratch VM is allowed.

Exit 0 (agrees), 1 (problems), 2 (could not measure: no vmHost answered, or
an unreadable source). The output file is written in every case but 2.
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys

VMHOST = re.compile(r"labo\.vmHost\b")


def vm_hosts(root):
    out = []
    hosts = os.path.join(root, "hosts")
    for h in sorted(os.listdir(hosts)):
        p = os.path.join(hosts, h, "configuration.nix")
        try:
            t = open(p).read()
        except OSError:
            continue
        # a comment naming the option is not the option
        if VMHOST.search(re.sub(r"#.*", "", t)):
            out.append(h)
    return out


def virsh_list(cmd, host):
    """{domain: state} or None when the host does not answer."""
    try:
        r = subprocess.run([cmd, host, "virsh", "list", "--all"], capture_output=True,
                           text=True, timeout=30, stdin=subprocess.DEVNULL)
    except Exception:
        return None
    if r.returncode != 0:
        return None
    doms, rows = {}, False
    for line in r.stdout.splitlines():
        if line.startswith("---"):
            rows = True
            continue
        m = re.match(r"\s*(\S+)\s+(\S+)\s+(.+?)\s*$", line)
        if rows and m:
            doms[m.group(2)] = m.group(3)
    return doms if rows else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fleet", required=True)
    ap.add_argument("--nixos", required=True, help="a nixos-iac tree (hosts/)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--read-cmd", default="labo-lire")
    a = ap.parse_args()
    try:
        devices = json.load(open(a.fleet))["devices"]
        hosts = vm_hosts(a.nixos)
    except (OSError, ValueError, KeyError) as ex:
        print(f"placement: not measured (unreadable source: {ex})")
        return 2
    if not hosts:
        print("placement: not measured (no labo.vmHost in nixos-iac)")
        return 2
    try:
        prev = json.load(open(a.out))
    except (OSError, ValueError):
        prev = {}
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%MZ")

    seen, status = {}, {}
    for h in hosts:
        doms = virsh_list(a.read_cmd, h)
        status[h] = "silent" if doms is None else "answered"
        for name, state in (doms or {}).items():
            seen.setdefault(name, []).append((h, state))
    answered = [h for h in hosts if status[h] == "answered"]
    if not answered:
        print(f"placement: not measured (no vmHost answered: {', '.join(hosts)})")
        return 2

    vms, problems = {}, []
    for name, where in sorted(seen.items()):
        running = [w for w in where if w[1] == "running"]
        if len(where) > 1:
            problems.append(f"{name} is defined on {' and '.join(w[0] for w in where)}")
        h, state = (running or where)[0]
        vms[name] = {"host": h, "state": state, "seen": now}
    # silent host: its VMs keep their last known place
    for name, v in (prev.get("vms") or {}).items():
        if name not in vms and status.get(v.get("host")) == "silent":
            vms[name] = v

    fleet = {d["name"]: d for d in devices if d.get("class") == "vm"}
    for name, d in sorted(fleet.items()):
        v = vms.get(name)
        if d.get("movable") and not v and len(answered) == len(hosts):
            problems.append(f"{name} (movable) is defined on no vmHost")
        if d.get("hostedBy") and v and v["host"] != d["hostedBy"]:
            problems.append(f"{name} runs on {v['host']}, fleet.json pins it to {d['hostedBy']}")
    unknown = sorted(set(vms) - set(fleet))

    out = {"measured": now, "hosts": status, "vms": vms}
    tmp = a.out + ".tmp"
    with open(tmp, "w") as f:
        json.dump(out, f, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, a.out)

    moving = [n for n in sorted(vms) if fleet.get(n, {}).get("movable")]
    line = (f"placement: {len(vms)} VMs on {len(answered)}/{len(hosts)} vmHosts ("
            + ", ".join(f"{n} on {vms[n]['host']}" for n in moving) + ")")
    silent = [h for h in hosts if status[h] == "silent"]
    if silent:
        line += f"; silent: {', '.join(silent)}"
    if unknown:
        line += f"; not in fleet.json: {', '.join(unknown)}"
    if problems:
        line += f"; {len(problems)} problem(s)"
    print(line)
    for p in problems:
        print(f"  - {p}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
