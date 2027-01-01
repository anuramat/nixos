# `fleet get`'s state -> the monitor's sections (see
# heavy-linux/desktop/noctalia/fleet-monitor): one per host in $hosts, in that
# order, then uc3's, from $uc3/uc3, and the tokens'; a host that isn't online is
# greyed out, with the age of its newest data; with $cut, the error of this
# host's connection to the hub, the sections of the others, as of when it was
# cut off, show it

include "host";
include "uc3";
include "usage";

. as $s
| ($s["fleet/online"].value // {}) as $online
| [$hosts[] as $h
  | [$s | to_entries[] | select(.key | startswith("\($h)/"))] as $keys
  | ($keys | map({key: (.key | ltrimstr("\($h)/")), value: .value.value}) | from_entries) as $d
  | ($online[$h] != null) as $up
  | {name: $h, offline: ($up | not)}
    + if $keys == [] then {} else $d | host end
    + if $up then {} else {at: ($keys | map(.value.at) | max)} end
    + if $cut != "" and $h != $hosts[0] then {err: $cut} else {} end]
+ [{name: "uc3", offline: ($online[$uc3] == null)} + ($s["\($uc3)/uc3"].value // {} | uc3)]
+ [{name: "tokens"} + ([$s | to_entries[] | select(.key | endswith("/usage")) | .value.value] | usage)]
