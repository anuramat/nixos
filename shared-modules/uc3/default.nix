# bwUniCluster 3.0 (`uc3`), for whoever logs in to it unattended: the user's
# own ssh on the physical hosts (home-modules/heavy-linux/agents/uc3), and the
# hub that agents and the fleet monitor go through
# (nixos-configurations/anuramat-root/uc3)
{
  inputs,
  lib,
  pkgs,
  ...
}:
{
  lib.uc3 = rec {
    # the ssh settings of the cluster, for the key at IDENTITY
    host = identity: {
      User = "hd_un330";
      HostName = "bwunicluster.scc.kit.edu";
      # pinned: the askpass can't confirm an unknown host key
      GlobalKnownHostsFile = "${pkgs.writeText "uc3-known-hosts" "bwunicluster.scc.kit.edu ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAJLooTDXEjI3ISClImZjaEhqTdgZ6ZRXOcNeXSjI3lI"}";
      # shared by the hosts: the cluster's registry expires a key for good
      IdentityFile = identity;
      ControlMaster = "auto";
      ControlPath = "~/.ssh/cm-%r@%h-%p";
      ControlPersist = "yes";
      # drops a master whose connection died, e.g. with the VPN session
      ServerAliveInterval = 15;
      ServerAliveCountMax = 2;
      # the askpass mints the same TOTP for a whole window: a second prompt
      # can only replay it, which the cluster counts as a failed attempt
      NumberOfPasswordPrompts = 1;
      WarnWeakCrypto = "no";
    };

    # answers ssh's prompts from the secrets at PW and TOTP
    askpass =
      { pw, totp }:
      pkgs.writeShellApplication {
        name = "uc3-askpass";
        runtimeInputs = [ pkgs.oath-toolkit ];
        text = ''
          case "$1" in
          	*OTP*) oathtool --totp -b @${totp} ;;
          	*[Pp]assword*) cat ${pw} ;;
          	*) exit ;;
          esac
        '';
      };

    # makes sure that the shared ssh master for `_uc3`, the cluster in the
    # caller's ssh config, is up, see login.sh; needs STATE_DIRECTORY
    login = pkgs.writeShellApplication {
      name = "uc3-login";
      inherit (inputs.self.consts) excludeShellChecks;
      runtimeInputs = with pkgs; [
        coreutils
        gnugrep
        openssh
        systemd
      ];
      text = builtins.readFile ./login.sh;
    };

    # runs its arguments, a command, on the cluster, through that master, on
    # its own stdio, see handler.sh
    handler = pkgs.writeShellApplication {
      name = "uc3-handler";
      inherit (inputs.self.consts) excludeShellChecks;
      runtimeInputs = [
        pkgs.coreutils
        pkgs.openssh
        login
      ];
      text = builtins.readFile ./handler.sh;
    };

    # ExecStart of that master, uc3-master.service, which runs with the
    # askpass as its SSH_ASKPASS
    # the broker reads login.err to tell a refused login from an unreachable
    # cluster; StandardError can't write it: systemd opens that before it
    # creates the state directory
    master = pkgs.writeShellScript "uc3-master" ''
      exec ${lib.getExe pkgs.openssh} -o ConnectTimeout=15 -fN _uc3 2>"$STATE_DIRECTORY/login.err"
    '';
  };
}
