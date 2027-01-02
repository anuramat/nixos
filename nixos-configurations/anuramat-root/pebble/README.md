# pebble

The fleet monitor on a Pebble Time 2 (`emery`): this host serves its rows, as
plain text, at `http://anuramat-root:7471/`, to the tailnet only (`default.nix`,
`rows.jq`), and the watchapp, `app/`, shows them. The phone fetches them, in the
Pebble app, when the watch asks: every 5 s while the watchapp is open. It needs
Tailscale to be connected on the phone.

The list starts with the agent sessions that are stuck until the user acts: the
ones that the user was notified of (`home-modules/heavy-linux/agents/notify`) and
hasn't replied to, with what they need, and, in red, the ones whose turn failed,
e.g. at a usage limit; then come the sections of the monitor.

Up and down scroll the list, and select shows a row in full; by touch, a tap
selects a row, and another one opens it.

## Building

`nix develop .#pebble` (in /etc/nixos), then in `app/`:

```sh
pebble sdk install 4.33.1 # once; the version of pebble.nix's toolchain
pebble build              # -> build/app.pbw
```

## Installing

Open the `.pbw` on the phone with the Pebble app, e.g. from Telegram's share
sheet, after `tgfy build/app.pbw </dev/null`. Or enable the LAN developer
connection in the Pebble app, and run `pebble install --phone IP`.

## Testing

- `emulator.sh` runs it on the firmware version that the watch has, without a
  display. The simulated phone fetches the rows from this host like the real one
  does, or, with `http_proxy` set to a local server on the first `pebble` call,
  whatever that answers:

  ```sh
  ./emulator.sh build v4.48.4 # once, ~4 min; needs /tmp/pebbleos not to exist
  ./emulator.sh run &
  ./emulator.sh pebble install app/build/app.pbw
  ./emulator.sh pebble emu-button click down
  ./emulator.sh pbl touch 100 100
  ./emulator.sh pbl screenshot --output /tmp/shot.png
  ./emulator.sh pebble logs
  ```

  Don't rely on `pebble install --emulator emery` instead: there, as opposed to
  on a watch, apps can read through null pointers (`null-reads.patch`). A watch
  shows nothing when an app crashes, it just returns to the launcher.
- `nix build .#fleet-test` covers the endpoint.
