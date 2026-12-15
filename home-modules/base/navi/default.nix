{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  # a variable is shared by the cheats of its tag, whatever file they are in
  hosts = pkgs.writeTextDir "hosts.cheat" ''
    % tools

    ; the physical machines, i.e. the hosts with a desktop
    $ local_host: printf '%s\n' ${
      inputs.self.hosts
      |> lib.filterAttrs (_: h: h.local)
      |> lib.attrNames
      |> toString
    }
  '';
in
{
  programs.navi = {
    enable = true;
    enableBashIntegration = false;
    settings = {
      cheats.paths = [
        "${./cheats}"
        "${hosts}"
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
}
