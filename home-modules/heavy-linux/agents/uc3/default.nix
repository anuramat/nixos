{
  pkgs,
  config,
  lib,
  ...
}:
let
  # uc3cp's croc, for both ends, see uc3cp.sh: without cgo it's a static
  # binary, which runs on the cluster as it is
  staticCroc = pkgs.croc.overrideAttrs (old: {
    env = (old.env or { }) // {
      CGO_ENABLED = 0;
    };
  });
  uc3cp = pkgs.writeShellApplication {
    name = "uc3cp";
    inherit (config.lib.shellcheck) excludeShellChecks;
    runtimeInputs = with pkgs; [
      coreutils
      staticCroc
      diffutils
      findutils
      gnused
      openssh
    ];
    text = builtins.readFile ./uc3cp.sh;
  };
in
{
  lib.uc3.stateDir = "${config.xdg.stateHome}/uc3";

  home.packages = [ uc3cp ];

  # what the agents are told; to them, `uc3` is the hub (see ../sandbox.nix)
  agents.skills.uc3 = {
    description = "bwUniCluster 3.0 (`uc3`), a Slurm cluster; running commands on it, moving files, and waiting for jobs; read before using it";
    commands = [ pkgs.agent-job ];
    text = ''
      `ssh uc3 COMMAND` runs COMMAND on a login node of bwUniCluster 3.0,
      under the user's account, and exits with its status. COMMAND is
      parsed by the shell there, so quote it to control what expands
      where: `ssh uc3 'echo $HOME'` expands on the cluster. stdin and
      stdout are passed through byte for byte. Every command is logged,
      and so is the session that it comes from.

      - There is no interactive shell: a command is required, and it gets
        no terminal. For a script, `ssh uc3 'bash -s' <script.sh`.
      - A command is cut off after an hour, and only 8 run at once, for
        all sessions together (`busy`, status 75: try again later). Anything long
        MUST be a batch job (`sbatch`), not a command that you wait on.
      - `sinfo` isn't allowed on this cluster; `sinfo_t_idle` prints the
        idle nodes per partition.
      - Files: `rsync -a DIR/ uc3:PATH/` and `ssh uc3 'cat FILE' >FILE`
        work, at about 1 MB/s. For anything big, use `uc3cp`, which
        bypasses that route with croc (~40 MB/s) and verifies what it
        copied: `uc3cp uc3:PATH DIR` downloads a file or a directory,
        and `uc3cp PATH uc3:DIR` uploads one. The path on the cluster is
        absolute or relative to the home there; the source has no
        trailing slash, and lands inside DIR under its own name. It
        brings its own croc to the cluster, so there's none to install
        there.

      A call that fails says why on stderr:

      - `uc3: ERROR: cluster unreachable` (status 255): the hub can't
        log in, usually because its VPN is down. It keeps trying by
        itself, so try again in a few minutes.
      - `uc3: ERROR: ... logins disabled ...` (255): the cluster refused
        the hub's login, and only the user can turn logins back on. You
        MUST stop using uc3 and tell the user.
      - 255 with nothing but ssh's own message: the connection broke,
        to the hub or from the hub to the cluster (its VPN session ends
        once a day). The command may have run all the same, so check
        what it did before you repeat it.
      - 124: the command was cut off after its hour.

      The cluster forbids polling its scheduler: you MUST NOT run
      `squeue`, `sacct`, `scontrol` or the like in a loop, and never more
      often than every 30 seconds. To `job`, the command for the jobs on
      the user's hosts (see the jobs skill), a job that you submit is
      `uc3:JOBID`; it asks the hub that every session goes through, which
      follows the queue anyway, so that costs the cluster nothing:

      - When a job that you submitted leaves the queue, your session gets
        a message `<job-finished job="uc3:JOBID" desc="NAME">STATE
        EXITCODE</job-finished>`, NAME being the job's, within a minute or
        so, the way `agent-send` messages arrive; so you needn't wait for
        it just to learn that it has ended.
      - `job wait uc3:JOBID` returns once the job has left the queue, and
        prints `job uc3:JOBID: STATE EXITCODE`, a line per element of an
        array; exit 0 means that it completed, 2 that there's no such job.
      - `job watch uc3:JOBID` has its end sent to your session too, e.g.
        for a job that another session submitted.
      - `job stop uc3:JOBID` cancels it.
      - The user sees the queue too, with your session next to the jobs
        that you submitted.
    '';
  };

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
