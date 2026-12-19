#!/usr/bin/env python3
"""The machines' say on labo/fleet.json: what each physical host reports about
itself, compared with what fleet.json declares. Read-only, no model.

    hardware.py --fleet labo/fleet.json [--read-cmd labo-lire] [--propose out.json]
                [--only host,host]

FLEET.JSON IS THE SOURCE, THE MACHINES ARE WITNESSES (2026-12-12, labo backlog
« Inventaire matériel vérifié »). Nothing here writes fleet.json. An inventory
built from whatever answered tonight would erase every machine that happens to
be asleep, in silence and with the authority of a measurement — the rule
modules/drift-check.nix wrote down for the graphics cards. So a measurement
can only AGREE with a declaration, DISAGREE with it, or fill a field nobody
declared yet, and the last two come out as a PROPOSAL (--propose: a copy of
fleet.json with the measured values in) for a person to read and commit.

Which devices: `iacDeclared`, not a VM (a guest's processor and memory are its
host's libvirt settings, not hardware), class server, sbc or cloud-vm.

What is read, through labo-lire (its whitelist: uname, cat under /sys and
/proc, lscpu, lsblk; no sudo):
  board    /sys/class/dmi/id/board_vendor + board_name (x86), or
           /proc/device-tree/model without its « Rev x.y » (Raspberry Pi), or
           sys_vendor + product_name when there is no board (EC2);
           compared with the device's `model`
  arch     uname -m; compared with `spec` saying arm64 or not
  cpu, cores, memory (GiB, rounded), disks (« MODEL SIZE », lsblk, whole
           disks only: no zram, loop or optical drive)
           compared with the device's private `hardware` object, which
           emit-fleet.py strips before anything is published

UPSes (since the same evening): a `ups` device whose `hardware.nut` names the
host that reads it over USB is asked through that host's NUT (`upsc`, read-only):
its model and serial as the UPS itself reports them, compared with
`hardware.model` and `hardware.serial`. A UPS some host serves and no device
claims is reported, and proposed when its model fits exactly one unclaimed
device (two identical units cannot be told apart from here: a person says which
is which).

Statuses, per field: agrees · DISAGREES · undeclared (measured, nothing
declared: proposed) · unverified (the host did not answer — not a failure,
cannot check is not disagrees).

Output: one summary line, then one line per finding. Exit 0, or 1 if anything
DISAGREES, or 2 on a usage or source error.
"""
import argparse
import json
import re
import subprocess
import sys

KINDS = {"server", "sbc", "cloud-vm"}
FIELDS = ("cpu", "cores", "memory", "disks")


