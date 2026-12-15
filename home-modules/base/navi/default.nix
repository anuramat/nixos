{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  # TAG -> cheats and pickers of the commands that only some hosts have, set by
  # the modules that define them; the ones for every host are in ./cheats; a
  # picker is shared by the cheats of its tag, whatever file they are in
  options.navi.cheats = lib.mkOption {
    type = with lib.types; attrsOf lines;
    default = { };
  };

  config = {
    navi.cheats.tools = ''
      ; the physical machines, i.e. the hosts with a desktop
      $ local_host: printf '%s\n' ${
        inputs.self.hosts
        |> lib.filterAttrs (_: h: h.local)
        |> lib.attrNames
        |> toString
      }
    '';
    programs.navi = {
      enable = true;
      enableBashIntegration = false;
      settings = {
        cheats.paths = [
          "${./cheats}"
          "${pkgs.writeTextDir "modules.cheat" (
            lib.concatMapAttrsStringSep "\n" (tag: cheats: "% ${tag}\n\n${cheats}") config.navi.cheats
          )}"
        ];
        # keep-right cuts the tags off; select-1 skips the finder when the query has a single match
        finder.overrides = "--no-keep-right --select-1";
      };
    };
    # ctrl-g, the widget's own key, is zellij's unlock key;
    # unquoted, bash expands every & in the snippet to the query it replaces
    programs.bash.initExtra = ''
      eval "$(navi widget bash | sed -e 's/\\C-g/\\eg/' -e 's|/\$replacement}|/"$replacement"}|')"
    '';
  };
}
