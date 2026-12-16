# `fleet get`'s state -> the monitor's sections (see default.nix): one per
# host in $hosts, in that order, then uc3's, from $uc3/uc3, and the tokens';
# a host that isn't online is greyed out, with the age of its newest data;
# the active host ($active) is marked as such, and the others' presence shown
# unless it's active; with $cut, the error of this host's connection to the
# hub, the sections of the others, as of when it was cut off, show it

include "host";
include "uc3";
include "usage";

# the presence cell of a host, whose data is `.`
def presence($active):
  if $active then {text: "active", style: "primary"}
  else .presence | select(.)
    | [(.state | select(. != "active")), (select(.locked) | "locked")] | join(",") | select(. != "")
    | {text: ., style: "outline"}
  end;

. as $s
| ($s["fleet/online"].value // {}) as $online
| [$hosts[] as $h
  | [$s | to_entries[] | select(.key | startswith("\($h)/"))] as $keys
  | ($keys | map({key: (.key | ltrimstr("\($h)/")), value: .value.value}) | from_entries) as $d
  | ($online[$h] != null) as $up
  | {name: $h, offline: ($up | not)}
    + if $keys == [] then {} else ($d | host) as $host | $host + {cells: [$d | presence($h == $active)] + $host.cells} end
    + if $up then {} else {at: ($keys | map(.value.at) | max)} end
    + if $cut != "" and $h != $hosts[0] then {err: $cut} else {} end]
+ [{name: "uc3", offline: ($online[$uc3] == null)} + ($s["\($uc3)/uc3"].value // {} | uc3)]
+ [{name: "tokens"} + ([$s | to_entries[] | select(.key | endswith("/usage")) | .value.value] | usage)]
