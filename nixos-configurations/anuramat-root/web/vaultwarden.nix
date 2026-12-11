_:
let
  w = {
    root = "ctrl.sn";
    domain = "vault.ctrl.sn";
    port = "8082";
  };
in
{
  web.sites = [ w ];
  services.nginx.virtualHosts.${w.domain} = {
    # attachments and imports
    extraConfig = "client_max_body_size 525M;";
    # live sync
    locations."/".proxyWebsockets = true;
  };
  services.vaultwarden = {
    enable = true;
    inherit (w) domain;
    config = {
      ROCKET_ADDRESS = "127.0.0.1";
      ROCKET_PORT = w.port;
      # to register an account, allow signups until the unit is reverted:
      # `just -g signups-on`, then `just -g signups-off`
      SIGNUPS_ALLOWED = false;
    };
  };
}
