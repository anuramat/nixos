# fleet: a state and event core for the hosts -- phase 1

## Goal

One service that the hosts share state, events and messages through, in
place of the ad-hoc mechanisms that do it today:

- the fleet monitor's ssh push and 5 s polls of `fleet-hub`
  (`nixos-configurations/anuramat-root/fleet`,
  `home-modules/heavy-linux/desktop/noctalia/fleet-monitor`)
- notify-forward's ssh lock probe of every peer per notification, and the
  ntfy server it routes through (`home-modules/heavy-linux/desktop/notify-forward`,
  `nixos-configurations/anuramat-root/ntfy.nix`)
- same-host-only agent messaging (`home-modules/heavy-linux/agents/sessions`)
- job and uc3 completion that only a live waiter notices (`overlays/agent-job.nix`,
  `nixos-configurations/anuramat-root/uc3/hub.py`)

It must stay usable on bad networks: one long-lived connection per host,
only changes on the wire, nothing re-sent that the other side already has.

Phase 1 moves the features above onto the core and removes what they used
before. New features (fleet lock, clipboard, open-on, builder availability,
deploy status, ...) come later, on top of it.

## Non-goals

- History: the hub keeps state and a bounded event buffer in memory only;
  nothing is written to disk on the hub.
- A phone API: the phone keeps getting messages through tgfy.
- darwin: the daemon runs on NixOS hosts only.
- Cross-host repo locks and other leases.

## Ownership

The crate (`overlays/fleet/`) is SLOP: AI-owned, marked as such at the top
of its README and `Cargo.toml`, used by the rest of the repo only through
the `fleet` CLI, the local socket's protocol, and the Nix options below.
Comprehensive tests are part of the work (see Testing). The Nix glue and the
consumers' changes outside `overlays/fleet/` are regular code.

## Architecture

```
            anuramat-root
        +------------------+
        |    fleet hub     |  system service, tailscale0 only
        +------------------+
          ^      ^      ^      one TCP connection per host
          |      |      |
   +------+  +---+---+  +------+
   |daemon|  |daemon |  |daemon|  user service on every NixOS host,
   +------+  +-------+  +------+  root included
      ^ $XDG_RUNTIME_DIR/fleet.sock
      |
   fleet CLI, publishers, handlers, notify-forward, the widget, relays
```

- One Rust crate, `overlays/fleet/`, one binary `fleet` with the subcommands
  `hub`, `daemon` and the CLI ones; the protocol types are shared. Packaged
  by an overlay like `typst-eq`, with a dev shell `devShells.fleet` in
  `outputs.nix`. The `rust` skill's conventions apply.
- The hub runs on `consts.fleet.host` (anuramat-root) as a NixOS service
  (DynamicUser), listening on `consts.fleet.port`, opened on `tailscale0`
  only. It replaces `nixos-configurations/anuramat-root/fleet/`.
- The daemon is a Home Manager user service in the `linux` layer
  (`home-modules/linux.nix`; every NixOS host imports that layer), next to
  zellij, which every host has. The primary user gets `linger` on
  anuramat-root, which has no graphical session, so that its daemon runs
  there too.
- Local programs never talk to the hub: the daemon holds the only
  connection and a full replica of the fleet's state, so reads are local
  and instant, and keep working (marked stale) while the hub is unreachable.
- Sandboxed agents reach the core only through relays on their host
  (`agents.relays`), which add the caller's session; the sandbox sees
  neither the daemon's socket nor the key the daemon authenticates with.

## Identity

- The daemon authenticates as its host with the primary user's ssh key
  (`~/.ssh/id_ed25519`, unencrypted on every host): it signs the hub's
  per-connection challenge; the hub checks the signature against that
  host's `clientKeys` from the flake's `keys` output, which it gets at
  build time. No new secrets.
- The sandbox doesn't bind `~/.ssh`, so agents can't connect as their host.
- A host may write only its own keys (`HOST/...`); `fleet/...` keys belong
  to the hub.

## Data model

### State

Retained JSON values under string keys, replicated to every daemon.

- `HOST/NAME`: written by HOST's daemon, e.g. `bgm5/presence`,
  `bgm5/sessions`. A set whose value equals the current one is dropped by
  the daemon, so periodic publishers cost nothing on the wire while
  nothing changes. Setting `null` deletes the key.
- Each entry carries `at`, the hub's time of its last change, which the
  monitor shows as the age of the data.
- `fleet/online`: `{HOST: {since}}`, maintained by the hub from the
  connections: a host is online while its connection is.
- A host's keys survive its disconnect (consumers read `fleet/online` to
  grey them out); on reconnect the daemon sends its keys in full, so a hub
  restart heals itself without persistence.

### Events

