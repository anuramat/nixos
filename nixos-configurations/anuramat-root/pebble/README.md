# pebble

The fleet monitor on a Pebble Time 2 (`emery`): this host serves its rows, as
plain text, at `http://anuramat-root:7471/`, to the tailnet only (`default.nix`,
`rows.jq`), and the watchapp, `app/`, shows them. The phone fetches them, in the
Pebble app, when the watch asks: every 5 s while the watchapp is open. It needs
Tailscale to be connected on the phone.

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

- `pebble install --emulator emery` runs it in an emulator, which fetches the
  rows from this host like the phone does, or, with `http_proxy` set to a local
  server, whatever that answers.
- `nix build .#fleet-test` covers the endpoint.
