{ config, pkgs, ... }:
{
  imports = [
    ./decide.nix
    ./feedback.nix
    ./frontends
    ./gh-draft
    ./hostrun
    ./instructions.nix
    ./jobs.nix
    ./notify
    ./relay
    ./sandbox.nix
    ./sessions
    ./skills
    ./uc3
    ./zotero
  ];

  lib.agents = {
    # where the user drops files for agents to read
    userSharedDir = "${config.home.homeDirectory}/shared";
  };

  # must exist before an agent starts, or the sandbox skips its bind
  systemd.user.tmpfiles.rules = [ "d ${config.lib.agents.userSharedDir} - - - -" ];

  home = {
    packages = with pkgs; [
      inspector
    ];
  };
}
