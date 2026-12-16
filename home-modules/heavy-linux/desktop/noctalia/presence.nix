# this host's presence in the fleet (overlays/fleet): HOST/presence =
# {state, locked, since}, `state` being active, idle after a minute without
# input, or away after ten, `locked` whether the session is, and `since` the
# time of the last change of `state`; the active host, which notifications go
# to, is chosen by it; noctalia's own idle behaviors would fade the screen
# out before each, so swayidle tells the idle time instead; the host is away
# once the graphical session ends
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # usage: fleet-presence active|idle|away|lock|unlock
  presence = pkgs.writeShellApplication {
    name = "fleet-presence";
    runtimeInputs = with pkgs; [
      coreutils
      fleet
      jq
      util-linux
    ];
    text = ''
      # a read-modify-write, and hooks can come at once
      exec 9>"$XDG_RUNTIME_DIR/fleet-presence.lock"
      flock 9
      key=$(uname -n)/presence
      fleet get "$key" | jq -c --arg key "$key" --arg to "$1" '
        (.[$key].value // {state: "active", locked: false, since: (now | floor)}) as $p
        | if $to == "lock" then $p + {locked: true}
          elif $to == "unlock" then $p + {locked: false}
          elif $p.state == $to then $p
          else $p + {state: $to, since: (now | floor)} end' |
        fleet set --now presence
    '';
  };
  run = args: "${lib.getExe presence} ${args}";
in
{
  programs.noctalia.settings.hooks = {
    session_locked = [ (run "lock") ];
    session_unlocked = [ (run "unlock") ];
  };

  systemd.user.services.fleet-presence = {
    Unit = {
      Description = "this host's presence in the fleet";
      After = [
        config.wayland.systemd.target
        "fleet.service"
      ];
      PartOf = [ config.wayland.systemd.target ];
    };
    Service = {
      ExecStartPre = "-${run "active"}";
      ExecStart = lib.escapeShellArgs [
        (lib.getExe pkgs.swayidle)
        "-w"
        "timeout"
        "60"
        (run "idle")
        "resume"
        (run "active")
        "timeout"
        "600"
        (run "away")
        "resume"
        (run "active")
      ];
      ExecStopPost = "-${run "away"}";
      Restart = "on-failure";
      RestartSec = 5;
    };
    Install.WantedBy = [ config.wayland.systemd.target ];
  };
}
