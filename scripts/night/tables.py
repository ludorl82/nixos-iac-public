#!/usr/bin/env python3
"""The fact tables of labo/current-state.md, regenerated without a model.

    tables.py --doc current-state.md --dns pfsense-iac/data/dns.yaml \
        --dhcp pfsense-iac/data/dhcp.yaml --nixos nixos-iac --fleet labo/fleet.json \
        [--os-cmd labo-lire] [--write] [--check]

Each table lives between two markers, and only the ones present are regenerated
(the document is French, so are its markers):

    <!-- auto:<name> début : … -->
    | … |
    <!-- auto:<name> fin sha256=<12 hex> -->

The fingerprint covers the table: `--check` (and labo's CI) says whether someone
edited it by hand. The prose lives outside the block (« Hosts in detail », « BMCs in detail »).

hotes — the VLAN 10 hosts:
  VLAN 10, IPv6  pfSense's DNS (pfsense-iac data/dns.yaml, domain lab.example);
  VLAN 50        the NixOS host's `labo.dualHomed.octet`, otherwise a LAN DHCP lease;
  Machine        labo/fleet.json: the model, « VM on <host> » for a VM pinned by its card,
                 « VM, movable · on <host> » for one that moves (--placement: where the
                 night found it); the graphics cards;
  OS             `nixos-version` read live (--os-cmd), for a NixOS host that answers.
  Rows: the VLAN 10 DNS names that are also a NixOS configuration, a fleet.json
  device or already a row of the table. A name gone from the DNS disappears.
bmc — the out-of-band controllers:
  one row per `bmc` device of fleet.json (its hostedBy), the address of that name in
  ipmi.lab.example, the board from fleet.json. An ipmi.lab.example name with no BMC in
  fleet.json is reported in the output (a forgotten record), not added.
noeuds — the k3s nodes, as the cluster sees them (--k8s-cmd kubectl):
  role, taints, `gpu` label, address, architecture, kubelet version; where it
  lives comes from fleet.json (--placement for a movable VM). With no answer from the cluster, the table is kept as is.
baie-murale, baie-roulante, hors-baie, hors-site — the physical layout, from fleet.json:
  one row per device whose `location` is wall-rack, rolling-rack, not-racked or
  off-site, VMs and BMCs left out (they live inside a machine that has a row).
  The racks are in `rackOrder`, which is a stacking order, not a rack unit; the
  others by name. A grouped device (`count`) reads « ×N » after its model.
  fleet.json is the source: this section of current-state.md no longer says
  anything about the hardware that it does not also say.
lan — the LAN clients reserved in pfSense:
  one row per Kea reservation of dhcp4.lan (pfsense-iac data/dhcp.yaml), under its
  real name (hostname, cid or descr), with its MAC address; the VLAN 50 legs of
  dual-homed hosts are in the hosts table, not here.

INLINE VALUES — a single fact in a sentence, same markers, no line break:

    All ten nodes run **k3s <!-- auto:k3s début : pins.nix -->1.37.2+k3s1<!-- auto:k3s fin sha256=… -->**

k3s — the fleet's pinned version, `k3s.version` from nixos-iac pins.nix (--pins).
The version each node reports is in the nodes table; this one is the
definition, the only one the prose asserts.

What is not established keeps the table's current value (a host that is off, a host
that is not NixOS): the generator never replaces a fact with a blank.

Output (one line): `<name>: unchanged` or `<name>: regenerated (…)` per block, separated
by "; ". Exit 0, or 1 if a source is missing, or 3 if --check finds a block
edited by hand.
"""
import argparse
import hashlib
import ipaddress
import json
import os
import re
import subprocess
import sys

