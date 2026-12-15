# uc3 relay -- logged, keyless cluster shell for sandboxed agents

Gives the bwrap-sandboxed coding agents one command, `uc3ctl`, that runs
arbitrary commands on bwUniCluster 3.0. The cluster credential stays entirely
outside the sandbox and every command is logged on the host. There is no policy
on *what* runs -- the relay only does auth, host-pinning, and logging. The agent
has a full cluster account; the cluster's own QOS/association limits are the
only resource backstop.

## Usage

```
uc3ctl [-t SECS] <command> [arg ...]
```

Runs `<command>` on uc3 and exits with its status. Semantics mirror
`ssh uc3 <command>`: the line is parsed by the cluster login shell, so quote to
control remote-vs-local expansion.

```sh
uc3ctl hostname
uc3ctl 'echo $HOME'                  # $HOME expands on the cluster
uc3ctl 'sbatch job.sh'
uc3ctl 'squeue -u $USER'
uc3ctl 'cat ~/agent/logs/<id>.out'

# upload: stdin is streamed to the remote command
tar c -C proj . | uc3ctl 'mkdir -p ~/agent/repo && tar x -C ~/agent/repo'

# binary download
uc3ctl 'cat ~/result.bin' > result.bin

# multiline script: pass a file on stdin, not a heredoc in the command argument
uc3ctl 'bash -s' < script.sh
```

The agent owns its cluster-side layout (repo location, `.sif` image, scratch
dirs) -- nothing is baked in. Long synchronous commands hold a connection slot,
so `sbatch`/background long work and poll rather than blocking the relay. The
local timeout defaults to 300 seconds; raise it with `-t SECS` for large uploads
or long synchronous work, or use `-t 0` to rely only on the relay's one-hour
cap.

Downloads through the relay run at about 1 MB/s (the cluster route goes
through the VPN). For anything big use `uc3pull REMOTE_PATH [LOCAL_DIR]`: it
starts `croc send` on the cluster through `uc3ctl`, receives locally over
croc's own relay (VPN bypassed, ~40 MB/s), then diffs every file's md5 against
the cluster. The remote path is absolute or relative to the cluster home, no
trailing slash; the object lands inside `LOCAL_DIR` under its own basename.
The cluster side needs `~/.local/bin/croc`.

The request command must stay on one line. For multiline logic, put the script
in a file and use `uc3ctl 'bash -s' < script.sh`. Inline heredocs such as
`uc3ctl 'bash -s' <<'EOF'` and heredocs/newlines embedded in the command argument
are unsupported: they can leave the remote shell waiting for input.

## Architecture

```
uc3/
  default.nix   # uc3ctl and uc3pull packages, the relay's handler, ssh master and uc3-status units, the ssh login hook, state dir
  shim.sh       # installed as uc3ctl; agent + human entry point
  uc3pull.sh    # installed as uc3pull; croc-based bulk download with md5 verification
  status.sh     # run by uc3-status.service; hourly partition/job snapshot
```

The relay's handler (`handler.sh`, host side, one instance per connection) and
`uc3-login` (`login.sh`, which brings the ssh master up, for the handler and
for `ssh uc3`) come from `shared-modules/uc3`, which the hub on anuramat-root
uses too.

This is one of the agents' relays, `agents.relays.uc3` (see `../relay`), which
provides the socket, the systemd units, the transport and the log. `uc3ctl`
has zero authority: its shell shim validates the invocation, redirects an
interactive tty stdin to `/dev/null` (terminal input is never consumed as an
upload), and execs the relay's client, which connects to
`$XDG_RUNTIME_DIR/uc3.sock`, sends the command's arguments with its own
stdin/stdout/stderr attached (`SCM_RIGHTS`), and exits with the status it gets
back. systemd accepts each connection (`Accept=yes`) and runs one relay
receiver per connection, which logs the command and outcome, and runs
`uc3-handler` on the caller's stdio, under `timeout`; the handler has
`uc3-login` make sure the shared ssh master (`uc3-master.service`: started on
demand, never restarted by systemd) is up, then runs `ssh _uc3 <args>` through
it in BatchMode, on the caller's stdin and on pipes to its stdout and stderr.

## Plain ssh

