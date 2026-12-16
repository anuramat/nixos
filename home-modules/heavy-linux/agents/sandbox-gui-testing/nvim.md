# nvim and terminal UIs, screenshotted

- `nix shell nixpkgs#xvfb-run nixpkgs#kitty nixpkgs#imagemagick -c xvfb-run -a -s "-screen 0 1600x1000x24" script.sh`,
  where the script starts `kitty --config NONE ... sh -c 'exec nvim FILE'` in the background with
  `LIBGL_ALWAYS_SOFTWARE=1`, waits, and runs `import -window root shot.png`. kitty supports the
  graphics protocol with unicode placeholders, like the user's ghostty.
- Unset `ZELLIJ*`, `SSH_CLIENT` and `SSH_CONNECTION` first: with them set, snacks.image decides
  that the terminal can't do placeholders. In headless runs, `SNACKS_GHOSTTY=true
  SNACKS_ZELLIJ=false SNACKS_SSH=false` forces it instead.
- The user's ghostty runs under xvfb too: use the installed
  `/etc/profiles/per-user/anuramat/bin/ghostty` (`pkgs.ghostty` from the flake builds from
  source) with `GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 --config-default-files=false
  --gtk-single-instance=false -e CMD`; its screenshots come out upside down (`magick -flip`).
  Prefer it over kitty for images: kitty under xvfb sometimes leaves re-placed images blank.
- The package from `.#nixosConfigurations.HOST.config.home-manager.users.anuramat.programs.nixvim.build.package`
  has the new plugins, but reads `init.lua` from the activated `~/.config/nvim`: to test config
  changes, also build `...programs.nixvim.build.initFile` and pass it with `-u`.