# The start markers, byte for byte as they stand in the (French) document: changing one
# would rewrite every block, and labo's CI reads them too.
STARTS = {
    "hotes": "<!-- auto:hotes début : généré chaque nuit par nixos-iac scripts/nuit/tableaux.py — ne pas éditer à la main, la prose va dans « Hosts in detail » -->",
    "lan": "<!-- auto:lan début : généré chaque nuit par nixos-iac scripts/nuit/tableaux.py — ne pas éditer à la main, la prose va dans « LAN clients in detail » -->",
    "noeuds": "<!-- auto:noeuds début : généré chaque nuit par nixos-iac scripts/nuit/tableaux.py — ne pas éditer à la main, la prose va dans « Nodes in detail » -->",
    "bmc": "<!-- auto:bmc début : généré chaque nuit par nixos-iac scripts/nuit/tableaux.py — ne pas éditer à la main, la prose va dans « BMCs in detail » -->",
    "cronicle": "<!-- auto:cronicle début : généré chaque nuit par nixos-iac scripts/nuit/tableaux.py depuis k3s-iac cronicle/evenements/ — ne pas éditer à la main, changer l'événement dans k3s-iac -->",
    "baie-murale": "<!-- auto:baie-murale début : généré chaque nuit par nixos-iac scripts/night/tables.py depuis labo fleet.json — ne pas éditer à la main, changer fleet.json -->",
    "baie-roulante": "<!-- auto:baie-roulante début : généré chaque nuit par nixos-iac scripts/night/tables.py depuis labo fleet.json — ne pas éditer à la main, changer fleet.json -->",
    "hors-baie": "<!-- auto:hors-baie début : généré chaque nuit par nixos-iac scripts/night/tables.py depuis labo fleet.json — ne pas éditer à la main, changer fleet.json -->",
    "hors-site": "<!-- auto:hors-site début : généré chaque nuit par nixos-iac scripts/night/tables.py depuis labo fleet.json — ne pas éditer à la main, changer fleet.json -->",
}
HEADERS = {
    "hotes": ["Host", "VLAN 10", "VLAN 50", "IPv6", "Machine", "OS"],
    "bmc": ["BMC", "VLAN 10", "Board", "Web UI"],
    "noeuds": ["Node", "Role", "Taints", "`gpu` label", "Where", "Address", "Arch", "k3s"],
    "lan": ["Host", "IP", "MAC"],
    "cronicle": ["Event", "Category", "When", "Runs", "Then", "Kuma"],
    "baie-murale": ["Device", "Order", "Class", "Model", "Detail", "UPS"],
    "baie-roulante": ["Device", "Order", "Class", "Model", "Detail", "UPS"],
    "hors-baie": ["Device", "Class", "Model", "Detail"],
    "hors-site": ["Device", "Class", "Model", "Detail"],
}
# the inline values: name → (start marker, (args → value or None, note))
INLINE = {
    "k3s": "<!-- auto:k3s début : nixos-iac pins.nix, chaque nuit -->",
}


def val_k3s(a):
    if not a.pins:
        return None, "--pins missing"
    try:
        t = open(a.pins).read()
    except OSError as e:
        return None, f"pins.nix unreadable ({e.strerror})"
    m = re.search(r"\bk3s\s*=\s*\{.*?\bversion\s*=\s*\"([^\"]+)\"", t, re.S)
    return (m.group(1), "") if m else (None, "k3s.version not found in pins.nix")


VALUES = {"k3s": val_k3s}
V10 = ipaddress.ip_network("192.0.2.0/23")
V50 = ipaddress.ip_network("203.0.113.0/23")


def fingerprint(table):
    return hashlib.sha256(table.encode()).hexdigest()[:12]


def find_block(doc, name):
    """(start, end, table, written fingerprint) of the auto:<name> block, or None."""
    d = re.compile(rf"<!-- auto:{name} début\b[^>]*-->").search(doc)
    if not d:
        return None
    m = re.compile(rf"<!-- auto:{name} fin sha256=([0-9a-f]{{12}}) -->").search(doc, d.end())
    if not m:
        raise SystemExit(f"tables: end marker of auto:{name} not found")
    body = doc[d.end():m.start()].strip("\n")
    return d.start(), m.end(), body, m.group(1)


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def read_table(body):
    """{row name: {column: value}} of the current table."""
    rows = [l for l in body.splitlines() if l.startswith("|")]
    if len(rows) < 2:
        return {}
    head = cells(rows[0])
    out = {}
    for l in rows[2:]:
        c = cells(l)
        d = dict(zip(head, c))
        # the 1st column names the row (Host, BMC, Node…), in backticks or not
        name = re.sub(r"[`*]", "", c[0]).split()[0] if c and c[0].strip() else ""
        if name:
            out[name] = d
    return out


def _val(v):
    v = v.strip()
    if v.startswith("[") and v.endswith("]"):
        return [_val(x) for x in v[1:-1].split(",") if x.strip()]
    if len(v) >= 2 and v[0] == v[-1] and v[0] in "\"'":
        return v[1:-1]
    return v


