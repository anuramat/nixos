#!/usr/bin/env bash
# usage: fleet-job-finished JOB RESULT DESC [SESSION...]
# announces the end of the job JOB (HOST:NAME, or uc3:JOBID): a message
# <job-finished job="JOB" desc="DESC">RESULT</job-finished> to each SESSION
# (HOST:PROJECT:ID, its owner and watchers), kept for a day while its host is
# offline, and a desktop notification on the active host; none while the user
# is away: the sessions report what matters
job=$1 result=$2 desc=$3
shift 3

message=$(jq -nr --arg job "$job" --arg desc "$desc" --arg result "$result" \
	'"<job-finished job=\"\($job)\"\(if $desc == "" then "" else " desc=\"\($desc)\"" end)>\($result)</job-finished>"')
for s in "$@"; do
	IFS=: read -r to project id <<<"$s"
	# queued, unless delivered at once, is just as good
	jq -n --arg project "$project" --arg id "$id" --arg message "$message" '{$project, $id, $message}' \
		| fleet send -t 0 "$to" agent.message || (($? == 1)) || echo "$job: $s refused the message" >&2
done

active=$(fleet active)
[ "$active" = "" ] || jq -n --arg origin "${job%%:*}" --arg desc "$desc" --arg message "$job: $result" \
	'{$origin, title: (if $desc == "" then null else $desc end), $message}' \
	| fleet send -t 0 --ttl 60 "$active" notification || (($? == 1)) || echo "$job: $active refused the notification" >&2
