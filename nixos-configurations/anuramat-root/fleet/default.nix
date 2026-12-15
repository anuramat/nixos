# the fleet monitor's hub (home-modules/heavy-linux/desktop/noctalia/fleet-monitor):
# the other hosts push their sections here, and read each other's, and uc3's,
# from here, over ssh, as the primary user, with `fleet-hub`; the sections are
# kept in /run/fleet, so they aren't written to a disk
{
  config,
  inputs,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.user) username;
  uc3 = config.users.users.${inputs.self.consts.uc3.hub.username}.home + "/.local/state/uc3";
  # etime.jq is there
  monitor = ../../../home-modules/heavy-linux/desktop/noctalia/fleet-monitor;
  hub = pkgs.writeShellApplication {
    name = "fleet-hub";
    inherit (inputs.self.consts) excludeShellChecks;
    runtimeInputs = with pkgs; [
      coreutils
      jq
    ];
    # usage: fleet-hub push HOST | get SECTION | refresh
    text = ''
      d=/run/fleet
      case $1 in
      # the section of HOST, from stdin
      push)
        [[ $2 =~ ^[a-z0-9-]+$ ]] || exit 2
        cat >"$d/.$2" && mv "$d/.$2" "$d/$2.json"
        ;;
      # the section of a host, as of its last push, or of uc3, from the hub's
      # snapshot (../uc3), which someone is watching, then
      get)
        if [ "$2" = uc3 ]; then
          touch /run/uc3/watched
          err=$(tail -n 1 ${uc3}/status.err 2>/dev/null) || :
          # before the first successful fetch there's nothing to show but its error
          if [ -e ${uc3}/status ]; then
            jq -Rs -L ${monitor} -f ${./uc3.jq} --argjson at "$(stat -c %Y ${uc3}/status)" --arg err "$err" ${uc3}/status
          else
            jq -n --arg err "$err" '{err: ($err | if . == "" then null end)}'
          fi
        # a host pushes every 20 seconds, at least
        elif at=$(stat -c %Y "$d/$2.json" 2>/dev/null) && (($(date +%s) - at < 60)); then
          jq -c --argjson at "$at" '. + {at: $at}' "$d/$2.json"
        else
          echo '{"offline": true}'
        fi
        ;;
      # has the hub fetch uc3's snapshot as soon as the cluster allows, and
      # waits for that
      refresh)
        old=$(stat -c %Y ${uc3}/status 2>/dev/null) || :
        touch /run/uc3/refresh
        for _ in {1..45}; do
          [ "$(stat -c %Y ${uc3}/status 2>/dev/null)" = "$old" ] || break
          sleep 1
        done
        ;;
      esac
    '';
  };
in
{
  users.users.${username}.packages = [ hub ];
  systemd.tmpfiles.rules = [ "d /run/fleet 0700 ${username} users -" ];
}