def read_yaml(path):
    """The "block" YAML that pfsense-iac writes: dictionaries and lists by
    indentation, quoted or bare scalars, [a, b] lists on one line.
    No PyYAML: the night runs python3 -I, without the user's packages. A
    line of any other form (anchor, | block, complex key) stops everything: better no
    table than a misread table. Compared with PyYAML on the real files (tests)."""
    lines = []
    for n, raw in enumerate(open(path), 1):
        l = raw.rstrip("\n")
        if not l.strip() or l.lstrip().startswith("#"):
            continue
        if re.search(r"(^\s*-|:)\s+[&*!]|(^|\s)[&*!|>]\S*\s*$|:\s*[|>][-+]?\s*$", l):
            raise SystemExit(f"tables: {path}:{n}: unsupported YAML form")
        lines.append((len(l) - len(l.lstrip(" ")), l.strip(), n))
    pos = 0

    def key_val(t, n):
        m = re.fullmatch(r"([A-Za-z0-9_.-]+):(?:\s+(.*))?", t)
        if not m:
            raise SystemExit(f"tables: {path}:{n}: unsupported YAML form")
        return m.group(1), m.group(2)

    def block(ind):
        nonlocal pos
        if pos >= len(lines):
            return None
        if lines[pos][1].startswith("- ") or lines[pos][1] == "-":
            out = []
            while pos < len(lines) and lines[pos][0] == ind and lines[pos][1].startswith("-"):
                _, t, n = lines[pos]
                rest = t[1:].strip()
                if not rest:
                    pos += 1
                    out.append(block(lines[pos][0]))
                elif re.match(r"[A-Za-z0-9_.-]+:(\s|$)", rest):
                    # "- key: …": a dictionary whose following keys are at ind+2
                    lines[pos] = (ind + 2, rest, n)
                    out.append(mapping(ind + 2))
                else:
                    pos += 1
                    out.append(_val(rest))
            return out
        return mapping(ind)

    def mapping(ind):
        nonlocal pos
        out = {}
        while pos < len(lines) and lines[pos][0] == ind and not lines[pos][1].startswith("- "):
            _, t, n = lines[pos]
            k, v = key_val(t, n)
            pos += 1
            if v not in (None, ""):
                out[k] = _val(v)
            elif pos < len(lines) and (lines[pos][0] > ind or
                                       (lines[pos][0] == ind and lines[pos][1].startswith("- "))):
                out[k] = block(lines[pos][0])
            else:
                out[k] = None
        return out

    r = block(lines[0][0]) if lines else None
    if pos != len(lines):
        raise SystemExit(f"tables: {path}:{lines[pos][2]}: unexpected indentation")
    return r


def dns(path):
    v10, v6, v50, ipmi = {}, {}, {}, {}
    for e in read_yaml(path) or []:
        if e.get("domain") == "ipmi.lab.example":
            for ip in e.get("ip") or []:
                a = ipaddress.ip_address(ip)
                if a.version == 4 and a in V10:
                    ipmi.setdefault(e["host"], a)
            continue
        if e.get("domain") != "lab.example":
            continue
        for ip in e.get("ip") or []:
            a = ipaddress.ip_address(ip)
            if a.version == 4 and a in V10:
                v10.setdefault(e["host"], a)
            elif a.version == 4 and a in V50:
                v50.setdefault(e["host"], a)
            elif a.version == 6:
                v6.setdefault(e["host"], a)
    return v10, v6, v50, ipmi


def kea_lan(path):
    """The LAN's DHCPv4 reservations (pfsense-iac data/dhcp.yaml, dhcp4.lan)."""
    return (read_yaml(path) or {}).get("dhcp4.lan") or []


def dhcp_lan(path):
    out = {}
    d = read_yaml(path) or {}
    for e in d.get("dhcp4.lan") or []:
        if e.get("hostname") and e.get("ipaddr"):
            out.setdefault(e["hostname"], ipaddress.ip_address(e["ipaddr"]))
    return out


def nixos_hosts(root):
    flake = open(os.path.join(root, "flake.nix")).read()
    names = set(re.findall(r"nixosConfigurations\.([A-Za-z0-9_-]+)\s*=", flake))
    octets = {}
    for h in names:
        p = os.path.join(root, "hosts", h, "configuration.nix")
        try:
            t = open(p).read()
        except OSError:
            continue
        m = re.search(r"labo\.dualHomed\s*=\s*\{(.*?)\n\s*\};", t, re.S)
        if m:
            o = re.search(r"\boctet\s*=\s*(\d+)\s*;", m.group(1))
            if o:
                octets[h] = int(o.group(1))
    return names, octets


