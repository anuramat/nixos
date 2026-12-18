# fleet

SLOP: AI-owned. Written by an agent with little supervision; the rest of the
repo uses it only through the `fleet` CLI, the daemon's config, and the Nix
glue around it.

The state, event and message core that the hosts share. One binary, `fleet`:

- `fleet hub --listen ADDR:PORT --keys FILE`: the hub, on one host. It holds
  the state, a ring buffer of the recent sets and events, and the queued
  messages, in memory only. FILE is `{"HOST": ["ssh-ed25519 AAAA...", ...]}`:
  the hosts it knows, and the keys they sign in with.
- `fleet daemon --config FILE`: the daemon, on every host, the only one that
  talks to the hub. It keeps a replica of the state, runs the publishers and
  the message handlers, and serves the CLI on `$XDG_RUNTIME_DIR/fleet.sock`
  (or `$FLEET_SOCKET`).
- the CLI, a client of that socket: `get`, `watch`, `set`, `emit`, `events`,
  `send`, `active`, `status`; see `fleet --help`. Exits with 3 when the daemon
  can't be reached, or on a usage error.

## The daemon's config

```json
{
  "host": "anuramat-bgm5",
  "hub": "anuramat-root:7470",
  "key": "/home/USER/.ssh/id_ed25519",
  "publishers": {
    "NAME": { "command": "...", "interval": 5, "urgent": false }
  },
  "handlers": { "TYPE": "command" }
}
```

- `key`: an unencrypted OpenSSH ed25519 key, whose public half the hub has for
  this host; the daemon signs the hub's per-connection nonce with it (SSHSIG,
  namespace `fleet`).
- publishers: `HOST/NAME` from a command's stdout, run with `sh -c`. With an
  `interval` (seconds, a multiple of 5), the whole output, parsed as one JSON
  value (empty: deleted), on the shared 5 s tick; a failing run keeps the
  previous value, and a run still going at its next tick skips it. Without
  one, a long-running command, each line a value, restarted with backoff
  (1 s doubling to 60 s) when it exits.
- handlers: run with `sh -c` on each message of the type to this host, with
  the data (JSON) on stdin and `FLEET_FROM` (the sender) and `FLEET_TYPE` in
  the environment; exit 0 delivers it; a failure, 60 s, or a type without a
  handler refuses it.
- optional: `socket`, `keys_file` (where the keys set through the CLI are kept
  across restarts, default `$XDG_RUNTIME_DIR/fleet.keys.json`), `logind`
  (default true: go offline before a suspend), `tuning` (timings, for the
  tests).

## Behavior

- State: JSON values under `HOST/NAME`, each with `at`, the time of its last
  change; a host writes only its own; null deletes; a set that changes
  nothing is dropped before the wire. `fleet/online` is `{HOST: {since}}`,
  kept by the hub. A host's keys outlive its connection; on connecting, the
  daemon sends all of its own, which replace the hub's copy, so a restarted
  hub heals.
- Events: `{seq, at, from, type, data}`, to every daemon.
- Messages: `fleet send HOST TYPE` waits up to `-t` (default 10 s) for the
  delivery: exit 0 delivered, 1 not yet (queued for an offline host, or
  pending), 2 expired or refused. The hub queues up to 256 per host until the
  ttl (`--ttl`; by default 5 s for `notification`, a day for `agent.message`,
  an hour for the rest); delivery is at least once, and the daemon drops ids
  that it has seen.
- The active host (`fleet active`): among the online hosts whose
  `HOST/presence` (`{state: active|idle|away, locked, since}`) is unlocked
  and not away, an active one over an idle one, then the latest `since`. A
  daemon cut off from the hub sees only its own host online.

## Wire

TCP; JSON lines (`src/proto.rs`) through one raw deflate stream per direction
for the life of the connection, sync-flushed after each write, so the
dictionary carries over and repeated keys and values cost a few bytes. Writes
are batches: the publishers' changes go out once per tick, after it; other
sets and events wait for the next tick; messages, acks, `set --now` and
`urgent` publishers go at once, with whatever is pending. The hub forwards a
daemon's read as one write to each other daemon, and its `fleet/online`
changes at once. The daemon pings after 20 s without writing, the hub after
30 s; either drops a connection silent for 60 s; the daemon reconnects with
backoff (1 s doubling to 30 s), resuming from the last seq it saw if the hub's
ring buffer (1024) still has it, or else getting the full state. Before a
suspend (a logind delay inhibitor), the daemon says `bye`, so the host goes
offline at once; it reconnects on resume. `fleet status --debug` prints the
decoded traffic.

## Files

- `src/hub.rs`: the hub; `HubCore` is its logic without I/O
- `src/daemon.rs`: the daemon's state machine, its connection, the local
  socket
- `src/publish.rs`, `src/sleep.rs`: the publishers, the suspend handling
- `src/cli.rs`, `src/local.rs`: the CLI and the local socket's requests
- `src/proto.rs`, `src/wire.rs`, `src/auth.rs`: the messages, the deflate
  framing, the signatures
- `src/state.rs`: ownership and the active host
- `tests/fleet.rs`: a hub and daemons in-process over localhost, with a
  counting proxy for the wire's cost, and a mock logind on a bus of its own
  (`dbus-daemon` on `PATH`) for the suspend

## Development

`nix develop .#fleet` (in /etc/nixos), then `cargo test`, `cargo clippy
--all-targets`, `cargo insta review` for the snapshots.
