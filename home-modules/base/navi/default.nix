{
  programs.navi = {
    enable = true;
    enableBashIntegration = false;
    settings = {
      cheats.paths = [ "${./cheats}" ];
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