def go(s):
    # fleet.json writes VRAM in French units (« Go »)
    return s.replace(" Go", " GB")


# where each VM was found tonight (scripts/night/placement.py, --placement):
# {name: {"host", "state", "seen"}}. Empty without the file.
PLACEMENT = {}


def vm_where(d):
    """A pinned VM (hostedBy: it holds a card of its host) is « VM on <host> »;
    a movable one (`movable: true`, no hostedBy since 2026-12-13) says where the
    night found it, « VM, movable · on <host> », or only « VM, movable »."""
    if d.get("hostedBy"):
        return f"VM on `{d['hostedBy']}`"
    if d.get("movable"):
        p = PLACEMENT.get(d.get("name"))
        return f"VM, movable · on `{p['host']}`" if p else "VM, movable"
    return "VM"


def machine(d):
    if not d:
        return None
    if d.get("class") == "vm":
        base = vm_where(d)
    else:
        base = d.get("model") or ""
        if "arm64" in (d.get("spec") or ""):
            base += " · arm64"
    gpus = []
    for g in d.get("gpus") or []:
        t = f"{g['model']} {go(g.get('vram', ''))}".strip()
        if g.get("passthrough"):
            t += " (passthrough)"
        gpus.append(t)
    # three identical cards read « 2× RTX 3060 12 GB »
    seen = []
    for t in gpus:
        n = gpus.count(t)
        lab = f"{n}× {t}" if n > 1 else t
        if lab not in seen:
            seen.append(lab)
    return " · ".join([base] + seen) if base or seen else None


def live_os(cmd, host):
    try:
        r = subprocess.run([cmd, host, "nixos-version"], capture_output=True, text=True, timeout=25)
    except Exception:
        return None
    m = re.match(r"(\d\d\.\d\d)\.", r.stdout.strip().splitlines()[-1] if r.stdout.strip() else "")
    return f"NixOS {m.group(1)}" if r.returncode == 0 and m else None


def short(ip):
    return "." + str(ip).split(".")[-1]


def short6(ip):
    return f"`::{str(ip).split('::')[-1]}`" if "::" in str(ip) else f"`{ip}`"


def gen_hosts(src, before, os_cmd):
    v10, v6, v50dns, _ = src["dns"]
    nixos, octets = src["nixos"]
    fleet, lease = src["fleet"], src["lease"]
    names = [h for h in v10 if h in nixos or h in fleet or h in before]
    names.sort(key=lambda h: int(v10[h]))
    rows, notes = [], []
    for h in names:
        p = before.get(h, {})
        if h in octets:
            l50 = f".{octets[h]}"
        elif h in v50dns:
            l50 = short(v50dns[h])
        elif h in lease:
            l50 = short(lease[h])
        else:
            l50 = "—"
        mach = machine(fleet.get(h)) or p.get("Machine") or "—"
        os_ = None
        if h in nixos and os_cmd:
            os_ = live_os(os_cmd, h)
        if not os_:
            os_ = p.get("OS") or ("NixOS" if h in nixos else "—")
            if h in nixos and os_cmd:
                notes.append(f"{h}: OS not read, kept")
        rows.append([h, short(v10[h]), l50, short6(v6[h]) if h in v6 else "—", mach, os_])
    return rows, notes, "hosts"


def gen_bmc(src, before, os_cmd):
    """A BMC = a `bmc` device of fleet.json (hostedBy); its address = the host's
    name in ipmi.lab.example. A DNS name with no BMC in fleet.json is reported
    (a forgotten record), not added to the table."""
    ipmi = src["dns"][3]
    bmcs = {d["hostedBy"]: d for d in src["fleet"].values() if d.get("class") == "bmc" and d.get("hostedBy")}
    rows, notes = [], []
    for h, d in sorted(bmcs.items(), key=lambda kv: int(ipmi[kv[0]]) if kv[0] in ipmi else 1 << 40):
        ip = short(ipmi[h]) if h in ipmi else "—"
        if h not in ipmi:
            notes.append(f"{h}: no name in ipmi.lab.example")
        web = f"`https://{h}.ipmi.lab.example`" if h in ipmi else "—"
        rows.append([h, ip, d.get("model") or before.get(h, {}).get("Board") or "—", web])
    alone = sorted(set(ipmi) - set(bmcs))
    if alone:
        notes.append("in the DNS with no BMC in fleet.json: " + ", ".join(f"{h} ({short(ipmi[h])})" for h in alone))
    return rows, notes, "BMC"


