# Testing the sessions in a sandbox

The `agent-sessions` handler and `agent-session-hook` (`default.nix`) can be
exercised end to end in a sandbox, without a switch:

- Build the scripts from the worktree with `nix build --impure -f FILE` over
  `builtins.getFlake "git+file://PATH"` (`?rev=SHA` for a commit), the
  out-link in the working directory: `hm.agents.relays.agent-sessions` (the
  handler's path; wrap it in `pkgs.writeText`), `hm.lib.agents.sessions.withHooks
  { }` as JSON (the hook script's path is in its commands), and the wrappers
  from `hm.home.packages` by name.
- The scripts are `writeShellApplication`s: copy them and `sed` a stub
  directory into their `export PATH="` line. The handler calls
  `agent-sessions-list` by store path, which holds the probe and calls
  `fleet-zellij` (home-modules/linux/fleet) by its own: patch those copies
  too, and `sed` the handler to call them. Stubs: `zellij`
  (`list-sessions -n`, `action list-clients`, and `action list-panes -j` from
  a JSON file: `[{id, is_plugin: false, program_status: [{state,
  updated_ms}]}]`), and for the hook `relay-client`, which execs the patched
  handler with `RELAY_PID`, `RELAY_CALLER` and `RELAY_CWD`.
- A fake session in pane N: `env ZELLIJ_SESSION_NAME=s ZELLIJ_PANE_ID=N bash
  -c 'cd DIR && exec -a agent-sandbox:claude python3 -c "import time;
  time.sleep(600)"'`, with `$XDG_RUNTIME_DIR/agent-sessions/PID/{inbox/,session}`
  under a scratch `XDG_RUNTIME_DIR`. Not `sleep`: coreutils is multicall,
  and dies on the fake argv0. The sandbox's own pid 1 matches the probe
  too, with the real cwd: keep the fakes in scratch directories, and create
  `agent-sessions/1`, or the probe complains on stderr.
- Kill the fakes by their pids; never `pkill -f` a pattern that the calling
  shell's own command line contains.
- `agent-lock`: run the handler in the background, and release the lock by
  removing the holder's `lock` or rewriting its pane status (it polls every
  5 s). The real relay path: a python `accept()` loop on
  `$XDG_RUNTIME_DIR/agent-sessions.sock` that spawns `../relay/receiver.py
  HANDLER` with the connection as stdin, and `../relay/client.py
  agent-sessions 0 lock`; the caller is then pid 1, so the fake holder has
  to start in `readlink /proc/1/cwd`.
- The wrappers' zellij check: run the built wrapper under `script -qec` with
  a scratch `XDG_RUNTIME_DIR`; past the check it dies in the nested bwrap,
  as expected. Never run `claude`/`codex` from PATH in the sandbox, not even
  `--version`: they are these wrappers, and their startup cleans up
  `$XDG_RUNTIME_DIR/agent-sessions`.

For what hook output looks like in the real TUIs, see the
`sandbox-gui-testing` skill.
