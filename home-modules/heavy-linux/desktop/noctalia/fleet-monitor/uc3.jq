# anuramat-root/uc3, {at, err, snapshot}: the uc3 hub's snapshot, taken at
# `at`: `Partition cpu_il   :   3 nodes idle` lines, then a `---` line, then
# the jobs, see nixos-configurations/anuramat-root/uc3/hub.py; other lines are
# skipped; and the last fetch's error -> the uc3 section's rows and error: our
# jobs, each with the session that submitted it, if one is known to, then the
# GPU partitions with idle nodes, as rows

include "etime";

# before the first successful fetch there's nothing to show but its error
def uc3:
  .at as $at
  | {err} + (.snapshot | if . == null then {} else
  ("\n" + . + "\n" | capture("^(?<head>.*?)\n---\n(?<tail>.*)$"; "p")) as $s
  | {
    at: $at,
    children: (
      [$s.tail | split("\n")[] | split("|") | select(length >= 8) | {cells: [
        # a name can have a `|` of its own
        {text: (.[7:] | join("|")), width: 20},
        {text: .[1], style: "on_surface_variant"},
        # running: the elapsed time, pending: why, else the state
        if .[2] == "RUNNING" then {since: ($at - (.[3] | etime))}
        elif .[2] == "PENDING" then
          {text: "pending: \(.[5] | ltrimstr("(") | rtrimstr(")"))", style: "outline", width: 25}
        else {text: .[2] | ascii_downcase, style: "outline"}
        end,
        (.[6] | select(. != "") | {text: ., style: "outline"})
      ]}]
      + [$s.head | capture("Partition\\s+(?<p>\\S+)\\s*:\\s*(?<n>\\d+) nodes idle"; "g")
        | select(.n != "0" and (.p | contains("gpu")))
        | {cells: [{text: "\(.p)(\(.n))", style: "outline"}]}]
    )
  } end);
