{
  inputs,
  pkgs,
  ...
}:
{
  imports = [
    inputs.self.sharedModules.nixpkgs
    ./basic.nix
    ./editing.nix
    ./filemgr.nix
    ./treesitter.nix
    ./ui.nix
    ./lib.nix
  ];

  # the system's nixpkgs rather than nixvim's own pin, which lags behind it and
  # can hold a package that doesn't build
  nixpkgs.source = inputs.nixpkgs;

  extraPlugins = [
    pkgs.vimPlugins.tinted-nvim
  ];
  luaLoader.enable = true;
}
