---
name: pebble-emulator-in-sandbox
description: how to build and test the Pebble watchapp in the agents' sandbox
metadata:
  type: reference
---

Build and test the watchapp as in `nixos-configurations/anuramat-root/pebble/README.md`:
`emulator.sh` there works in the sandbox as it is. What the sandbox needs besides:

- `mkdir -p /var/tmp` first: `pebble build` puts a symlink there.
- Don't use the emulator of `nix develop .#pebble` (`pebble install --emulator`):
  its phone simulator fails on the read-only `/usr/share`.
- `/tmp` is gone after the session, and with it the SDK and the firmware's build:
  start `emulator.sh build` in the background early.
