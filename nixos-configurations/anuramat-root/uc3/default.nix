# the uc3 hub: this host holds the only unattended session on bwUniCluster 3.0
# (the VPN, the shared ssh master, its login and the breaker, see
# shared-modules/uc3), as a user of its own, whose every ssh session runs
# hub.py instead of what the client asks for: that is passed on to the
# cluster, as it is, for the sandboxed agents, who log in with their own key
# (`consts.agent`), from the tailnet only; the credentials of the cluster
# don't leave this host, and neither does the session that a caller says it
# is (AGENT_SESSION), which the hub matches to the jobs that it submits; every
# call is logged: `journalctl -t uc3-hub`; with UC3_HUB=wait, a session waits
# for jobs to leave the queue instead; a poller keeps a snapshot of the idle
# nodes and the queue, with the session of each job, in the hub user's
# ~/.local/state/uc3/status, which the fleet monitor's side (../fleet) reads,
# as the primary user, a member of the hub user's group; it tells the poller
# that someone is watching, or wants a fetch, through /run/uc3
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.uc3.hub) username;
  inherit (config.age) secrets;
  inherit (config.lib) uc3;
  inherit (config.users.users.${username}) home;

  handler = pkgs.writeShellApplication {
    name = "uc3-handler";
    inherit (inputs.self.consts) excludeShellChecks;
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
      uc3.login
    ];
    text = builtins.readFile ./handler.sh;
  };
  hub = pkgs.writeShellApplication {
    name = "uc3-hub";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssh
      handler
      uc3.login
    ];
    text = ''
      exec ${
        pkgs.writers.writePython3 "uc3-hub.py" {
          flakeIgnore = [
            "E501"
            "W503"
          ];
        } (builtins.readFile ./hub.py)
      } "$@"
    '';
  };
  # `_uc3` is the name that uc3-login and the handler know the cluster by
  sshConfig = pkgs.writeText "uc3-hub-ssh-config" ''
    Host _uc3
    ${
      uc3.host secrets.uc3-key.path
      |> lib.mapAttrsToList (name: value: "  ${name} ${toString value}")
      |> lib.concatLines
    }
  '';
  unit = {
    # user units are everyone's
    unitConfig.ConditionUser = username;
    serviceConfig.StateDirectory = "uc3";
  };
in
{
  imports = [ inputs.self.sharedModules.uc3 ];

  # the cluster alone: with the university's subnets, the answers to its
  # visitors would leave through the tunnel
  vpn.uhd.routes = [ "bwunicluster.scc.kit.edu" ];

  age.secrets = lib.genAttrs [ "uc3-key" "uc3-pw" "uc3-totp" ] (_: {
    owner = lib.mkForce username;
  });

  users = {
    users.${username} = {
      # with a user manager of its own, for the units below, as the agent user
      # has on the agent hosts
      isNormalUser = true;
      group = username;
      homeMode = "0750";
      linger = true;
      # Tailscale's ranges: sshd listens to the internet here
      openssh.authorizedKeys.keys = [
        ''from="100.64.0.0/10,fd7a:115c:a1e0::/48" ${inputs.self.consts.agent.publicKey}''
      ];
    };
    groups.${username} = { };
    users.${inputs.self.consts.user.username}.extraGroups = [ username ];
  };

  services.openssh = {
    settings.AllowUsers = [ username ];
    # no forwarding: it would open the university's network to whoever holds
    # the agents' key; ClientAlive: a caller that vanished is noticed, which
    # stops its command, see hub.py
    extraConfig = ''
      Match User ${username}
        ForceCommand ${lib.getExe hub} serve
        AcceptEnv AGENT_SESSION UC3_HUB
        DisableForwarding yes
        PermitTTY no
        ClientAliveInterval 15
        ClientAliveCountMax 2
    '';
  };

  systemd = {
    # started with the system: what starts it on the hosts that roam is a
    # hook on their uplink coming up, which a server's does but once
    services.openconnect-uhd.wantedBy = lib.mkOverride 40 [ "multi-user.target" ];
    tmpfiles.rules = [
      "d /run/uc3 0775 ${username} ${username} -"
      "d ${home}/.ssh 0700 ${username} ${username} -"
      "L+ ${home}/.ssh/config - - - - ${sshConfig}"
    ];
    user.services = {
      uc3-master = lib.recursiveUpdate unit {
        description = "shared ssh master for uc3";
        environment = {
          SSH_ASKPASS = lib.getExe (
            uc3.askpass {
              pw = secrets.uc3-pw.path;
              totp = secrets.uc3-totp.path;
            }
          );
          SSH_ASKPASS_REQUIRE = "force";
        };
        serviceConfig = {
          # ssh -f returns once logged in, so `systemctl start` blocks on the login
          Type = "forking";
          ExecStart = uc3.master;
        };
      };
      uc3-poll = lib.recursiveUpdate unit {
        description = "uc3 partition and job snapshot";
        wantedBy = [ "default.target" ];
        serviceConfig = {
          ExecStart = "${lib.getExe hub} poll";
          Restart = "always";
          RestartSec = 10;
        };
      };
    };
  };
}
