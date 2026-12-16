# routes desktop notifications to wherever the user is: the fleet's active
# host (overlays/fleet), or the phone, over tgfy; shows the ones that other
# hosts route here
{
  config,
  lib,
  pkgs,
  osConfig ? null,
  ...
}:
let
  notify-forward = pkgs.writers.writePython3Bin "notify-forward" {
    libraries = with pkgs.python3Packages; [
      jeepney
      pillow
    ];
    flakeIgnore = [
      "E501"
      "W503"
    ];
    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [
        pkgs.fleet
        config.lib.tgfy.package
      ])
    ];
  } (builtins.readFile ./notify-forward.py);
in
{
  config = lib.mkIf (osConfig != null) {
    fleet.handlers.notification = "${lib.getExe notify-forward} show";

    systemd.user.services.notify-forward = {
      Unit = {
        Description = "route desktop notifications to wherever the user is";
        After = [ config.wayland.systemd.target ];
        PartOf = [ config.wayland.systemd.target ];
      };
      Service = {
        ExecStart = "${lib.getExe notify-forward} ${osConfig.networking.hostName}";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ config.wayland.systemd.target ];
    };
  };
}