`{seq, at, from, type, data}`, broadcast to every daemon, kept by the hub
in a ring buffer (1024 entries) for resuming. `from` is a host, or a
session `HOST:PROJECT:ID` when a relay emits on its behalf. Phase 1 types:
`job.finished`, `uc3.finished`.

### Messages

`{id, from, to, type, data}`, delivered to one host, whose daemon runs the
handler registered for `type` with `data` on stdin and `FLEET_FROM` in the
environment; exit 0 acks it.

- The hub queues messages to an offline host (in memory, at most 256 per
  host) until it acks or the message expires; the sender learns
  `delivered`, `queued` or `expired`.
- The ttl is the sender's, by default the message type's: `notification`
  5 s (equal to notify-forward's wait, so a late delivery can't duplicate
  the tgfy fallback), `agent.message` 24 h (a laptop that's closed for the
  night still gets a job's result in the morning), anything else 1 h.
- Delivery is at least once; the daemon drops ids it has seen recently.

### Derived: the active host

The host the user is at, computed by every daemon from the replica (one
function, shared with the hub's tests), so that it keeps working on a host
cut off from the hub:

1. candidates: online hosts with a `presence` whose `locked` is false and
   whose `state` isn't `away`; a daemon cut off from the hub considers
   only its own host online;
2. prefer `state = active` over `idle`;
3. among those, the latest `since`.

None -> no active host (the user is away from every host).

## Protocol

One TCP connection per daemon, carrying JSON lines. Each direction goes
through one deflate stream for the life of the connection, flushed (sync
flush) after every message: the dictionary carries over between messages,
so the keys, host names and unchanged parts of values that every update
repeats cost a few bytes after their first time, and the full state sent
on a reconnect, which matters most on a bad network, compresses several
times over (measured on synthetic updates: 207 B a message raw, 131 B
deflated one by one, 28 B through a stream that keeps its dictionary).
Plain TCP rather than WebSocket or gRPC: nothing needs HTTP on the hub --
the daemons are its only clients, and the phone reaches the core the way
its Shortcuts reach the hosts now, over ssh to a host, through `fleet`
there; a deflate stream over TCP is a few lines with `flate2`, and keeps
its dictionary, which gRPC's per-message compression doesn't, nor do most
WebSocket libraries' (tungstenite has none); and a reconnect costs no HTTP
upgrade. `fleet status --debug` prints the decoded traffic, since the wire
isn't readable as it is.

- daemon -> hub: `hello {host, signature, resume_seq?, keys}`, `set {key,
  value}`, `emit {type, data}`, `send {id, to, type, data, ttl}`, `ack
  {id}`, `ping`, `pong`, `bye`.
- hub -> daemon: `challenge {nonce}` (first, before `hello`), `welcome
  {seq, state?, events?}`, `set {seq, key, value, at}`, `event {seq, ...}`,
  `message {id, from, type, data}`, `status {id,
  delivered|queued|expired}`, `ping`, `pong`.
- `welcome` sends the full state, or, when `resume_seq` is still in the
  ring buffer, only the sets and events after it.
- Batching: every packet costs ~100 B of IP, TCP, WireGuard and UDP
  headers, more than the few bytes a compressed update takes, so the
  daemon sends few, larger writes rather than many small ones:
  - the interval publishers run on a shared 5 s tick (their intervals are
    multiples of 5 s), and what changed in a tick goes out in one write
    right after it, sets of the same key coalesced to the last value;
  - the other sets and the events wait for the next tick, so they're at
    most 5 s late;
  - urgent writes go at once, taking whatever is pending with them:
    messages, acks, and sets marked urgent (presence, which the active host
    and so the routing of notifications depend on);
  - the hub forwards a daemon's write to every other daemon as one write,
    and sends its own `fleet/online` changes at once (they move the active
    host too).
- Liveness: any write counts; a side that has written nothing for 20 s
  sends a `ping`, answered by a `pong` (TCP keepalive alone takes
  minutes); the hub drops a connection after 60 s without hearing from it,
  which takes the host offline; the daemon reconnects with backoff (1 s
  doubling to 30 s).
- While disconnected, the daemon keeps only the latest value per own key,
  and queues emits and sends (bounded), flushing them on reconnect.
- Before suspend, the daemon (holding a logind delay inhibitor, released on
  `PrepareForSleep`) sends `bye`, so the host goes offline at once instead
  of 60 s later; it reconnects on resume.

## Local API and CLI

JSON lines over `$XDG_RUNTIME_DIR/fleet.sock`; the CLI wraps them:

- `fleet get [PATTERN]`: the matching keys (glob), as one JSON object
  `{KEY: {value, at}}`, plus `fleet/online`.
- `fleet watch [PATTERN]`: the same, then one line per change.
- `fleet set [--now] NAME` (JSON on stdin), `fleet set [--now] -d NAME`:
  this host's `HOST/NAME`; `--now` makes it urgent (see Batching).
- `fleet emit TYPE` (JSON data on stdin).
- `fleet events [TYPE-PATTERN]`: a line per event from now on.
- `fleet send [-t SECONDS] [--ttl SECONDS] HOST TYPE` (JSON data on
  stdin): waits up to `-t` (default 10) for `delivered`; exit 0 delivered,
  1 queued (still undelivered at the timeout), 2 expired or refused.
- `fleet active`: the active host's name, nothing if none.
- `fleet status`: the connection's state, the hub's seq, the last error.

## Nix interface

Declared by the daemon's module in the `linux` layer, set by the module
that owns each piece of data (like `navi.cheats`, `drift.scripts`,
`agents.relays`):

```nix
# HOST/NAME from a command's stdout: with `interval` (a multiple of 5), the
# whole output every INTERVAL seconds, on the shared tick; without, a
# long-running command, each line a new value; restarted with backoff when
# it exits; `urgent` sends its changes at once instead of on the next tick
fleet.publishers.NAME = { command = "..."; interval = 5; urgent = false; };
# runs on each message of type TYPE to this host
fleet.handlers.TYPE = "command";
```

`consts.fleet` becomes `{ host = "anuramat-root"; port = ...; }`.

## Integrations

### 1. Presence

- `HOST/presence = {state: active|idle|away, locked, since}`, `since` being
  the time of the last change of `state`.
- Set by the noctalia module (`home-modules/heavy-linux/desktop/noctalia`):
  `hooks.session_locked`/`session_unlocked` set `locked`; two idle
  behaviors with `action = "command"` set `idle` at 60 s and `away` at
  600 s (next to the existing `screen_off`), their `resume_command`s set
  `active`; all of them with `fleet set --now`.
- Only hosts with a desktop publish it; anuramat-root has none, so it's
  never the active host.

### 2. Fleet monitor

- Hosts publish data, not render trees: the probe (`probe.nix`) splits into
  publishers owned by the modules whose data it is:
  - `HOST/jobs`: the agent user's units (cgroup scan) with `desc`, `eta`,
    `owner` -- in the daemon's module (the `linux` layer), on every host;
  - `HOST/hardware`: power profile, battery, GPU state and processes, VM
    passthrough -- same;
  - `HOST/zellij`: the live zellij sessions, their clients, and their
    panes with what the programs in them report (`list-panes -j`) -- in
    the daemon's module, on every host, anuramat-root included; the zellij
    part of the sessions probe moves there, as a script that the agents'
    sessions probe keeps using for its own, fresh, view;
  - `HOST/sessions`: the agent sessions (sandboxes), as sessions.jq has
    them -- in `agents/sessions` (heavy-linux hosts); the renderer joins
    them with `HOST/zellij` by pane, as host.jq does with the probe's
    lines now;
  - `HOST/presence`, see above; `anuramat-root/uc3`, see 6;
  - `HOST/usage`, see 3.
- The renderer (host.jq, uc3.jq, layout.luau) runs on the viewer, over
  `fleet get`: `fleet --json` builds the sections from the replica (offline
  from `fleet/online`, ages from `at`), the widget and `fleet`/`fleet
  watch` render them as today. The current host's section comes from the
  replica too (its publishers run every 5 s), not from a probe per call.
- Presence shows in each host's header (locked, idle, away), and the
  active host is marked.
- Removed: `fleet-hub`, `fleet-push`, `poll.sh`, the hub poller, the probe
  script sent on stdin, `/run/fleet`, the root-side `fleet/` module.

### 3. Usage limits

- A `usage` publisher (fleet-monitor module) runs every 300 s on hosts with
  the CLIs, and fetches a provider only if its token is fresh (as today)
  and no host's `usage` has that provider younger than 300 s, so the
  account is queried about once per interval for the whole fleet.
- `HOST/usage = {claude?, codex?}`, each with its windows and `at`; the
  monitor shows the freshest per provider.
- Removed: the per-host `tokens` poller.

### 4. Notifications

- notify-forward:
  - routes a local notification by `fleet active`: this host -> nothing;
    another host -> `fleet send -t 5 --ttl 5 HOST notification` (title, body,
    app, origin, image as base64), falling back to tgfy unless `delivered`
    (the ttl equal to the timeout, so a late delivery can't duplicate it);
    none -> tgfy;
  - a notification that arrived from another host is shown, never routed
    again (replaces the "forwarded ones only go to the phone" rule);
  - `fleet.handlers.notification` shows it through D-Bus `Notify`, with
    the origin as the app name, as `show()` does now;
  - keeps the skip list (minus aerc, see below), the ancs4linux exclusion
    and the burst limit.
- `notify` (agents): a relay `notify` whose handler runs `notify-send` on
  the agent's host; notify-forward routes it. The agents' instructions keep
  the same promise (it reaches the user wherever they are, or the phone).
- Mail: `mail-notify` shows a message only when `fleet active` is this
  host, so a mail is notified once, where the user is, and not at all while
  they're away from every host (the phone has its own mail client).
- Removed: the ntfy server (`anuramat-root/ntfy.nix`), `consts.ntfy`,
  `lib.ntfy.send` (`home-modules/base/ntfy.nix`), the ssh lock probes, and
  the `_bg-*` ssh hosts (`home-modules/base/default.nix`), whose only users
  are notify-forward and the fleet monitor.

### 5. Agent sessions across hosts

- `agent-sessions --fleet`: the sessions on every host, from `*/sessions`,
  each with `host` added; `--global` keeps meaning this host.
- `agent-send HOST:PROJECT:ID` (the address that `job` owners and the
  session's own `address` use): for another host, the `agent-sessions`
  relay's handler does `fleet send HOST agent.message`
  `{project, id, from, message}`, where `from` is the caller's address;
  that host's `fleet.handlers."agent.message"` delivers it the way a local
  `agent-send --project=PROJECT ID` does. A message to a session on this
  host keeps the local path.
- The delivered `<agent-message>` carries the sender's full address, so a
  reply can go back across hosts.
- The agents' instructions (`agents.instructions`) document both.

### 6. Completion goes to the owner

- Jobs: the `jobs` publisher (or a watcher next to it) notices a new
  `result` in `${sharedDir}/jobs/NAME/`, emits `job.finished {host, name,
  result, owner}`, and, when the job has an `owner`, sends it an
  `agent.message` ("job HOST:NAME: RESULT"). Notified jobs are remembered
  in `$XDG_STATE_HOME/fleet/jobs-notified`, so a daemon restart doesn't
  repeat them.
- uc3: the hub's poller (`hub.py`), when jobs leave the queue, asks the
  accounting about them (one batched `sacct`, as `wait()` does) and
  appends `JOBID|STATE|EXITCODE|OWNER` lines to a `finished` file next to
  `status`; a publisher of the primary user on anuramat-root (a member of
  the hub user's group) follows it, emits `uc3.finished`, and sends the
  owner an `agent.message`.
- `job wait` and `uc3wait` stay for blocking waits; the skills say that the
  owner session gets a message when its jobs finish, so it needn't keep a
  waiter in the background.

### 7. uc3 snapshot and its demand signal

- anuramat-root publishes `anuramat-root/uc3` (the snapshot, as data) from
  the hub user's `status` whenever it changes.
- The `watched` signal: the publisher touches `/run/uc3/watched` while some
  online host's presence isn't `away`, replacing the touch by every monitor
  read (`fleet-hub get`).

## Testing

The crate is SLOP, so tests come first among its priorities:

- unit tests: the active-host function, key ownership, the equal-value
  drop, message queueing, expiry and dedupe, resume vs full state, the
  signature check (including a wrong host's key);
- integration tests in the crate: a hub and several daemons in-process
  over localhost, with dropped connections, a restarted hub, a resume past
  the ring buffer, a host that suspends (`bye`), queued messages delivered
  on reconnect, and the CLI's exit codes;
- a NixOS VM test (`pkgs.testers.runNixOSTest`, see AGENTS.md) with the
  hub and two hosts running the real modules: publishers, handlers,
  `fleet send` to an offline host, and the monitor's `fleet --json`; built
  on demand, not by `nix flake check`.

## Acceptance criteria

1. `nix flake check` passes, and the pre-commit hooks pass.
2. The crate's tests and the VM test pass; `cargo clippy` is clean.
3. The fleet monitor shows the same information as before, from the core:
   no ssh in any of its paths; a host that suspends shows offline within a
   few seconds, one that loses its network within ~60 s.
4. On a host that isn't the active one, `notify-send test` appears only on
   the active host; with every host locked or away, it goes to tgfy; no ssh
   lock probes remain.
5. A new mail is notified only on the active host.
6. An agent on one host sends `agent-send HOST:PROJECT:ID` to a session on
   another, which receives it with the sender's full address and can reply.
7. A finished `job` and a finished uc3 job each deliver a message to their
   owner session, once, also when the owner's host was offline at the time
   (queued) and comes back within the message's ttl.
8. The removed pieces are gone: `fleet-hub`, `fleet-push`, the pollers, the
   ntfy server, `consts.ntfy`, `lib.ntfy`, the `_bg-*` hosts, the ssh lock
   probes.
9. Measured on the wire (packets and bytes per host) with the monitor open:
   an idle fleet sends only a ping and a pong per 20 s per connection; a
   busy one at most one write per 5 s tick besides urgent ones; a
   reconnect's full state goes compressed.

## Open questions

None at the moment.
