Run long `nix build`s with `--log-format internal-json 2>LOG`, so
you can report their progress: the last
`"action":"result","type":105` entry of the builds (activity type
104) and downloads (type 103) activities holds `[done, expected,
running, failed]`.
