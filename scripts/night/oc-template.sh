#!/usr/bin/env bash
# oc-template.sh seed <template> <home>: copies an already completed install into <home>/.config/opencode
# oc-template.sh keep <template> <home>: keeps the one in <home> as the template, if the template is missing
#
# Why (2026-12-09): every night session starts from an empty HOME, to
# isolate OpenCode from Ludo's. In an empty HOME, OpenCode installs
# @opencode-ai/plugin IN THE BACKGROUND (npm, ~125 MB) during the first batch,
# and the phase that follows the download makes the process climb by about
# 300 MB/s up to 4–12 GiB. Seen at 04:45:30 (night) and 14:40:30Z (trial):
# each time right after the download finished; qwen4's answer in progress
# was normal. The four known swellings all fell within the first two minutes
# of a session, none in the fifty or so batches that followed. With a seeded
# template: no npm activity, no swelling.
#
# The template holds for ONE OpenCode version ("version" file): after an
# update, the next session installs once (under the memory guard) and its
# complete install becomes the new template.
set -u
action="$1"; tpl="$2"; cfg="$3/.config/opencode"
voc=$(opencode --version 2>/dev/null | head -1)
[ -n "$voc" ] || exit 0

case "$action" in
  seed)
    [ -s "$tpl/version" ] && [ "$(cat "$tpl/version")" = "$voc" ] || exit 0
    mkdir -p "$cfg"
    cp -a "$tpl/." "$cfg/" && rm -f "$cfg/version"
    ;;
  keep)
    [ -s "$tpl/version" ] && [ "$(cat "$tpl/version")" = "$voc" ] && exit 0
    # package-lock.json is written at the END of the install: without it, the install is incomplete
    [ -s "$cfg/package-lock.json" ] && [ -d "$cfg/node_modules/@opencode-ai/plugin" ] || exit 0
    mkdir -p "$(dirname "$tpl")"
    tmp=$(mktemp -d "$(dirname "$tpl")/.template.XXXXXX") || exit 0
    cp -a "$cfg/." "$tmp/" && echo "$voc" > "$tmp/version" || { rm -rf "$tmp"; exit 0; }
    rm -rf "$tpl" && mv "$tmp" "$tpl"
    ;;
esac
exit 0
