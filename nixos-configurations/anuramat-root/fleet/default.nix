# the fleet's hub (overlays/fleet): every host's daemon keeps a connection to
# it, over the tailnet, and authenticates as its host with the primary user's
# ssh key, which the hub checks against that host's `clientKeys`
{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.fleet) port;
  keys = (pkgs.formats.json { }).generate "fleet-keys.json" (
    lib.mapAttrs (_: k: k.clientKeys) inputs.self.keys
  );
in
{
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ port ];

  systemd.services.fleet-hub = {
    description = "the fleet's hub";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.fleet} hub --listen [::]:${toString port} --keys ${keys}";
      DynamicUser = true;
      Restart = "always";
      RestartSec = 1;
    };
  };

  # the primary user's daemon, a user service, runs without a session
  users.users.${inputs.self.consts.user.username}.linger = true;
}
