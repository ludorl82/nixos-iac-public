#!/usr/bin/env bash
# The forced command of the Cronicle event "Architecture Refresh (prod)" —
# 05:30 local, last link in the morning chain.
#
# Triggers labodeludo.dev's `architecture.yml`, which clones the four public
# snapshots, joins them into architecture.json, stamps the drift badge from
# Kuma, builds and syncs to the prod bucket. That workflow used to fire on its
# own cron at 09:15 UTC — which is 05:15 LOCAL, i.e. before the drift checks
# and before the Nightly Diagram Sync. Every morning it sealed prod with the
# previous day's drift result and re-rendered components the sync had not
# produced yet. Running it from here, after both, is the entire point of the
# move: the order is now enforced by one scheduler instead of assumed by three.
#
# Note what this does NOT cover: merges to main still refresh prod on their
# own (deploy.yml's prod job runs the same join + stamp), deliberately kept —
# without it a content merge republishes a stale badge over the fresh one.
#
# Takes no arguments — see dispatch-drift-checks.sh for why.
set -u

export PATH="$HOME/.local/bin:/run/current-system/sw/bin:/usr/local/bin:/usr/bin:/bin"

# shellcheck source=/dev/null
. "$(dirname "$0")/gh-dispatch-lib.sh"

# `main` and not `dev`: production content comes from main, and a refresh that
# built dev would publish unmerged work to the prod bucket.
dispatch_and_wait ludorl82/labodeludo.dev architecture.yml main || exit 1

# The workflow pushes its own Kuma heartbeat ("architecture-nightly"), which
# is absence-shaped and so now also covers "Cronicle never fired". Nothing to
# add here.
echo "arch refresh: prod rebuilt from the current snapshots"

# What Bob knows, on the same daily beat: the dispatch (what moved in the
# fleet since yesterday) and the suggested questions. Both used to ride along
# on the WEEKLY redraw, which made a "dépêche de la nuit" that was rewritten
# once a week — and left both behind a gate about public snapshots that has
# nothing to do with either of them.
#
# Called from here rather than given its own Cronicle event because a new
# event needs its own forced-command SSH key and its own Cronicle secret,
# while this is already the daily chain's last link and runs immediately
# after the data it reads was rebuilt. Separate files, separate deliverables;
# only the trigger is shared. It pushes its own Kuma heartbeat, so a failure
# is visible as absence and not only as a red Cronicle run.
#
# « Bob l'a essayé » runs FIRST: when the bench measured a model that has no
# test cast yet, bob-essai.sh builds one and merges it to the site's dev
# branch once the site's full build passed. The sync below then publishes it
# to main with the morning's data (publish_to_main lets the test's files
# travel alone). Here for the same reason as the sync: no new key. The bench
# runs at 03:30, well before this. NOT fatal: a test that cannot be built
# must not stop the sync or turn the refresh red. It alarms on its own Kuma
# monitor, and its output is in this run's log.
"$(dirname "$0")/bob-essai.sh" || echo "arch refresh: bob-essai failed (not fatal here; see its Kuma monitor)"

rc=0
"$(dirname "$0")/daily-bob-sync.sh" || rc=1

# Once a month, Opus reads the test casts that went out unread. Called every
# morning: essais-audit.sh itself decides whether there is anything to read
# and whether the last review is old enough, and most mornings it only says
# so. Not fatal here; it has its own Kuma monitor.
"$(dirname "$0")/essais-audit.sh" || echo "arch refresh: essais-audit red or failed (not fatal here; see its Kuma monitor)"

exit "$rc"
