# zellij keybinds, in a nested zellij

- The real config, built from the checkout: `nix build --no-link --print-out-paths
  '.#nixosConfigurations.HOST.config.home-manager.users.USER.xdg.configFile."zellij/config.kdl".source'`;
  it pulls in the scripts that its binds reference.
- Start: `tmux -L zjtest new-session -d -x 200 -y 50 "env -u TMUX -u TMUX_PANE
  ZELLIJ_SOCKET_DIR=$TMPDIR/zj XDG_RUNTIME_DIR=$TMPDIR/run zellij --config CFG -s aa"`, then
  `tmux set -g window-size manual`. From outside, export the same `ZELLIJ_SOCKET_DIR`, unset
  `ZELLIJ*`, and use `zellij -s aa action ...`, `zellij -s aa run -- CMD`, `action write-chars
  ...`, `action write 13`.
- `-u TMUX` matters: the user's `FZF_DEFAULT_OPTS` has `--tmux=...`, and fzf prefers a tmux popup
  over a zellij floating pane when both are in the environment.
- Keys: `tmux send-keys -t t:0 M-s` is `Alt s`, `M-Tab` is `Alt Tab`.
- State: `zellij -s S action list-clients` shows the pane each client is focused on;
  `list-panes -j` has `program_status`; `current-tab-info` only works from inside a pane. A pane
  reports its state with `printf '\033]7501;state=working\033\\'` (`idle`, `working`, `done`,
  `blocked:kind=permission`, `error`).
- zellij 0.46: a second `keybinds` block is ignored; `switch-session` to the current session is
  a silent no-op; opening the inbox marks items seen, so `GoToNextAttention` then skips them;
  `Run "CMD" { background true; }` runs without a pane, with the origin pane's `ZELLIJ*`
  environment.
- Fake agent sessions: `home-modules/heavy-linux/agents/sessions/README.md` in `/etc/nixos`.
