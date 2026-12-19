# Nightly task: reconcile current-state.md with the IaC repos

You are running headless inside the nightly diagram job (Session A), in
the CURRENT WORKING DIRECTORY, which holds the four private IaC repos
(nixos-iac, k3s-iac, aws-iac, cloudflare-iac), the other repos you may need
as evidence (pfsense-iac, ha-iac, labodeludo.dev, mcp-servers) and labo.
Each one is a detached checkout of origin's default branch as fetched
tonight, so what you read is what is merged and nothing else. Work only with paths relative to it — `labo/...`,
`nixos-iac/...` — and never `cd` elsewhere: labo here is a private copy
made for this session, and any other checkout of it belongs to a person. The
job's drift gate has already confirmed the repos match the live
infrastructure tonight, so "what the repos say" and "what is running" are
the same thing.

## Your one deliverable

Edit `labo/current-state.md` — and ONLY that file — so
it no longer contradicts the repos. Do not commit; the driver script
commits exactly that file after you finish.

## How to work

- The file's own convention (its header) applies to you: **current state
  only, fix in place** — rewrite the wrong sentence or mermaid node, never
  append an update block or a dated narrative.
- Look for contradictions, not omissions: hosts that changed role, services
  that moved node, retired components still described, counts that are off,
  mermaid nodes/edges that no longer exist in the manifests or configs.
  Adding brand-new sections is out of scope.
- If you find no contradiction, change nothing and say so.
- Check the mermaid blocks especially — they carry hostnames, IPs, pins and
  paths that all have a source of truth in one of the four repos.

## Hard rules

1. Touch only `labo/current-state.md`.
2. **Never modify the "Last verified against the live network" line** — it
   is human-owned. Instead, create or update a line directly below it:
   `Last reconciled against the IaC repos: YYYY-MM-DD (automated).`
3. This is a PRIVATE file — real hostnames and addresses are correct here;
   do not sanitize anything.
4. Cite your evidence to yourself before each edit: only change a statement
   you can point to a specific file in a repo contradicting it. When the
   repos are silent on a claim (physical cabling, historical notes, Kuma
   monitor numbers), leave it alone.
5. Keep edits minimal and surgical; preserve the file's voice and layout.
6. The « Physical layout » section (physical-layout.md until 2026-12-12)
   describes **physical reality**: which box sits in which rack, what is
   plugged into which UPS, cable runs, port counts, hardware models. No repo
   proves or disproves any of that — leave it exactly as it is, even if it
   looks odd, and mention what looks stale in your report instead. What you
   can fix there is identity and existence: a machine that no longer exists
   under that name, one described as running what it no longer runs, a
   wrong node or Pi count, a superseded name. When the name changed but the
   box did not move, say so in place, as one fact.

Report at the end, in one short paragraph per change: what contradicted
what (file vs file), and what you rewrote. If nothing contradicted, one
line saying the doc already matches the repos.
