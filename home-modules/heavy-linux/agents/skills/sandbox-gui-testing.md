The sandbox has no display, and can't reach the user's compositor,
zellij or tmux, but nested ones work:

- GUI apps: `nix shell nixpkgs#xvfb-run nixpkgs#xdotool
  nixpkgs#imagemagick -c xvfb-run -a -s "-screen 0 WxHx24" SCRIPT`,
  with `unset WAYLAND_DISPLAY; GDK_BACKEND=x11
  LIBGL_ALWAYS_SOFTWARE=1`; screenshot with `import -window root
  shot.png`, then read the PNG. There is no window manager:
  `xdotool windowfocus` a window before sending keys.
- Run `xvfb-run -a` jobs one at a time: parallel ones can land on
  the same display, and every screenshot then shows the same window.
- Terminal apps: `tmux -L NAME new-session -d -x 200 -y 50 CMD`,
  `tmux -L NAME send-keys`, `tmux -L NAME capture-pane -p` (`-e` for
  colours). Unset `TMUX` and `ZELLIJ*` in the app's environment
  first: the user's `FZF_DEFAULT_OPTS` and some plugins change
  behaviour inside them.
- Never `pkill -f` a pattern that your own shell's command line
  contains: it kills the shell.

Notes per app, in `apps/` in this skill's directory, read the one
you need:

- `nvim.md`: screenshots of nvim and image previews (kitty,
  ghostty), the nixvim build to test
- `darktable.md`: benchmarks and behaviour under X11, and GDK
  Wayland bugs under a nested niri, with gdb
- `zellij.md`: keybinds and plugins in a nested zellij
- `agent-tuis.md`: hook and settings changes in the real claude and
  codex TUIs
- `aerc.md`: aerc against a local Stalwart JMAP server
- `zotero.md`: headless Zotero with a throwaway profile
