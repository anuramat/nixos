{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.lib) secrets;
  uc3-askpass = config.lib.uc3.askpass {
    pw = secrets.uc3-pw.path;
    totp = secrets.uc3-totp.path;
  };
  uc3Host = config.lib.uc3.host secrets.uc3-key.path;
  # NOTE hosts without an alias are explicitly listed for `wishlist`
  sshHosts =
    inputs.self.hosts
    |> lib.mapAttrs' (
      name: h:
      if h.alias != null then
        lib.nameValuePair h.alias { HostName = name; }
      else
        lib.nameValuePair name { }
    );
  # for background polling (e.g. the fleet monitor): one shared connection per
  # host, kept off interactive ssh so that bulk transfers never share it; Match
  # instead of Host blocks keeps the aliases out of completion and wishlist
  bgHosts = {
    "Match originalhost _bg-*" = {
      BatchMode = "yes";
      ConnectTimeout = 5;
      ControlMaster = "auto";
      ControlPath = "\${XDG_RUNTIME_DIR}/ssh-bg-%C";
      ControlPersist = "10m";
      # drops a master left dead by a suspend or a network change
      ServerAliveInterval = 15;
      ServerAliveCountMax = 2;
    };
  }
  // lib.mapAttrs' (
    name: _: lib.nameValuePair "Match originalhost _bg-${name}" { HostName = name; }
  ) inputs.self.hosts;
in
{
  imports = [
    inputs.self.sharedModules.uc3
    ./gui.nix
    ./bash
    ./drift.nix
    ./editor.nix
    ./git
    ./keyring.nix
    ./lib.nix
    ./misc.nix
    ./navi
    ./packages.nix
    ./readline.nix
    ./ntfy.nix
    ./tgfy.nix
    ./search.nix
    ./yazi.nix
    ./zellij.nix
  ];

  home.packages = [ uc3-askpass ];

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false; # NOTE: deprecated, removed in next release
    settings =
      sshHosts
      // bgHosts
      // {
        uc3 = uc3Host;
        # uc3 without the login that agents/uc3 puts before it: for that login
        # itself, and for logging in by hand
        "Match originalhost _uc3" = uc3Host;
      };
  };

  xdg = {
    enable = true; # set xdg basedir vars in .profile
    configFile = {
      "just/justfile".source = ./global.just; # `just -g`
      "nixpkgs/config.nix".text = # nix
        ''
          { allowUnfree = true; }
        '';
    };
  };

  home.preferXdgDirectories = true;
}
