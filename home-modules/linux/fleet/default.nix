# the fleet's daemon (overlays/fleet), on every NixOS host: it keeps this
# host's connection to the hub (`consts.fleet`, see
# nixos-configurations/anuramat-root/fleet), authenticated with the primary
# user's ssh key, and a replica of the fleet's state, which `fleet` reads and
# writes locally; the module that owns a piece of this host's state publishes
# it with `fleet.publishers`, and the one that handles a type of message to
# this host registers its handler with `fleet.handlers`; this module publishes
# HOST/jobs, HOST/hardware and HOST/zellij, which the fleet monitor shows
{
  config,
  inputs,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts) agent;
  script =
    name: runtimeInputs: file:
    pkgs.writeShellApplication {
      inherit name runtimeInputs;
      inherit (config.lib.shellcheck) excludeShellChecks;
      text = builtins.readFile file;
    };
  daemonConfig = (pkgs.formats.json { }).generate "fleet.json" {
    host = osConfig.networking.hostName;
    hub = with inputs.self.consts.fleet; "${host}:${toString port}";
    key = "${config.home.homeDirectory}/.ssh/id_ed25519";
    inherit (config.fleet) publishers handlers;
  };
  jobFinished = script "fleet-job-finished" [
    pkgs.fleet
    pkgs.jq
  ] ./job-finished.sh;
  zellij = script "fleet-zellij" (with pkgs; [
    config.programs.zellij.package
    coreutils
    gnugrep
    jq
  ]) ./zellij.sh;

  # unknown on standalone Home Manager, which has no daemon
  localHost = if osConfig == null then "" else osConfig.networking.hostName;
  # prints the fleet monitor's sections, JSON, see
  # heavy-linux/desktop/noctalia/fleet-monitor
  sections = pkgs.writeShellApplication {
    name = "fleet-sections";
    runtimeInputs = with pkgs; [
      fleet
      jq
    ];
    inherit (config.lib.shellcheck) excludeShellChecks;
    text = ''
      # the error of this host's connection to the hub, if it's cut off
      cut=$(fleet status | jq -r 'if .connected then "" else "cut off from the hub: \(.error // "connecting")" end')
      fleet get | jq -c -L ${./monitor} -L ${../../heavy-linux/agents/sessions} -f ${./monitor/sections.jq} \
        --argjson hosts ${
          [ localHost ] ++ (lib.attrNames inputs.self.hosts |> lib.remove localHost)
          |> lib.remove ""
          |> builtins.toJSON
          |> lib.escapeShellArg
        } \
        --arg cut "$cut" --arg uc3 ${inputs.self.consts.uc3.hub.host}
    '';
  };
in
{
  options.fleet = {
    publishers = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            command = lib.mkOption {
              type = lib.types.str;
              description = "the command, run with `sh -c`, whose stdout is the value";
            };
            interval = lib.mkOption {
              type = lib.types.nullOr lib.types.ints.positive;
              default = null;
              description = ''
                with it, the command's whole output is the value, every
                INTERVAL seconds, a multiple of 5, on the daemon's shared 5 s
                tick; without, the command keeps running, and each line it
                prints is a new value; it's restarted when it exits
              '';
            };
            urgent = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                whether its changes go to the hub at once, rather than with
                the next tick's
              '';
            };
          };
        }
      );
      default = { };
      description = ''
        name -> a command that prints this host's HOST/NAME, a JSON value
        (null deletes it); a value equal to the last one costs nothing
      '';
    };
    handlers = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = ''
        message type -> the command, run with `sh -c`, that each message of
        that type to this host is handed to: its data (JSON) on stdin, the
        sender's host in FLEET_FROM; exit 0 delivers it, anything else
        refuses it
      '';
    };
  };

  config = lib.mkMerge [
    {
      # zellij: for the agents' sessions, which also need a fresh view of it;
      # jobFinished: for the uc3 hub's publisher; sections: for the fleet
      # monitor and its watchapp
      lib.fleet = { inherit jobFinished sections zellij; };
    }
    (lib.mkIf (osConfig != null) {
      home.packages = [ pkgs.fleet ];

      systemd.user.services.fleet = {
        Unit.Description = "the fleet's daemon";
        Service = {
          ExecStart = "${lib.getExe pkgs.fleet} daemon --config ${daemonConfig}";
          Restart = "always";
          RestartSec = 1;
        };
        Install.WantedBy = [ "default.target" ];
      };

      fleet.publishers = {
        zellij = {
          command = lib.getExe zellij;
          interval = 5;
        };
        hardware = {
          command = lib.getExe (
            script "fleet-hardware" (with pkgs; [
              coreutils
              findutils
              gawk
              jq
              procps
            ]) ./hardware.sh
          );
          interval = 5;
        };
        jobs = {
          command = "${
            lib.getExe (
              script "fleet-jobs" (with pkgs; [
                coreutils
                findutils
                jobFinished
                jq
                procps
              ]) ./jobs.sh
            )
          } ${agent.username} ${agent.homeDir}/jobs";
          interval = 5;
        };
      };
    })
  ];
}