Outside the sandbox, `ssh uc3` logs in the same way, and so do `scp`, `rsync`
and `sftp`: the ssh config runs `uc3-login` before every connection to `uc3`
(`Match originalhost uc3 exec`), and ssh then finds the master. If the login
fails, ssh goes on to connect by itself, and prompts on the terminal.

`_uc3` is the same host without that hook: the login itself uses it, and so
does the handler. It is also the way to log in by hand:
`ssh -o ControlPath=none _uc3` prompts on the terminal and joins no master.

## Status snapshot

`uc3-status.timer` runs `uc3-status.service` hourly (and on boot if the last
full hour was missed), which fetches `sinfo_t_idle`, a `---` line, and
`squeue --me` through `uc3ctl` into `~/.local/state/uc3/status`. The file is
replaced only on success; the last run's stderr is in `status.err`, empty after
a success. The fleet monitor follows both files and starts the service on
refresh: `fleet` prints its uc3 section, and `fleet refresh uc3` fetches it
first. The section shows the error even before the first snapshot, and says
that the service failed when systemd couldn't start it, which leaves no error
in `status.err`.

## Trust model

- The sandbox **shares the host network namespace**, so the agent can reach
  uc3's ssh port directly. The boundary is *credentials*, not connectivity:
  nothing inside the sandbox can authenticate to uc3.
- uc3 auth is non-interactive on the host: the ssh key, the service password
  and the TOTP seed are agenix secrets (`uc3-key.age`, `uc3-pw.age`,
  `uc3-totp.age`), decrypted to
  `/run/agenix/*` owned by the user; `uc3-askpass` answers password/OTP prompts
  via `cat` / `oathtool --totp`, and only inside `uc3-master.service`: one TOTP
  serves every command until the connection drops, and systemd serializes the
  service's starts, so parallel cold starts cannot replay a code. The
  per-command ssh runs in BatchMode and never answers a prompt. None of this is
  reachable from the sandbox: no `~/.ssh`, no readable uc3 secret under
  `/run/agenix` (the sandbox binds only `tgfy-*` and `agent` there), and no
  ControlMaster socket bound in.
- The one unix socket is the only privileged channel, and it always logs before
  it runs -- so the log is **complete**. The shared netns lets the agent reach
  the ssh port, but with no credential it cannot open its own session; there is
  no second, unlogged path to uc3.
- The destination is hardcoded to `uc3`: the agent supplies a command, never a
  host. The credential is cluster-only and cannot be extracted.
- The caller's stdio descriptors are its own: the handler only reads and writes
  them, so handing them over grants the sandbox nothing new.
- Full compromise of the sandbox yields a full uc3 shell -- anything the cluster
  account can do, all logged -- but never the host credential and never non-uc3
  access.

## Protocol

- **Request:** the caller's cwd (unused here) and the command's arguments,
  NUL-separated (ssh joins them with spaces), with the
  caller's stdin, stdout and stderr descriptors attached as ancillary data; the
  client then half-closes and the receiver reads to EOF (the command may be up to the 128 KiB argv limit). The
  command must be **single-line** -- use `uc3ctl 'bash -s' < script.sh` for
  multiline logic. Stdin is the upload channel: ssh reads it directly.
- **Response:** nothing but the exit status, as a decimal line at EOF; the
  client exits with it, or with 1 if it is missing. Remote stdout and stderr
  are copied (`cat`) to the caller's own descriptors, unmerged and
  byte-for-byte: nothing is parsed or rewritten, so binary downloads are safe
  by construction. ssh can't have those descriptors itself: it hands its stdio
  to the master, which can keep it long after the call, stderr until the
  remote command ends, and all of it until a dead connection is noticed.
  `timeout` kill -> 124. A failed login -> 255 with a distinct
  "login failed" (the cluster refused the credentials; ssh's own message
  precedes it) or "cluster unreachable" message on stderr; after that, ssh's
  own diagnostics are the only ones (ambiguous with a remote command that
  itself exits 255 -- accepted). A refused login also trips a breaker:
  `~/.local/state/uc3/login-disabled` blocks every further login until a
  human removes it, so a caller's retry loop cannot lock the TOTP token (an
  existing master keeps serving). Early stdout close on the caller's side
  (`uc3ctl ... | head`) ends the call with 141 (SIGPIPE) once its stdout is
  gone.
- Handler errors are one line, `uc3: ERROR: ...`, on the caller's stderr. The
  socket closes when the receiver exits, so the client never hangs on a
  finished command.
