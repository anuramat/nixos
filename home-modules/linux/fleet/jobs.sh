#!/usr/bin/env bash
# usage: fleet-jobs AGENT JOBS
# the units running under the systemd of the agent user AGENT (`systemd-run
# --user` jobs, scopes, custom slices), as [{unit, started, eta, desc,
# owner}], eta, desc and owner being set by `job run` (overlays/agent-job.nix)
# for the jobs in the directory JOBS; units are read from the world-readable
# cgroupfs, so it needs neither the agent's user bus nor its ssh key; and each
# job that has finished since the last run is announced to its owner and
# watchers (`job watch`), see fleet-job-finished; the ones seen so far are in
# $XDG_STATE_HOME/fleet/jobs-notified, as NAME MTIME of their result
agent=$1 jobs=$2
# jobs exist only on agent hosts, the only ones with an agent user
u=$(id -u "$agent" 2>/dev/null) || {
	echo '[]'
	exit 0
}
host=$(uname -n)

notified=${XDG_STATE_HOME:-$HOME/.local/state}/fleet/jobs-notified
mkdir -p "${notified%/*}"
# the first run only takes note of the jobs that have finished by then
[ -e "$notified" ] || first=1
touch "$notified"
results=$(for r in "$jobs"/*/result; do
	[ ! -e "$r" ] || { d=${r%/result} && echo "${d##*/} $(stat -c %Y "$r")"; }
done | sort)
[ "${first-}" != "" ] || comm -13 "$notified" <(echo "$results") | while read -r name _; do
	[ "$name" != "" ] || continue
	j=$jobs/$name
	mapfile -t sessions < <(cat "$j/owner" "$j/watchers" 2>/dev/null | sort -u)
	fleet-job-finished "$host:$name" "$(head -1 "$j/result")" "$(head -1 "$j/desc" 2>/dev/null)" "${sessions[@]}"
done
echo "$results" >"$notified"

# every cgroup with processes, minus the manager itself and its dbus
root=/sys/fs/cgroup/user.slice/user-$u.slice/user@$u.service
{ [ ! -d "$root" ] || find "$root" -name cgroup.procs -not -path '*/init.scope/*' -not -path '*/session.slice/*'; } \
	| while read -r f; do
		d=${f%/cgroup.procs}
		pid=$(head -1 "$f" 2>/dev/null) && [ "$pid" != "" ] || continue
		# a time that, unlike the elapsed one, doesn't change from run to run
		lstart=$(ps -o lstart= -p "$pid") || continue
		started=$(date -d "$lstart" +%s)
		unit=${d##*/} eta="" desc="" owner=""
		if [[ $unit =~ ^job-(.*)\.service$ ]]; then
			j=$jobs/${BASH_REMATCH[1]}
			eta=$(head -1 "$j/eta" 2>/dev/null) desc=$(head -1 "$j/desc" 2>/dev/null)
			owner=$(head -1 "$j/owner" 2>/dev/null)
		fi
		printf '%s\t%s\t%s\t%s\t%s\n' "$unit" "$started" "$eta" "$desc" "$owner"
	done | jq -nR '[inputs | split("\t") | {
    unit: .[0],
    started: (.[1] | tonumber),
    eta: (.[2] | tonumber? // null),
    desc: (.[3] | if . == "" then null end),
    owner: (.[4] | if . == "" then null end)
  }]'
