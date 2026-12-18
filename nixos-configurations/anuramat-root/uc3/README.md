# uc3 hub -- one logged, unattended session on the cluster

bwUniCluster 3.0 (`uc3`) is reached in two ways:

- the user's own `ssh uc3`, `scp`, `rsync` and `sftp`, from the physical
  hosts, straight to the cluster (see "The user's own ssh");
- everything unattended -- the sandboxed agents and the fleet monitor --
  through the hub on anuramat-root, which holds the only session that logs
  in by itself.

## For the agents

In a sandbox, `uc3` is the hub (`../../../home-modules/heavy-linux/agents/sandbox.nix`):

```sh
ssh uc3 hostname
ssh uc3 'echo $HOME'                 # $HOME expands on the cluster
ssh uc3 'sbatch job.sh'
ssh uc3 'bash -s' <script.sh
tar c -C proj . | ssh uc3 'mkdir -p ~/agent/repo && tar x -C ~/agent/repo'
rsync -a proj/ uc3:agent/repo/
job wait uc3:1234567                # until the job has left the queue
uc3cp uc3:agent/results .            # bulk download over croc
uc3cp data uc3:agent                 # and upload
```

The command is parsed by the cluster's login shell and by nothing else, and
stdin, stdout and stderr are passed through byte for byte, so this is `ssh
uc3 COMMAND` in every respect but these:

- there is no pty and no forwarding, so no interactive shell and no `sftp`;
- a command is cut off after an hour, and 8 run at once, for all hosts
  together; a ninth is turned away with `busy` (75);
- a caller that goes away stops its command's local side at once, or within
  45 seconds if it vanished without a word (the remote command may keep
  running, as with ssh);
- the agents don't poll the scheduler (the cluster forbids intervals under 30
  seconds): `job wait uc3:JOBID` waits on the hub's snapshot instead, and
  `job watch uc3:JOBID` has the job's end announced to another session too
  (`overlays/agent-job.nix`).

What agents are told is the `uc3` skill
(`../../../home-modules/heavy-linux/agents/uc3/default.nix`).

## Architecture

```
uc3/
  default.nix   # the hub user, sshd's forced command, the units, the VPN
  hub.py        # `uc3-hub serve`: the forced command; `uc3-hub poll`: the poller
  handler.sh    # runs one command on the cluster, through the master
```

The hub user (`consts.uc3.hub`) has a user manager of its own (linger).
`uc3-master.service` is the shared ssh master, started on demand by
`uc3-login` and never restarted by systemd; `uc3-poll.service` is the poller.
The cluster's ssh settings, the askpass and `uc3-login` are shared with the
user's own ssh: `shared-modules/uc3`. The breaker is the hub's alone.

sshd runs every session of the hub user through `uc3-hub serve`, whatever the
client asked for: that arrives as data (`SSH_ORIGINAL_COMMAND`), and goes to
the cluster as it is. Two variables are accepted from the client:
`AGENT_SESSION`, the session that the caller says it is, and `UC3_HUB`, a
request other than a command (`wait` or `watch`).

## Whose job is it

A sandbox names its session (`HOST:PROJECT:ID`, see
`home-modules/heavy-linux/agents/sessions`) with every call. The hub keeps
that to itself: it prefixes the command with one that appends a random token
and the shell's pid to `~/.cache/uc3-hub/calls` on the cluster. That pid is
the number of the login session, which Slurm records for every job submitted
from it (`AllocSID`), also by a background process later on. The poller reads
the file back and empties it, and matches tokens to sessions, and jobs to
tokens. Jobs submitted by other jobs, or by the user, have no owner. The
session is a label, not proof: the caller gives it, and agents can write that
file.

## The snapshot

The poller fetches `sinfo_t_idle`, the queue and that file in one command:
every minute while there are jobs, or the user is at some host,
every ten minutes otherwise, and once a command has run, but never less than
30 seconds after the last fetch. A fetch that fails is tried again after a
minute, then two, up to an hour, unless a command has run since. A refused
login trips the breaker (`~/.local/state/uc3/login-disabled`), which a human
has to remove.

The snapshot is `~/.local/state/uc3/status` in the hub user's home, with the
last fetch's error in `status.err`. The jobs that have left the queue go to
`finished`, as `JOBID|STATE|EXITCODE|SESSIONS|NAME`, once the accounting has
a final state for them (`gone` has the others), SESSIONS being the owner and
the sessions that watch the job (`watchers`). The primary user publishes
both to the fleet (`default.nix`): the snapshot for the fleet monitor, and
each finished job to those sessions, and on the active host's desktop
(`fleet-job-finished`, `home-modules/linux/fleet`); and tells the poller
through `/run/uc3` while the user is at some host.

## The user's own ssh

On the physical hosts, `ssh uc3` logs in by itself
(`home-modules/heavy-linux/agents/uc3`): the ssh config runs `uc3-login`
before every connection to `uc3` (`Match originalhost uc3 exec`), which
starts that host's own `uc3-master.service`, and ssh then finds the master.
If the login fails, ssh goes on to connect by itself, and prompts on the
terminal; there is no breaker, as nothing retries but the user. `_uc3` is the same host without that hook: the login itself uses
it. It is also the way to log in by hand: `ssh -o ControlPath=none _uc3`
prompts on the terminal and joins no master.

## Keys

