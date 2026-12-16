#!/usr/bin/env bash
# the live zellij sessions, minus the exited (resurrectable) ones, as
# [{name, clients, panes}], `panes` being what the programs in the terminal
# panes report about themselves (OSC 7501), by pane id, for the panes that do;
# a hung session would block the script; without sessions, both fail
{ timeout 5 zellij list-sessions -n 2>/dev/null || :; } | { grep -v EXITED || :; } | while read -r s _; do
	clients=$(timeout 5 zellij -s "$s" action list-clients | tail -n +2 | wc -l)
	timeout 5 zellij -s "$s" action list-panes -j \
		| jq -c --arg s "$s" --argjson clients "$clients" '{
      name: $s,
      clients: $clients,
      panes: map(select((.is_plugin | not) and (.program_status // [] | length > 0))
        | {key: (.id | tostring), value: .program_status}) | from_entries
    }'
done | jq -s .