def read(cmd, host, *args):
    """The remote command's stdout, or None if it could not run at all."""
    try:
        p = subprocess.run([cmd, host, *args], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if p.returncode == 64 or "Host key verification failed" in p.stderr \
            or "Could not resolve" in p.stderr or "Connection timed out" in p.stderr \
            or "Connection refused" in p.stderr or "No route to host" in p.stderr:
        return None
    return p.stdout


def board_of(cmd, host, arch):
    """(board string, how it was read) or (None, why)."""
    if arch == "aarch64":
        m = read(cmd, host, "cat", "/proc/device-tree/model")
        if m and m.strip("\0\n "):
            return re.sub(r"\s+Rev\s+\S+$", "", m.replace("\0", "").strip()), "device-tree"
        return None, "no /proc/device-tree/model"
    vendor = (read(cmd, host, "cat", "/sys/class/dmi/id/board_vendor") or "").strip()
    name = (read(cmd, host, "cat", "/sys/class/dmi/id/board_name") or "").strip()
    if vendor and name:
        return f"{vendor} {name}", "dmi board"
    sysv = (read(cmd, host, "cat", "/sys/class/dmi/id/sys_vendor") or "").strip()
    prod = (read(cmd, host, "cat", "/sys/class/dmi/id/product_name") or "").strip()
    if sysv and prod:
        return f"{sysv} {prod}", "dmi system"
    return None, "no DMI board or system name"


def measure(cmd, host):
    """{arch, board, cpu, cores, memory, disks}, or None if the host did not answer."""
    arch = read(cmd, host, "uname", "-m")
    if arch is None or not arch.strip():
        return None
    arch = arch.strip()
    m = {"arch": arch}
    m["board"], m["board_how"] = board_of(cmd, host, arch)
    lscpu = read(cmd, host, "lscpu") or ""
    cpu = re.search(r"^Model name:\s*(.+)$", lscpu, re.M)
    cores = re.search(r"^CPU\(s\):\s*(\d+)$", lscpu, re.M)
    m["cpu"] = cpu_name(cpu.group(1)) if cpu else None
    m["cores"] = int(cores.group(1)) if cores else None
    mem = re.search(r"^MemTotal:\s*(\d+)\s*kB", read(cmd, host, "cat", "/proc/meminfo") or "", re.M)
    m["memory"] = f"{round(int(mem.group(1)) / 1048576)} GiB" if mem else None
    m["disks"] = disks(read(cmd, host, "lsblk", "-dn", "-P", "-o", "NAME,SIZE,MODEL,TYPE"))
    return m


def cpu_name(s):
    """« Intel(R) Xeon(R) W-2135 CPU @ 3.70GHz » → « Intel Xeon W-2135 »:
    the marks and the clock change nothing about which part it is."""
    s = re.sub(r"\((R|TM|tm)\)", "", s)
    s = re.sub(r"\s+CPU\b", "", s)
    s = re.sub(r"\s*@.*$", "", s)
    s = re.sub(r"\s+Processor$", "", s)
    return re.sub(r"\s+", " ", s).strip()


def disks(out):
    """Whole disks as sorted « MODEL SIZE », or None if lsblk could not be read."""
    if out is None:
        return None
    found = []
    for line in out.splitlines():
        kv = dict(re.findall(r'(\w+)="([^"]*)"', line))
        if kv.get("TYPE") != "disk" or re.match(r"(zram|loop|ram)", kv.get("NAME", "")):
            continue
        # an SD card or eMMC has no model: its kind of device says what it is
        model = kv.get("MODEL", "").strip() or \
            ("SD/eMMC" if kv.get("NAME", "").startswith("mmcblk") else "?")
        found.append(f"{model} {kv.get('SIZE', '?')}".strip())
    return sorted(found)


def nut_upses(cmd, host):
    """{ups name: {model, serial}} that this host's upsd serves; {} if none,
    None if the host did not answer at all."""
    names = read(cmd, host, "upsc", "-l")
    if names is None:
        return None
    out = {}
    for n in names.split():
        if not re.fullmatch(r"[A-Za-z0-9_.-]+", n):
            continue
        v = dict(re.findall(r"^([\w.]+):\s*(.*)$", read(cmd, host, "upsc", f"{n}@localhost") or "", re.M))
        out[n] = {"model": v.get("device.model") or v.get("ups.model"),
                  "serial": v.get("device.serial") or v.get("ups.serial")}
    return out


def check_upses(cmd, fleet_devs, hosts):
    """[(device, status, field, declared, measured)], [unclaimed (host, ups, data)]."""
    served = {}
    for h in hosts:
        u = nut_upses(cmd, h)
        if u:
            for n, data in u.items():
                served[(h, n)] = data
    results, claimed = [], set()
    for d in fleet_devs:
        hw = d.get("hardware") or {}
        if not hw.get("nut"):
            continue
        host, _, name = hw["nut"].partition("/")
        keys = [k for k in served if k[0] == host and (not name or k[1] == name)]
        if not keys:
            results.append((d["name"], "unverified", "nut", hw["nut"], "no UPS served there tonight"))
            continue
        claimed.add(keys[0])
        got = served[keys[0]]
        for f in ("model", "serial"):
            want = hw.get(f)
            if got[f] is None:
                results.append((d["name"], "unverified", f, want, "not reported by the UPS"))
            elif want is None:
                results.append((d["name"], "undeclared", f, None, got[f]))
            elif want == got[f]:
                results.append((d["name"], "agrees", f, want, got[f]))
            else:
                results.append((d["name"], "DISAGREES", f, want, got[f]))
    unclaimed = [(h, n, served[(h, n)]) for (h, n) in sorted(served) if (h, n) not in claimed]
    return results, unclaimed


def ups_fits(declared, measured):
    """Could this UPS be that device? A UPS names itself loosely (« UPS OR700 »
    for an OR700LCDRM1U, « OR700LCDRM1Ua » for the same): the part numbers —
    words with a digit — fit when one starts the other."""
    parts = lambda s: [w.lower() for w in re.findall(r"[A-Za-z0-9-]{4,}", s or "") if re.search(r"\d", w)]
    return any(a.startswith(b) or b.startswith(a) for a in parts(declared) for b in parts(measured))


def norm(s):
    # the dash stays: it is part of a board's name (X11SRA-F is not X11SRA)
    return re.sub(r"[^a-z0-9-]+", " ", (s or "").lower()).strip()


def model_agrees(declared, board):
    """A declared model agrees when one names the other: « Supermicro
    X11SRA-RF » is the board « Supermicro X11SRA-RF », « Raspberry Pi 5 » is
    « Raspberry Pi 5 Model B ». X11SRA is NOT X11SRA-F: whole words only."""
    d, b = f" {norm(declared)} ", f" {norm(board)} "
    return d.strip() != "" and (d in b or b in d)


def compare(dev, m):
    """[(status, field, declared, measured)] for one measured device."""
    out = []
    model = dev.get("model") or ""
    if m["board"] is None:
        out.append(("unverified", "model", model, m["board_how"]))
    elif not model:
        out.append(("undeclared", "model", "", m["board"]))
    elif model_agrees(model, m["board"]):
        out.append(("agrees", "model", model, m["board"]))
    else:
        out.append(("DISAGREES", "model", model, m["board"]))
    says_arm = "arm64" in (dev.get("spec") or "")
    is_arm = m["arch"] == "aarch64"
    out.append(("agrees" if says_arm == is_arm else "DISAGREES", "arch",
                "arm64" if says_arm else "not arm64", m["arch"]))
    hw = dev.get("hardware") or {}
    for f in FIELDS:
        got, want = m.get(f), hw.get(f)
        if got is None:
            out.append(("unverified", f, want, "not read"))
        elif want is None:
            out.append(("undeclared", f, None, got))
        elif (sorted(want) if f == "disks" else want) == got:
            out.append(("agrees", f, want, got))
        else:
            out.append(("DISAGREES", f, want, got))
    return out


def show(v):
    if isinstance(v, list):
        return "[" + ", ".join(v) + "]"
    return "—" if v in (None, "") else str(v)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fleet", required=True)
    ap.add_argument("--read-cmd", default="labo-lire")
    ap.add_argument("--propose", help="write a copy of fleet.json with the measured values in")
    ap.add_argument("--only", help="comma-separated device names")
    a = ap.parse_args()
    try:
        fleet = json.load(open(a.fleet))
    except (OSError, ValueError) as ex:
        print(f"hardware: cannot read {a.fleet} ({ex})", file=sys.stderr)
        return 2
    only = set(a.only.split(",")) if a.only else None
    devs = [d for d in fleet.get("devices", [])
            if d.get("iacDeclared") and d.get("class") in KINDS and not d.get("hostedBy")
            and (only is None or d["name"] in only)]
    if not devs:
        print("hardware: no device to check", file=sys.stderr)
        return 2

    lines, count = [], {"agrees": 0, "DISAGREES": 0, "undeclared": 0, "unverified": 0}
    silent, disagree, propose = [], [], {}
    for d in devs:
        m = measure(a.read_cmd, d["name"])
        if m is None:
            silent.append(d["name"])
            lines.append(f"  {d['name']}: unverified (no answer)")
            continue
        for st, f, want, got in compare(d, m):
            count[st] += 1
            if st == "agrees":
                continue
            lines.append(f"  {d['name']}: {f} {st}: fleet.json {show(want)}, the machine {show(got)}")
            if st == "DISAGREES":
                disagree.append(f"{d['name']} {f}")
            # `model` is the public field; the rest live in the private `hardware`
            if st in ("DISAGREES", "undeclared") and f in FIELDS:
                propose.setdefault(d["name"], {}).setdefault("hardware", {})[f] = got
            if st in ("DISAGREES", "undeclared") and f == "model":
                propose.setdefault(d["name"], {})["model"] = got

    # the UPSes, through the NUT of the hosts that answered
    upses = [d for d in fleet.get("devices", []) if d.get("class") == "ups"
             and (only is None or d["name"] in only or (d.get("hardware") or {}).get("nut", "").split("/")[0] in only)]
    answered = [d["name"] for d in devs if d["name"] not in silent]
    ups_results, unclaimed = check_upses(a.read_cmd, upses, answered)
    for name, st, f, want, got in ups_results:
        count[st] += 1
        if st == "agrees":
            continue
        lines.append(f"  {name}: {f} {st}: fleet.json {show(want)}, the UPS {show(got)}")
        if st == "DISAGREES":
            disagree.append(f"{name} {f}")
        if st in ("DISAGREES", "undeclared"):
            # what a UPS says of itself is private, even its model
            propose.setdefault(name, {}).setdefault("hardware", {})[f] = got
    free = [d for d in upses if not (d.get("hardware") or {}).get("nut")]
    for h, n, data in unclaimed:
        fits = [d for d in free if ups_fits(d.get("model"), data["model"])]
        who = fits[0]["name"] if len(fits) == 1 else None
        count["undeclared"] += 1
        lines.append(f"  {h}/{n}: a UPS served by {h} ({show(data['model'])}) that no device claims"
                     + (f": proposed as {who}" if who else
                        f": {len(fits)} devices could be it ({', '.join(d['name'] for d in fits) or 'none'}), a person says which"))
        if who:
            propose.setdefault(who, {}).setdefault("hardware", {}).update(
                {"nut": f"{h}/{n}", **{k: v for k, v in data.items() if v}})
            free = [d for d in free if d["name"] != who]

    head = (f"hardware: {len(devs) - len(silent)} of {len(devs)} machines read; "
            f"{count['agrees']} agree, {count['undeclared']} undeclared")
    if silent:
        head += f", unverified: {', '.join(silent)}"
    head += f"; DISAGREES: {', '.join(disagree)}" if disagree else "; nothing disagrees"
    if a.propose and propose:
        for d in fleet["devices"]:
            p = propose.get(d["name"])
            if not p:
                continue
            if "model" in p:
                d["model"] = p["model"]
            if p.get("hardware"):
                d.setdefault("hardware", {}).update(p["hardware"])
        with open(a.propose, "w") as f:
            json.dump(fleet, f, indent=2, ensure_ascii=False)
            f.write("\n")
        head += f"; proposal: {a.propose}"
    print(head)
    for l in lines:
        print(l)
    return 1 if disagree else 0


if __name__ == "__main__":
    sys.exit(main())