- The client bounds its wait for the exit status to 300 seconds by default. A
  local expiry exits 124 with a distinct diagnostic; `-t 0` disables this bound
  without changing the relay's 3600-second cap. A client that hangs up (a
  local expiry, or a killed caller) makes the receiver stop the handler, and
  with it the local ssh and the copies, which closes the caller's stdout and
  stderr; the remote command may keep running.

## Connection loss

The cluster is only reachable through the VPN (`openconnect-uhd.service`),
whose session expires 24 hours after its login: openconnect exits, systemd
restarts it about a minute later, and the connections made through the old
session are dead. The same goes for a suspend or any other network change.

The master notices within 45 seconds (`ServerAliveInterval 15`,
`ServerAliveCountMax 2`) and exits. Until then it still passes for alive, so
a call hangs: it ends with 255 and ssh's `read from master failed` once the
master is gone, or with 124 if its `-t` is shorter. The next call logs in
again, or reports "cluster unreachable" while the VPN is still down.

## Logging

- The relay's receiver logs each call to the journal, outside any sandbox
  bind, as two lines of its `uc3@*` unit instance: the calling sandbox, cwd
  and command, then the outcome, `journalctl --user -u 'uc3@*'`:

  ```text
  <sandbox> '<cwd>' ['<arg>', ...]
  rc=<code> dur=<seconds>s
  ```

- Only the command line is logged, not stdin/stdout. **Blind spot:** a remote
  shell (`uc3ctl 'bash -c ...'` or `uc3ctl 'bash -s' < script.sh`) logs as one
  opaque top-level invocation, not the lines it runs. Top-level invocations are
  the audit unit.
- Handler diagnostics go to the caller's stderr; only the receiver's own
  failures, before the stdio handoff, reach the journal.

## Host dependencies

These live outside this directory; the relay depends on them:

- `../relay` provides the socket, the units, the client and the log;
  `../sandbox.nix` binds every relay's socket into the sandbox rw:
  `--bind-try "$XDG_RUNTIME_DIR/uc3.sock" "$XDG_RUNTIME_DIR/uc3.sock"` -- same
  path inside and out, so the shim is identical everywhere.
- `home-modules/base/default.nix` provides the `uc3` ssh entry with
  `ControlMaster auto`, `ControlPath ~/.ssh/cm-%r@%h-%p`, `ControlPersist yes`,
  `ServerAliveInterval 15`, `ServerAliveCountMax 2`,
  `NumberOfPasswordPrompts 1`, `IdentityFile` (the `uc3-key` secret), the
  cluster's host key (`GlobalKnownHostsFile`: the askpass can't confirm an
  unknown one), and its alias `_uc3`.
- agenix secrets `uc3-key.age`, `uc3-pw.age`, `uc3-totp.age` and the
  `uc3-askpass` helper.

## Verifying

1. After `home-manager switch`, `uc3.socket` is active and the socket is
   mode 0600.
2. Host: `uc3ctl hostname` works (first call mints a TOTP and starts
   `uc3-master.service`; repeat is instant).
3. Inside the sandbox: `uc3ctl hostname` works and is logged host-side;
   `ssh uc3` hits a prompt it cannot answer; `cat /run/agenix/uc3-totp` and
   `uc3-askpass OTP` fail; no `~/.ssh` and **no ControlMaster socket** are
   visible. The CM-socket check is load-bearing -- if it leaked, the agent could
   `ssh uc3` directly and bypass the log.
4. A nonzero remote command makes `uc3ctl` exit with the same code; a >300 s
   call needs an explicit larger `-t`, while a >1 h synchronous command is
   killed by `timeout` and reports 124.
5. Network down: `uc3ctl 'squeue'` -> "cluster unreachable", no hang, no prompt.
   Wrong credentials: "login failed" once, then "logins disabled" without
   touching the cluster until `login-disabled` is removed.
6. A binary `cat` download matches the remote file's byte count and SHA-256;
   `uc3ctl 'echo a; sleep 5; echo b'` prints `a` immediately;
   `uc3ctl 'echo out; echo err >&2' 2>/dev/null` prints only `out`.
7. `uc3ctl -t 3 'sleep 60' 2>&1 | cat` returns after 3 seconds with "timed
   out", not after 60.
