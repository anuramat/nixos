# the jobs skill: the agents' ssh access to the hosts, and long-running jobs
# there (`job`, see overlays/agent-job.nix and nixos-modules/base/agent.nix)
{
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (inputs.self.consts.agent) username sharedDir;
  hosts =
    inputs.self.hosts
    |> lib.mapAttrsToList (n: v: "- `${n}` -- ${v.description}")
    |> lib.concatStringsSep "\n";
in
{
  agents.skills.jobs = {
    description = "SSH access to the user's machines, and long-running jobs on them; read before using ssh, and before running anything that takes longer than ~10 minutes or should outlive your session";
    commands = [ pkgs.agent-job ];
    text = ''
      You have SSH access to the following machines as the unprivileged `${username}` user:

      ${hosts}

      What you leave there goes in `${sharedDir}`, where `jobs/NAME`
      belongs to one job, `data/PROJECT` is what the jobs of a project share,
      e.g. datasets, caches and checkpoints, and `scratch/TOPIC` is what
      sessions share. You MUST NOT put anything else there, or in the home
      directory itself. Anything you start over ssh is killed when the ssh
      command returns.

      You MUST NOT run jobs on `anuramat-f12`, nor offer it to subagents: it's
      a weak laptop that the user works on. Its jobs directory is read-only
      on purpose. Long CPU-only work goes to `anuramat-bgm5`.

      Anything that should outlive your session, or runs longer than ~10
      minutes, MUST be run as a job:

      - `job run HOST:NAME -d DESC [-e WHEN] -- CMD...` runs CMD as
        `${username}` on HOST, in `D=${sharedDir}/jobs/NAME/work` on HOST;
        output goes to `D/../log`, next to job's own files. NAME is
        `[a-z0-9-]+` and can't be reused.
      - DESC and the ETA are shown to the user next to the job. DESC is
        required: about 40 characters, what is run on what, e.g.
        `smoke test of A on B` or `full training run of C with D`.
      - `-e WHEN` sets the ETA, in `date -d` syntax: `'90 min'`, `'2 hours'`,
        `'1 hour 30 min'`. You SHOULD always set it, estimated from a smoke
        test's throughput times the total work, or a previous run's duration.
      - `job eta HOST:NAME WHEN` updates the ETA; like `-e`, WHEN is the time
        left from now, not the total duration since the job started. When
        the job's progress shows that the estimate is off by more than ~20%,
        you SHOULD update it.
      - `job wait [-f] HOST:NAME` blocks until the job ends and prints
        `job HOST:NAME: RESULT`. Exit 0 = success, 1 = failed or cancelled,
        2 = no such job, 3 = lost (e.g. reboot), 4 = ssh failed (retry).
        `-f` also streams new log lines.
      - `job stop HOST:NAME` cancels it.
      - `D/../owner` names the session that ran the job, as
        `HOST:PROJECT:ID`: it can be asked about a job that is in your way,
        with `agent-send HOST:PROJECT:ID`.
      - When a job ends, the session that ran it gets a message
        `<job-finished job="HOST:NAME" desc="DESC">RESULT</job-finished>`,
        the way `agent-send` messages arrive, also if its host was offline
        then and is back within a day; so you needn't keep a `job wait`
        running just to learn that a job has ended.
      - `job watch HOST:NAME` has that message sent to your session too,
        e.g. for a job that is in your way; for one that has ended, it
        prints how, as `job wait` does.
      - `job wait`, `job watch` and `job stop` also take `uc3:JOBID`, a job
        on bwUniCluster 3.0 (see the uc3 skill).

      `${username}` can't read the user's home, so you MUST stage everything the
      job needs in D first. The sandbox can read `${sharedDir}` but
      not write it, except for `scratch`: write to D only through ssh, using
      `HOST:` paths even for this host (`$HOSTNAME`). Example, from the root
      of a flake repo:

      ```sh
      H=$HOSTNAME # or another host from the list above
      D=${sharedDir}/jobs/NAME/work
      # just the flake files, so that nix doesn't copy the repo into the store
      rsync -t --mkpath flake.nix flake.lock "$H:$D/flake/"
      git ls-files -z -co --exclude-standard |
        rsync -rlpt --from0 --files-from=- --mkpath ./ "$H:$D/src/"
      job run "$H:NAME" -d 'full training run of C with D' -e '2 hours' -- \
        sh -c "cd src && nix develop path:$D/flake -c python train.py"
      ```

      - If the flake reads other repo files (e.g. `src = ./.`), copy those to `D/flake` too.
      - Big data (datasets, caches) SHOULD live in `${sharedDir}/data/PROJECT` on the host, symlinked into D: `ssh $H ln -s ${sharedDir}/data/PROJECT/cache $D/src/cache`.
      - Memory: `${inputs.self.consts.llama.host}` has 124 GB, part of which `llama-server` holds for the GPU, which no process's RSS shows: about 60 GB while the user runs the LLM (`llama-llm.service`), less otherwise. Before a job that may need more than a few GB, check `free -g` on the host, and watch one that keeps growing: stop it before the host swaps.
      - Results: read D directly on this host; on another host, use `ssh $H tail $D/../log` or `rsync -rlpt "$H:$D/src/out/" out/`.
      - Record `HOST:NAME` wherever the run is documented, so a later session can re-attach with `job wait`.
    '';
    claude = ''
      - For progress, run `job wait -f HOST:NAME | grep --line-buffered -E 'PATTERN|^job '` in the Monitor tool, filtered to lines you'd act on, e.g. errors and progress (to update the ETA).
    '';
  };
}
