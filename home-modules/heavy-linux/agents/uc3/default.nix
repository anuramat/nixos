{
  pkgs,
  config,
  lib,
  ...
}:
let
  # uc3pull's croc, for both ends, see uc3pull.sh: without cgo it's a static
  # binary, which runs on the cluster as it is
  staticCroc = pkgs.croc.overrideAttrs (old: {
    env = (old.env or { }) // {
      CGO_ENABLED = 0;
    };
  });
  uc3pull = pkgs.writeShellApplication {
    name = "uc3pull";
    inherit (config.lib.shellcheck) excludeShellChecks;
    runtimeInputs = with pkgs; [
      coreutils
      staticCroc
      diffutils
      findutils
      gnused
      openssh
    ];
    text = builtins.readFile ./uc3pull.sh;
  };
in
{
  lib.uc3.stateDir = "${config.xdg.stateHome}/uc3";
  # for the agents, to whom `uc3` is the hub (see sandbox.nix): waits there
  # for jobs to leave the queue
  lib.agents.uc3wait = pkgs.writeShellApplication {
    name = "uc3wait";
    runtimeInputs = [ pkgs.openssh ];
    text = ''
      export UC3_HUB=wait
      # shellcheck disable=SC2029 # the hub takes the ids as they are
      exec ssh uc3 "$@"
    '';
  };

  home.packages = [ uc3pull ];

  # `ssh uc3` logs in by itself: ssh runs this before it looks for the master
  programs.ssh.settings.uc3-login.header =
    "Match originalhost uc3 exec \"STATE_DIRECTORY=${config.lib.uc3.stateDir} ${lib.getExe config.lib.uc3.login}\"";

  systemd.user.services.uc3-master = {
    Unit.Description = "shared ssh master for uc3";
    Service = {
      # ssh -f returns once logged in, so `systemctl start` blocks on the login
      Type = "forking";
      Environment = [
        "SSH_ASKPASS=${config.home.profileDirectory}/bin/uc3-askpass"
        "SSH_ASKPASS_REQUIRE=force"
      ];
      ExecStart = config.lib.uc3.master;
      StateDirectory = "uc3";
    };
  };
}