An ssh key doesn't replace the password: it is locked until a login with
OTP and service password, which unlocks it for 8 hours
(https://wiki.bwhpc.de/e/Registration/SSH). So a key-only probe (`ssh -v -o
ControlPath=none -o BatchMode=yes -o PreferredAuthentications=publickey uc3
true`, through `hostrun`, as the key isn't in the sandbox) spends no TOTP,
but passes only within 8 hours of a real login: a refusal before that says
nothing about the key. Keys expire after 180 days and can't be
re-registered: upload a new one in bwIDM, and assign it under "Registered
services" -> "Set SSH Key" as an interactive key. The host key fingerprints
are at https://wiki.bwhpc.de/e/BwUniCluster3.0/Login.

## Trust model

- The cluster's credentials (`uc3-key.age`, `uc3-pw.age`, `uc3-totp.age`)
  belong to the hub user on anuramat-root, and are used nowhere else
  unattended: `uc3-askpass` answers the prompts only inside
  `uc3-master.service`, one TOTP serves every command until the connection
  drops, and the commands themselves run in BatchMode.
- The agents hold their own key (`secrets/agent.age`), which the hub
  authorizes from the tailnet only, for the forced command only. A copy of it
  works until the key is replaced, from any host on the tailnet: that is the
  price of not having a relay on every host. It yields a shell on the cluster
  -- anything the account can do there, all of it logged -- but neither the
  cluster's credentials nor a shell on anuramat-root, nor, without forwarding,
  the VPN.
- There is no policy on what runs. The cluster's own limits are the only
  backstop.
- The VPN carries nothing but the cluster on this host (`vpn.uhd.routes`).

## Connection loss

The cluster is only reachable through the VPN (`openconnect-uhd.service`),
whose session expires 24 hours after its login. The master notices a dead
connection within 45 seconds and exits; until then a command hangs, and ends
with 255. The next command, or the poller, logs in again, or reports "cluster
unreachable" while the VPN is still down.

## Logging

`journalctl -t uc3-hub` on anuramat-root has two lines per call, paired by
the pid: the caller's address, its session (`-` without one), the request and
the command, then the outcome:

```text
uc3-hub[PID]: <address> <session> run '<command>'
uc3-hub[PID]: rc=<code> dur=<seconds>s
```

Only the command line is logged, not what it reads or writes: a remote shell
(`ssh uc3 'bash -s' <script.sh`) is one opaque line.

## Verifying

1. On anuramat-root: `openconnect-uhd.service` is up, and
   `sudo -u uc3 XDG_RUNTIME_DIR=/run/user/$(id -u uc3) systemctl --user status uc3-poll`
   is active; `~uc3/.local/state/uc3/status` is fresh and `status.err` empty.
2. In a sandbox: `ssh uc3 hostname` prints a login node and is logged with
   the session; `ssh -tt uc3` gets no pty; `ssh -L` is refused.
3. From outside the tailnet, the agents' key is refused.
4. `ssh uc3 'sbatch --hold -p dev_cpu -t 1 --wrap true'` shows up in
   `fleet-monitor` under uc3 with the session next to it within a minute;
   `job stop uc3:ID`, and `job wait uc3:ID` prints `job uc3:ID: CANCELLED
   0:0` with status 1, the session gets a `<job-finished>` message, and the
   desktop a notification.
5. `ssh uc3 'cat ~/some.bin' | sha256sum` matches the remote file;
   `ssh uc3 'echo out; echo err >&2' 2>/dev/null` prints only `out`.
6. With the VPN down: "cluster unreachable", no hang, no prompt.

## Testing in a sandbox

The hub can be exercised end to end without root or the cluster:

- `/run/current-system/sw/bin/sshd -f CONFIG -E LOG` runs as the user
  (`UsePAM no`, `StrictModes no`, its own `HostKey`, `AuthorizedKeysFile`,
  `PidFile`, a high `Port`). Run two: the hub (`Match User ME` with
  `ForceCommand .../uc3-hub serve`, `AcceptEnv`, `PermitTTY no`,
  `ClientAliveInterval 2`, `SetEnv STATE_DIRECTORY=... RUNTIME_DIRECTORY=...
  PYTHONPATH=...`), and a fake cluster whose `ForceCommand` puts fake
  `sbatch`/`squeue`/`sacct`/`scancel`/`sinfo_t_idle` in PATH and runs `exec
  bash -c "$SSH_ORIGINAL_COMMAND"` (`exec` keeps the shell the session
  leader, as on the cluster; sshd's `SetEnv PATH` doesn't stick). The fake
  `sbatch` records `ps -o sid= -p $$`.
- Build the scripts with `nix build --impure -f FILE` over
  `builtins.getFlake "git+file://WORKTREE"` (the out-link in the working
  directory), copy `uc3-hub`, its `.py`, `uc3-handler` and `uc3-login`, and
  `sed` a stub directory into each `export PATH="` line. Stubs: `ssh` (`exec
  REAL_SSH -F rig_config "$@"`, `_uc3` being the fake cluster, with a
  ControlMaster) and `systemctl` (starts the master: `ssh -F ... -fN _uc3`).
  Shorten the poller's constants with `sed` on the `.py` copy; a `syslog.py`
  in PYTHONPATH that appends to a file stands in for the journal.
- Don't `pkill -f`/`pgrep -f` a pattern that the test's own command line
  contains: it kills the shell. Sleepers must be `python3 -c`, not `sleep`
  under `exec -a` (coreutils is multicall, and dies on a foreign argv0).

Cluster facts this relies on (Slurm 26.05.6):

- The shell that sshd starts for a command is the session leader: its `$$`
  is the job's `AllocSID` (`squeue -O AllocSID`), also for a background
  process that submits later.
- `squeue -O 'JobID:|,...,Name:300'` prints unpadded fields with a `|`
  suffix; `SLURM_TIME_FORMAT=%s` gives epoch times. `sbatch` needs `-p`.
- A held job (`sbatch --hold -p dev_cpu -t 1 --wrap true`, then `scancel`)
  is a free way to test anything about the queue.
