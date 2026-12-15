# Zotero runs headless while its GUI is closed, so that the library on this
# host is always in sync. The two can't share the profile, so `zotero` stops
# the daemon first, and the GUI brings it back on exit.
{ lib, pkgs, ... }:
let
  zotero = lib.getExe pkgs.zotero;
  systemctl = "${lib.getExe' pkgs.systemd "systemctl"} --user";
in
{
  systemd.user.services.zotero-daemon = {
    Unit.Description = "Zotero, headless";
    Service = {
      # home-manager starts the unit on every switch, even with the GUI open
      ExecCondition = "${lib.getExe pkgs.bash} -c '! ${systemctl} -q is-active zotero'";
      Environment = "MOZ_HEADLESS=1";
      # stopped by a SIGTERM that Zotero doesn't handle, and there is no other
      # way to make it quit: it checks the database on the next start instead
      ExecStart = zotero;
    };
    Install.WantedBy = [ "default.target" ];
  };

  home.packages = [
    (lib.hiPrio (
      pkgs.writeShellScriptBin "zotero" ''
        # a running GUI takes the arguments over
        ${systemctl} -q is-active zotero && exec ${zotero} "$@"
        ${systemctl} stop zotero-daemon
        exec ${lib.getExe' pkgs.systemd "systemd-run"} --user --quiet --collect \
          --expand-environment=no --unit zotero \
          -p ExecStopPost='${systemctl} start --no-block zotero-daemon' ${zotero} "$@"
      ''
    ))
  ];
}
