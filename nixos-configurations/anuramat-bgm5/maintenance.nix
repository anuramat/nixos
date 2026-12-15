{
  config,
  lib,
  inputs,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.user) username;
  hm = config.home-manager.users.${username};
  nixpkgs-bump = pkgs.writeShellApplication {
    name = "nixpkgs-bump";
    runtimeInputs = with pkgs; [
      config.nix.package
      git
      jq
      hm.lib.tgfy.package
    ];
    text = builtins.readFile ./nixpkgs-bump.sh;
  };
in
{
  systemd = {
    services = {
      # weekly stable bump, built here so the other hosts only download it
      nixpkgs-bump = {
        startAt = "Sat 04:00";
        serviceConfig = {
          Type = "oneshot";
          User = username;
          StateDirectory = "nixpkgs-bump";
          ExecStart = "${lib.getExe nixpkgs-bump} /etc/nixos /var/lib/nixpkgs-bump";
        };
      };
    };
    timers.nixpkgs-bump.timerConfig.Persistent = true;
  };
}