def gen_lan(src, before, os_cmd):
    """One row per Kea reservation of the LAN, under its real name (hostname, else
    cid, else descr). The VLAN 50 legs of dual-homed hosts (their
    labo.dualHomed.octet) are already in the hosts table: left out here."""
    _, octets = src["nixos"]
    legs = {f"203.0.113.{o}" for o in octets.values()}
    rows, notes, seen = [], [], set()
    for e in src["kea"]:
        ip = e.get("ipaddr") or ""
        if ip in legs:
            continue
        name = e.get("hostname") or e.get("cid") or e.get("descr") or "—"
        if name in seen:
            notes.append(f"{name}: reserved twice")
        seen.add(name)
        a = ipaddress.ip_address(ip)
        ipc = short(a) if a in ipaddress.ip_network("203.0.113.0/24") else f"`{ip}`"
        rows.append((int(a), [name, ipc, f"`{e.get('mac', '')}`"]))
    return [l for _, l in sorted(rows)], notes, "reservations"


def k8s_nodes(cmd):
    """The nodes as the cluster sees them (`kubectl get nodes -o json`), or None
    if the cluster does not answer: the table is then kept as is."""
    try:
        r = subprocess.run([cmd, "get", "nodes", "-o", "json"], capture_output=True, text=True, timeout=60)
        if r.returncode != 0:
            return None
        return json.loads(r.stdout)["items"]
    except Exception:
        return None


def gen_nodes(src, before, os_cmd):
    """One row per cluster node: its role and taints, the `gpu` label,
    its address, its architecture and its kubelet version (the cluster), where it
    lives (fleet.json: « VM on <host> », the model, or cloud). Transient state
    (cordoned, NotReady) is not in it: that is not configuration."""
    items = src.get("k8s")
    if items is None:
        return None, ["cluster unreachable, table kept"], "nodes"
    fleet = src["fleet"]
    rows = []
    for n in sorted(items, key=lambda n: n["metadata"]["name"]):
        m, sp, st = n["metadata"], n.get("spec", {}), n.get("status", {})
        name = m["name"]
        lab = m.get("labels", {})
        roles = sorted(k.split("/", 1)[1] for k in lab if k.startswith("node-role.kubernetes.io/"))
        role = ", ".join(roles) if roles else "agent"
        taints = ", ".join(f"`{t['key']}={t.get('value', '')}:{t['effect']}`" for t in sp.get("taints") or []
                           if not t["key"].startswith("node.kubernetes.io/")) or "—"
        gpu = f"`{lab['gpu']}`" if lab.get("gpu") else "—"
        d = fleet.get(name) or {}
        if d.get("class") == "vm":
            where = vm_where(d)
        elif d.get("class") == "cloud-vm":
            where = "cloud VM"
        elif d:
            where = (d.get("model") or "physical")
        else:
            where = before.get(name, {}).get("Where") or "—"
        ips = [a["address"] for a in st.get("addresses", []) if a.get("type") == "InternalIP"]
        addr = f"`{ips[0]}`" if ips else "—"
        rows.append([f"`{name}`", role, taints, gpu, where, addr, lab.get("kubernetes.io/arch", "—"),
                     st.get("nodeInfo", {}).get("kubeletVersion", "—")])
    return rows, [], "nodes"


ESCAPES = {"0": "\0", "a": "\a", "b": "\b", "t": "\t", "\t": "\t", "n": "\n", "v": "\v", "f": "\f",
           "r": "\r", "e": "\x1b", " ": " ", '"': '"', "/": "/", "\\": "\\", "N": "\x85",
           "_": "\xa0", "L": " ", "P": " "}


def quotes_closed(v):
    """Does the « "… » scalar close on what has been read? (a final unescaped ")"""
    body = re.sub(r"\\.", "", v[1:])
    return body.endswith('"') and '"' not in body[:-1]


def decode_dq(v):
    """A double-quoted YAML scalar (already joined back) → its text."""
    def one(m):
        c = m.group(1)
        if c[0] in "xuU":
            return chr(int(c[1:], 16))
        if c not in ESCAPES:
            raise ValueError(f"unknown YAML escape \\{c}")
        return ESCAPES[c]
    return re.sub(r"\\(x[0-9A-Fa-f]{2}|u[0-9A-Fa-f]{4}|U[0-9A-Fa-f]{8}|.)", one, v[1:-1], flags=re.S)


