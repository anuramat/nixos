---
name: navi-cheat-testing
description: how tests of the navi cheats have run destructive commands by accident, and how to drive them safely
metadata:
  type: project
---

Two accidents while testing `home-modules/base/navi/cheats/` through tmux:

- 2026-12-11: navi picks a placeholder's candidate by itself when there is
  exactly one, so the finished command reached the bash prompt earlier than
  the scripted keys expected, and a leftover Enter ran it: `sudo dd ...
  of=/dev/nvme0n1`. Only the sandbox, which doesn't let `sudo` gain
  privileges, stopped it.
- 2026-12-14: `bash -c "$(navi --print --best-match ...)"` in a shell
  without a tty. The picker can't run there, so the placeholder became an
  empty string, `"<dcim>/"` became `"/"`, and the command copied the
  sandbox's root into `/tmp` until it was full.

**Why:** the test shell is a real one: whatever is on its prompt is one
Enter away from running.

**How to apply:**

- Put stubs of `sudo`, `dd` and the like first on the test shell's `PATH`.
- Look at the screen before each Enter, instead of sending a fixed
  sequence of keys.
- Run `navi --print` inside tmux, as it needs a tty, and check that the
  printed command has the path you expect before you run it.
- In a cheat, keep a trailing `/` in the candidates, not after the
  placeholder, so that an empty pick fails instead of meaning `/`. For a
  target that gets written to, filter the candidates (e.g. only USB disks)
  and add `--fzf-overrides '--no-select-1'`.
