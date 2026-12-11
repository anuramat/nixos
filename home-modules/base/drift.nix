{
  lib,
  config,
  pkgs,
  ...
}:
{
  options.drift = {
    # APP -> script that prints the settings that APP has changed at runtime,
    # and that this config doesn't declare
    scripts = lib.mkOption {
      type = with lib.types; attrsOf lines;
      default = { };
    };
    # runs the scripts of the given apps, or of every app; see `just drift`
    command = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
    };
  };

  config.drift.command = pkgs.writeShellApplication {
    name = "drift";
    text = ''
      [ $# -gt 0 ] || set -- ${toString (lib.attrNames config.drift.scripts)}
      for app; do
        echo "# $app"
        case $app in
        ${
          config.drift.scripts
          |> lib.mapAttrsToList (app: script: "${app})\n${script};;")
          |> lib.concatStringsSep "\n"
        }
        esac
      done
    '';
  };
}
