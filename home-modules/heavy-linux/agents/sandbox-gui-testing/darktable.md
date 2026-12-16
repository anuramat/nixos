# darktable

## X11, for benchmarks and behaviour

- `nix shell nixpkgs#xvfb-run nixpkgs#xdotool nixpkgs#imagemagick -c xvfb-run -a -s "-screen 0 2560x1440x24" script.sh`,
  with `unset WAYLAND_DISPLAY; GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1` and
  `darktable --configdir D/cfg --cachedir D/cache --library D/cfg/library.db [FOLDER]`.
- Scratch config: copy `~/.config/darktable/darktablerc`, drop the `collect` keys, set
  `write_sidecar_files=never`, `run_crawler_on_start=FALSE`, `ui_last/window_w/h`, and
  `ui/show_welcome_screen=FALSE`, or a modal welcome dialog swallows all input. darktable writes
  the rc back on exit.
- Images: the photo library isn't visible; test raws are in
  `/home/anuramat/shared/vignetting_examples_z5ii` (copy them under new names for more).
  Numbered JPEGs (`magick -size 1500x1000 xc:gray -annotate 0 N`) import fine and make
  screenshots readable. Group them with `UPDATE images SET group_id=...` in the scratch
  library.db, and keep a copy to restore per run (`ui_last/grouping=TRUE|FALSE` collapses
  groups). `~/.config/darktable/library.db` is readable: copy it to time SQL against the real
  library.
- No window manager: `xdotool windowfocus $(xdotool search --onlyvisible --name darktable | head -1)`
  before sending keys. Default keys: `f` sticky full preview, `x` culling, up/down group strip,
  space/backspace in the darkroom; double-click a thumbnail to enter the darkroom (`d` does
  nothing), `l` to go back.
- Timing: `-d control -d input` logs each key (`[dt_shortcut_move] shortcut received`) and job
  (`load image N mip M`, `develop process image`) with timestamps; redirect with `>>` so marker
  lines echoed by the script interleave. Main-thread CPU: `/proc/PID/task/PID/stat`.
  `-d lighttable -d perf -d cache` logs `got surface WxH created in S sec` and `grab mip N for
  ID=I from disk cache`; the `[lighttable] expose` after it is the image on screen.
  `perf record -D MSEC --user-callchains -g` as a prefix profiles only the stepping; every thread
  has the same comm, so filter the main thread with `--tid PID`. Fill the disk cache with
  `darktable-generate-cache --min-mip 0 --max-mip 7 --core --configdir .. --cachedir .. --library ..`.
- ll7's screen (3200x2000 at 1.5, so GTK renders at 2x): `-screen 0 4266x2666x24`, `GDK_SCALE=2`,
  `ui_last/window_w/h=2133/1333`; its display profile is
  `nixosConfigurations.anuramat-ll7.config.home-manager.users.anuramat.xdg.configFile."darktable/color/out/display.icc".source`,
  set with `ui_last/color/display_type=0` and `display_filename`.
- State is easier to assert from Lua than from pixels: a `dt.control.dispatch` loop that appends
  `dt.gui.selection()`, `dt.gui.action_images` and ratings to a file on every change, with
  `MARK` lines echoed by the driver between steps (it makes darktable abort at quit, like the
  installed build; ignore it). A luarc copied from the store is read-only: `chmod u+w` first.
- A filter that hides rejected images, for the scratch rc, under
  `plugins/lighttable/filtering/`: `num_rules=1`, `item0=33`, `mode0=0`, `off0=0`, `top0=1`,
  `string0=>=0`.
- A/B builds: `pkgs.darktable.overrideAttrs` with one patch filtered out of `patches` (plus
  `dontStrip`, `-g`) builds in about 5 minutes; compare with the installed binary
  (`readlink -f /etc/profiles/per-user/anuramat/bin/darktable`), which equals the flake's.

## Wayland, for GDK backend bugs

The user's darktable runs on Wayland (niri), which the X11 setup doesn't exercise.

- Nested niri: `Xvfb :77 -screen 0 1920x1200x24 -nolisten tcp` (nixpkgs#xorg-server), then
  `LD_LIBRARY_PATH=<libxcursor,libx11,libxi,libxrandr,libxkbcommon,libxrender,libxcb,libxfixes,libglvnd>/lib
  LIBGL_ALWAYS_SOFTWARE=1 DISPLAY=:77 niri -c min.kdl -- sh -c 'env -u DISPLAY -u LD_LIBRARY_PATH
  GDK_BACKEND=wayland darktable ...'`: niri's winit backend dlopens those X libraries. Drive it
  with `DISPLAY=:77 xdotool` (mouse works; keys didn't reach menus). The niri window starts at
  1280x800; `xdotool windowsize` only sometimes takes.
- `WAYLAND_DEBUG=1` on darktable logs the protocol (focus, popups, grabs) to its stderr.
- Start darktable under gdb (see the `profiling` skill), e.g. `gdb -batch -x defs.gdb -ex 'break
  gtk_dialog_run' -ex run --args $DT/bin/darktable ...`, or LD_PRELOAD a shim built without
  linking GTK and with `NIX_HARDENING_ENABLE="" -Wl,-z,lazy` (bindnow breaks it in the wrapper
  process). No debug info: read GTK structs by offsets from `objdump -d
  --disassemble=ACCESSOR` of the same store paths; gdb `define` splits arguments on spaces, so
  pass a convenience variable.
- Crashes on ll7: `ssh anuramat-ll7 journalctl -t systemd-coredump -o cat` has the stack of every
  thread; the core and `/tmp/darktable_bt_*.txt` need `hostrun -h anuramat-ll7`
  (`coredumpctl debug PID --debugger-arguments="-batch -x FILE"`).