def read_event(path):
    """A file of k3s-iac cronicle/evenements/, in the canonical form that
    cronicle-iac.py writes: bare keys, one scalar per line (integer, bare word or JSON
    string in double quotes), literal | blocks for multi-line, dictionaries and
    « - x » lists by indentation. Without PyYAML (python3 -I).
    Any other form stops the reading: no table rather than a wrong table."""
    raw = open(path, encoding="utf-8").read().splitlines()
    i, lines = 0, []
    while i < len(raw):
        l = raw[i]
        if not l.strip() or (l.startswith("#") and not lines):
            i += 1
            continue
        ind = len(l) - len(l.lstrip(" "))
        m = re.fullmatch(r"(\s*)([A-Za-z0-9_]+):\s*\|([-+]?)", l)
        if m:
            body, i = [], i + 1
            while i < len(raw) and (not raw[i].strip() or len(raw[i]) - len(raw[i].lstrip(" ")) > ind):
                body.append(raw[i])
                i += 1
            while body and not body[-1].strip():
                body.pop()
            indent = min((len(c) - len(c.lstrip(" ")) for c in body if c.strip()), default=0)
            text = "\n".join(c[indent:] for c in body) + ("" if m.group(3) == "-" else "\n")
            lines.append((ind, m.group(2), ("text", text)))
            continue
        t = l.strip()
        if t.startswith("- "):
            lines.append((ind, None, ("val", t[2:])))
        else:
            m = re.fullmatch(r"([A-Za-z0-9_]+):(?:\s+(.*))?", t)
            if not m:
                raise ValueError(f"{path}:{i + 1}: non-canonical form")
            v = m.group(2)
            if v and v.startswith('"'):
                # a double-quoted string may span several lines: « \ » at the
                # end of a line joins without a space, otherwise with one space
                while not quotes_closed(v):
                    i += 1
                    if i >= len(raw):
                        raise ValueError(f"{path}: unterminated string")
                    v = v[:-1] + raw[i].lstrip() if v.endswith("\\") else v + " " + raw[i].lstrip()
                v = ("dq", v)
            lines.append((ind, m.group(1), ("val", v) if v else ("sub", None)))
        i += 1

    def scalar(v):
        if isinstance(v, tuple):
            return decode_dq(v[1])
        if re.fullmatch(r"-?[0-9]+", v):
            return int(v)
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]*", v):
            # anchor, tag, single-quoted string, flow…: not the canonical form
            raise ValueError(f"{path}: non-canonical value « {v[:40]} »")
        return {"true": True, "false": False, "null": None}.get(v, v)

    pos = 0

    def node(ind):
        nonlocal pos
        if lines[pos][1] is None:
            out = []
            while pos < len(lines) and lines[pos][0] == ind and lines[pos][1] is None:
                out.append(scalar(lines[pos][2][1]))
                pos += 1
            return out
        out = {}
        while pos < len(lines) and lines[pos][0] == ind and lines[pos][1] is not None:
            _, k, (kind, v) = lines[pos]
            pos += 1
            if kind == "text":
                out[k] = v
            elif kind == "val":
                out[k] = scalar(v)
            elif pos < len(lines) and (lines[pos][0] > ind or (lines[pos][0] == ind and lines[pos][1] is None)):
                out[k] = node(lines[pos][0])
            else:
                out[k] = None
        return out

    r = node(lines[0][0]) if lines else {}
    if pos != len(lines):
        raise ValueError(f"{path}: unexpected indentation")
    return r


def read_cronicle(folder):
    """{id: event} of k3s-iac cronicle/evenements/, or None if unreadable."""
    out = {}
    for f in sorted(os.listdir(folder)):
        if f.endswith(".yaml"):
            e = read_event(os.path.join(folder, f))
            out[e["id"]] = e
    return out


DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]


def when(e):
    t = e.get("timing")
    if not t:
        return "on demand"
    h, m = t.get("hours"), t.get("minutes")
    if not h or not m or len(h) > 3 or len(m) > 3:
        return "custom"
    hours = ", ".join(f"{a:02d}:{b:02d}" for a in h for b in m)
    j = t.get("weekdays")
    days = ", ".join(DAYS[x] for x in j) if j else "daily"
    if t.get("days") or t.get("months"):
        days = "custom"
    tz = "" if e.get("timezone", "America/Toronto") == "America/Toronto" else f" {e['timezone']}"
    return f"{days} {hours}{tz}"


