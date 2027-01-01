# the fleet monitor's watchapp, for the Pebble Time 2: app/ is its source, see
# the README; this host serves the rows that it shows, over http to the tailnet,
# which the phone is on, as rendered by rows.jq from this host's replica of the
# fleet's state, when they're asked for
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # also in app/src/pkjs/index.js
  port = 7471;
  inherit (inputs.self.consts.user) username;
  handler = pkgs.writeShellApplication {
    name = "fleet-pebble";
    runtimeInputs = [
      config.home-manager.users.${username}.lib.fleet.sections
      pkgs.jq
    ];
    text = ''
      # the request, up to the empty line after its headers: closing the
      # connection with a part of it unread would reset it
      while IFS= read -r line && [ "$line" != $'\r' ]; do :; done
      if rows=$(fleet-sections | jq -r -f ${./rows.jq}); then
        printf 'HTTP/1.0 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n%s' "$rows"
      else
        printf 'HTTP/1.0 503 Service Unavailable\r\n\r\n'
      fi
    '';
  };
in
{
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];

  home-manager.users.${username}.systemd.user = {
    sockets.fleet-pebble = {
      Socket = {
        ListenStream = port;
        Accept = true;
      };
      Install.WantedBy = [ "sockets.target" ];
    };
    services."fleet-pebble@" = {
      Unit.CollectMode = "inactive-or-failed";
      Service = {
        ExecStart = lib.getExe handler;
        StandardInput = "socket";
        StandardOutput = "socket";
        StandardError = "journal";
      };
    };
  };
}
