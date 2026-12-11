{
  programs.navi = {
    enable = true;
    enableBashIntegration = false;
    settings = {
      # keep-right cuts the tags off
      finder.overrides = "--no-keep-right";
    };
  };
  # ctrl-g, the widget's own key, is zellij's unlock key
  programs.bash.initExtra = ''
    eval "$(navi widget bash | sed 's/\\C-g/\\eg/')"
  '';
}
