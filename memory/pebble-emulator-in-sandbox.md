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
  unlike the iOS app and the newer `pypkjs` below.

That runs firmware 4.33.2. To run a newer one, e.g. the watch's own:

- Build it: clone `coredevices/PebbleOS` in `/tmp` at the tag, with submodules
  (shallow), and in its `nix develop`, with the directory of gcc's
  `libatomic.so` in `NIX_LDFLAGS` (`-L`), run `pbl configure --board
  qemu_emery`, `pbl build`, and `cmake --build build --target=qemu_image_spi`.
- Start the `qemu-pebble` command that `pbl --dry-run run` prints, headless:
  `-display` replaced by `-vnc 127.0.0.1:7`, `-audiodev none,id=snd0`, `-L` the
  `lib/pc-bios` of the SDK's toolchain, `-monitor unix:SOCKET,server=on,wait=off`.
- The `pebble` of `nix develop .#pebble` can't talk to it: install
  `pebble-tool` 5.5.1 from PyPI in a venv, and run `pebble install FILE --qemu
  localhost:12344 --qemu-console localhost:12345 --pypkjs --platform emery`.
- `screendump FILE.ppm` and `sendkey up|down|left|right` (left is back, right
  is select) on the monitor's socket; `vncdo capture` gives a black picture.

Testing in the emulator misses null dereferences: its flash starts at address 0,
so apps can read there, while on a real watch they crash, which only shows as a
return to the launcher. To catch them, add 0x20 to the base of the "firmware"
region in `kernel/mpu.c`, and take it off its size, before building the newer
firmware; `pebble logs` then prints `App fault!` with the address.
