---
name: pebble-emulator-in-sandbox
description: how to run the Pebble SDK and its emulator in the agents' sandbox, to test the watchapp
metadata:
  type: reference
---

`nix develop .#pebble` works in the sandbox (the app is in
`nixos-configurations/anuramat-root/pebble/app`), but the tools need help:

- `mkdir -p /var/tmp` first: `pebble build` puts a symlink there.
- Set `TMPDIR` to a fixed directory: the tool keeps the running emulator's state
  there, and `nix develop` changes it on each call.
- STPyV8 (the phone simulator's JS engine) fails on the read-only `/usr/share`:
  put a copy of its `STPyV8.py` with `except PermissionError` changed to
  `except OSError` first in `PYTHONPATH`, and keep the rest of `PYTHONPATH`.
- Pass `--vnc --emulator emery` to every command: there's no display. Buttons:
  `pebble emu-button click down`; touches: `nix shell nixpkgs#vncdo -c vncdo -s
  localhost::5901 move X Y mousedown 1 pause 0.1 mouseup 1`; pictures: `pebble
  screenshot --no-open FILE`.
- The phone simulator follows `http_proxy`, so a local server can stand in for
  anuramat-root; set `no_proxy=localhost,127.0.0.1`, as the tool talks to the
  emulator over localhost. It doesn't fire `onerror` on a failed connection,
  unlike the iOS app.
