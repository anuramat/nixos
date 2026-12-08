{
  config,
  pkgs,
  ...
}:
{
  home.sessionVariables = {
    IPYTHONDIR = "${config.xdg.configHome}/ipython"; # ~/.ipython/; mixes configs with data
    PYTHONPYCACHEPREFIX = "${config.xdg.cacheHome}/python";
    PYTHONUSERBASE = "${config.xdg.dataHome}/python";
    PYTHON_HISTORY = "${config.xdg.stateHome}/python_history"; # ~/.python_history; flat, since python doesn't create the parent dir
  };
  programs = {
    matplotlib.enable = true;
    uv.enable = true;
  };
  home.packages = with pkgs; [
    python3Packages.ptpython
  ];
}