def where_it_runs(e):
    s = (e.get("params") or {}).get("script") or ""
    if e.get("plugin") == "urlplug":
        return "HTTP call"
    if "Placeholder only" in s:
        return "elsewhere (placeholder)"
    hosts = [h.split(".")[0] for h in re.findall(r"\bssh\b[^\n]*?\b[a-z0-9]+@([a-z0-9.-]+)", s.replace("\\\n", " "))]
    if hosts:
        return "ssh → " + ", ".join(f"`{h}`" for h in dict.fromkeys(hosts))
    if re.search(r"kubectl[^\n]*create job", s):
        return "k3s Job"
    return "Cronicle pod"


def gen_cronicle(src, before, os_cmd):
    """One row per event of k3s-iac cronicle/evenements/ (the source of the
    events since 2026-12-11; « Cronicle Drift Check » says whether Cronicle
    strays from it): category, schedule (Montreal time unless stated), where it
    runs (the host reached by ssh, a k3s Job, or the pod), the chained event,
    the Kuma monitor its notes name. Disabled ones last."""
    events = src.get("cronicle")
    if events is None:
        return None, ["--cronicle missing, table kept"], "events"
    rows = []
    for e in events.values():
        nxt = events.get(e.get("chain") or "", {}).get("title")
        kuma = re.search(r"\bKuma(?: push)?(?: monitor)? (\d+)\b", e.get("notes") or "")
        name = e["title"].replace("|", "/")
        enabled = bool(e.get("enabled"))
        q = when(e) if enabled else "disabled"
        t = e.get("timing") or {}
        minute = (t.get("hours") or [99])[0] * 60 + (t.get("minutes") or [0])[0]
        key = (not enabled, e.get("category") or "", not t, minute, name.lower())
        rows.append((key, [name, e.get("category") or "—", q, where_it_runs(e),
                           nxt.replace("|", "/") if nxt else "—", kuma.group(1) if kuma else "—"]))
    return [l for _, l in sorted(rows)], [], "events"


# fleet.json's `location` behind each physical block
LOCATIONS = {"baie-murale": "wall-rack", "baie-roulante": "rolling-rack",
             "hors-baie": "not-racked", "hors-site": "off-site"}


def cell(v):
    """A fleet.json value as a table cell: never empty, never a column break."""
    v = str(v or "").strip().replace("|", "/").replace("\n", " ")
    return v or "—"


def gen_layout(block):
    """The devices of one place, straight from fleet.json. VMs and BMCs have no
    row: each lives inside a machine that has one."""
    loc = LOCATIONS[block]
    racked = loc.endswith("-rack")

    def gen(src, before, os_cmd):
        devs = [d for d in src["fleet"].values()
                if d.get("location") == loc and d.get("class") not in ("vm", "bmc")]
        if not devs:
            return None, [f"no device in fleet.json at {loc}"], "devices"
        if racked:
            devs.sort(key=lambda d: (d.get("rackOrder") is None, d.get("rackOrder") or 0, d["name"]))
        else:
            devs.sort(key=lambda d: d["name"])
        rows, notes = [], []
        for d in devs:
            model = d.get("model") or ""
            if d.get("count") and int(d["count"]) > 1:
                model = f"{model} ×{d['count']}".strip()
            row = [f"`{d['name']}`"]
            if racked:
                if d.get("rackOrder") is None:
                    notes.append(f"{d['name']}: in {loc} with no rackOrder")
                row.append(cell(d.get("rackOrder")))
            row += [cell(d.get("class")), cell(model), cell(go(d.get("spec") or ""))]
            if racked:
                row.append(cell(d.get("power")))
            rows.append(row)
        return rows, notes, "devices"
    return gen


