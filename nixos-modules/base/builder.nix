{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.lib.hosts) keyFiles;
  inherit (inputs.self.consts.builder) username;
  inherit (inputs.self.hosts.${config.networking.hostName}) builder;
in
{
  config = lib.mkIf (builder != null) {
    users.users.${username} = {
      isNormalUser = true;
      createHome = false;
      home = "/var/empty";
      group = username;
      openssh.authorizedKeys = {
        inherit keyFiles;
      };
    };
    users.groups.${username} = { };
    # the GC keeps the build-time dependencies of everything live, so that a
    # default builder doesn't fetch or build them again
    nix.settings.keep-outputs = builder == "default";
    services.openssh.settings.AllowUsers = [
      username
    ];
  };
}
