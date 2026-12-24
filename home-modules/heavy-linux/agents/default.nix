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
    ./memory.nix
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
    # a directory per topic, for the sessions of `agent-spawn --scratch`; a
    # session started in one is blind, see sandbox.nix
    scratchDir = "${config.xdg.stateHome}/agent-scratch";
  };

  # must exist before an agent starts, or the sandbox skips their binds
  systemd.user.tmpfiles.rules = [
    "d ${config.lib.agents.userSharedDir} - - - -"
    "d ${config.lib.agents.scratchDir} - - - -"
  ];

  home = {
    packages = with pkgs; [
      inspector
    ];
  };
}