GENERATORS = {"hotes": gen_hosts, "bmc": gen_bmc, "lan": gen_lan, "noeuds": gen_nodes,
              "cronicle": gen_cronicle, **{b: gen_layout(b) for b in LOCATIONS}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--doc", required=True)
    ap.add_argument("--dns")
    ap.add_argument("--dhcp")
    ap.add_argument("--nixos")
    ap.add_argument("--fleet")
    ap.add_argument("--os-cmd")
    ap.add_argument("--k8s-cmd", help="kubectl: without it, the nodes table is kept")
    ap.add_argument("--pins", help="nixos-iac pins.nix: the auto:k3s inline value")
    ap.add_argument("--cronicle", help="k3s-iac cronicle/evenements: without it, the auto:cronicle table is kept")
    ap.add_argument("--placement", help="placement.py's output: where the movable VMs run tonight")
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args()

    if a.placement:
        try:
            PLACEMENT.update(json.load(open(a.placement)).get("vms") or {})
        except (OSError, ValueError):
            pass   # no measurement yet: movable VMs read « VM, movable »
    doc = open(a.doc).read()
    present = [n for n in STARTS if find_block(doc, n)]
    inline = [n for n in INLINE if find_block(doc, n)]
    if a.check:
        bad, said = 0, []
        for n in present + inline:
            b = find_block(doc, n)
            if fingerprint(b[2]) != b[3]:
                bad += 1
                said.append(f"{n}: the generated table was edited by hand (fingerprint {fingerprint(b[2])} ≠ {b[3]}) — "
                            "fix the source (DNS, fleet.json, nixos-iac) or the prose outside the block")
            else:
                said.append(f"{n}: block intact")
        print("; ".join(said) or "tables: no auto block")
        return 3 if bad else 0
    if not present and not inline:
        # the document has no block (yet): nothing to generate, that is not a failure
        print("tables: no auto block in the document — nothing to generate")
        return 0
    said, new = [], doc
    # The inline values first: a missing source keeps the written value
    # (never a blank in place of a fact), and says so.
    for n in inline:
        b = find_block(new, n)
        v, note = VALUES[n](a)
        if v is None:
            said.append(f"{n}: unchanged ({note})")
            continue
        if v == b[2] and fingerprint(b[2]) == b[3]:
            said.append(f"{n}: unchanged")
            continue
        said.append(f"{n}: regenerated ({b[2] or '—'} → {v})" if v != b[2] else f"{n}: fingerprint repaired ({v})")
        new = (new[:b[0]] + INLINE[n] + v
               + f"<!-- auto:{n} fin sha256={fingerprint(v)} -->" + new[b[1]:])
    if present:
        for k in ("dns", "dhcp", "nixos", "fleet"):
            if not getattr(a, k):
                print(f"tables: --{k} missing", file=sys.stderr)
                return 1
        src = {"dns": dns(a.dns), "lease": dhcp_lan(a.dhcp), "kea": kea_lan(a.dhcp), "nixos": nixos_hosts(a.nixos),
               "fleet": {d["name"]: d for d in json.load(open(a.fleet))["devices"]},
               "k8s": k8s_nodes(a.k8s_cmd) if a.k8s_cmd and "noeuds" in present else None,
               "cronicle": None}
        if a.cronicle and "cronicle" in present:
            try:
                src["cronicle"] = read_cronicle(a.cronicle)
            except (OSError, ValueError, KeyError) as ex:
                print(f"tables: cronicle unreadable ({ex})", file=sys.stderr)
                return 1

    for n in present:
        b = find_block(new, n)
        header = HEADERS[n]
        before = read_table(b[2])
        rows, notes, unit = GENERATORS[n](src, before, a.os_cmd)
        if rows is None:
            said.append(f"{n}: unchanged ({'; '.join(notes)})")
            continue
        table = "\n".join(
            ["| " + " | ".join(header) + " |", "|" + "---|" * len(header)]
            + ["| " + " | ".join(l) + " |" for l in rows])
        after = (new[:b[0]] + STARTS[n] + "\n" + table + "\n"
                 + f"<!-- auto:{n} fin sha256={fingerprint(table)} -->" + new[b[1]:])
        if after == new:
            said.append(f"{n}: unchanged" + (f" ({'; '.join(notes)})" if notes else ""))
            continue
        key = lambda v: re.sub(r"[`*]", "", v).split()[0] if v.strip() else v
        changed = [key(l[0]) for l in rows if [before.get(key(l[0]), {}).get(c) for c in header[1:]] != l[1:]]
        gone = sorted(set(before) - {key(l[0]) for l in rows})
        msg = f"{n}: regenerated ({len(rows)} {unit} ; changed: {', '.join(changed) or 'none'}"
        if gone:
            msg += f" ; removed: {', '.join(gone)}"
        if notes:
            msg += f" ; {'; '.join(notes)}"
        said.append(msg + ")")
        new = after
    if new != doc and a.write:
        tmp = a.doc + ".tmp"
        open(tmp, "w").write(new)
        os.replace(tmp, a.doc)
    print("; ".join(said) + ("" if a.write or new == doc else " — dry run"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
