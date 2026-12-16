# the fleet monitor's hub (home-modules/heavy-linux/desktop/noctalia/fleet-monitor):
# the other hosts push their sections here, and read each other's, this
# host's own, and uc3's, from here, over ssh, as the primary user, with
# `fleet-hub`; the sections are kept in /run/fleet, so they aren't written to
# a disk
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.user) username;
  inherit (config.networking) hostName;
  uc3 = config.users.users.${inputs.self.consts.uc3.hub.username}.home + "/.local/state/uc3";
  # host.jq and etime.jq are there
  monitor = ../../../home-modules/heavy-linux/desktop/noctalia/fleet-monitor;
  # sessions.jq, which host.jq includes
  sessions = ../../../home-modules/heavy-linux/agents/sessions;
  hub = pkgs.writeShellApplication {
    name = "fleet-hub";
    inherit (inputs.self.consts) excludeShellChecks;
    runtimeInputs = with pkgs; [
      coreutils
      jq
    ];
    # usage: fleet-hub push HOST | get
    text = ''
      d=/run/fleet
      # uc3's section, from the hub's snapshot (../uc3), which someone is
      # watching, then
      uc3() {
        touch /run/uc3/watched
        err=$(tail -n 1 ${uc3}/status.err 2>/dev/null) || :
        # before the first successful fetch there's nothing to show but its error
        if [ -e ${uc3}/status ]; then
          jq -Rs -L ${monitor} -f ${./uc3.jq} --argjson at "$(stat -c %Y ${uc3}/status)" --arg err "$err" ${uc3}/status
        else
          jq -n --arg err "$err" '{err: ($err | if . == "" then null end)}'
        fi
      }
      case $1 in
      # the section of HOST, from stdin
      push)
        [[ $2 =~ ^[a-z0-9-]+$ ]] || exit 2
        cat >"$d/.$2" && mv "$d/.$2" "$d/$2.json"
        ;;
      # {sections: NAME -> SECTION}: every host's, as of its last push, this
      # one's, probed by the monitor's probe script, from stdin, and uc3's
      get)
        # a bash of its own, as the probe is written for one without errexit
        if out=$(bash); then
          jq -nR -L ${monitor} -L ${sessions} -f ${monitor}/host.jq <<<"$out" >"$d/.$$" && mv "$d/.$$" "$d/${hostName}.json"
        fi
        {
          for h in ${lib.attrNames inputs.self.hosts |> lib.concatStringsSep " "}; do
            # a host pushes every 20 seconds, at least
            if at=$(stat -c %Y "$d/$h.json" 2>/dev/null) && (($(date +%s) - at < 60)); then
              jq -c --arg h "$h" --argjson at "$at" '{($h): (. + {at: $at})}' "$d/$h.json"
            else
              jq -nc --arg h "$h" '{($h): {offline: true}}'
            fi
          done
          uc3 | jq -c '{uc3: .}'
        } | jq -cs '{sections: add}'
        ;;
      esac
    '';
  };
in
{
  users.users.${username}.packages = [ hub ];
  systemd.tmpfiles.rules = [ "d /run/fleet 0700 ${username} users -" ];
}
