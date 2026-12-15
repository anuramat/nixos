#!/usr/bin/env bash
# run by uc3-status.service: snapshot of the cluster for the fleet monitor and
# the terminal -- `sinfo_t_idle`, a `---` line, then our jobs as
# `ID|PARTITION|STATE|TIME|LIMIT|REASON|NAME`; a failed fetch keeps the
# previous snapshot

set -euo pipefail

# the fleet monitor shows the last line of this; empty after a successful
# fetch. Not the unit's StandardError: systemd opens that before it creates
# the state directory
exec 2>"$STATE_DIRECTORY/status.err"
uc3ctl 'sinfo_t_idle && echo --- && squeue --me -h -o "%i|%P|%T|%M|%l|%R|%j"' >"$STATE_DIRECTORY/status.tmp"
mv "$STATE_DIRECTORY/status.tmp" "$STATE_DIRECTORY/status"
