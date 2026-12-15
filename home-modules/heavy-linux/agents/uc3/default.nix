{
  pkgs,
  config,
  lib,
  ...
}:
let
  inherit (config.lib.shellcheck) excludeShellChecks;

  mkScript =
    name: file: runtimeInputs:
    pkgs.writeShellApplication {
      inherit name runtimeInputs excludeShellChecks;
      text = builtins.readFile file;
    };

  inherit (config.lib.uc3) login handler;
  uc3ctl = mkScript "uc3ctl" ./shim.sh [
    pkgs.coreutils
    config.lib.agents.relayClient
  ];
  uc3pull = mkScript "uc3pull" ./uc3pull.sh (
    with pkgs;
    [
      coreutils
      croc
      diffutils
      findutils
      gnused
      uc3ctl
    ]
  );
  status = mkScript "uc3-status" ./status.sh [
    pkgs.coreutils
    uc3ctl
  ];
in
{
  # for the fleet monitor, which follows uc3-status.service's
  # snapshot there
  lib.uc3.stateDir = "${config.xdg.stateHome}/uc3";

  home.packages = [
    uc3ctl
    uc3pull
  ];

  # `ssh uc3` logs in by itself: ssh runs this before it looks for the master
  programs.ssh.settings.uc3-login.header =
    "Match originalhost uc3 exec \"STATE_DIRECTORY=${config.lib.uc3.stateDir} ${lib.getExe login}\"";

  # timeout caps a call at an hour, and passes the relay's SIGTERM on to
  # everything the handler started
  agents.relays.uc3 = "${lib.getExe' pkgs.coreutils "timeout"} 3600 ${lib.getExe handler}";

  systemd.user = {
    sockets.uc3.Socket.MaxConnections = 8;
    services = {
      "uc3@".Service.StateDirectory = "uc3";
      uc3-master = {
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
      uc3-status = {
        Unit.Description = "uc3 partition and job snapshot";
        Service = {
          Type = "oneshot";
          ExecStart = lib.getExe status;
          StateDirectory = "uc3";
        };
      };
    };
    # hourly, so a flaky login can't hammer the cluster
    timers.uc3-status = {
      Timer = {
        OnCalendar = "hourly";
        # fetch on boot if the machine was off at the last full hour
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
