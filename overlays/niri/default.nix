# touchscreen gestures, which niri lacks, come from the niri-tablet patch
# series. the first local patch is a fix: smithay forwards virtual keyboard
# keys straight to the focused client (niri#2212), so it matches them against
# binds. the rest are features. niri hides everything but the lock surface
# while locked, so the second adds an `above-lock` layer rule, which can keep
# an on-screen keyboard over the lock screen; the third lets an edge swipe
# fire while locked, like a bind's `allow-when-locked`. niri takes 3- and
# 4-finger touchpad swipes even from a client that inhibits shortcuts, like
# looking glass holding the input; a fourth passes them on. A fifth reports
# the focused surface's shortcuts inhibitor on the IPC event stream, so that
# keyd can drop the remaps while looking glass captures. A sixth lets `niri
# msg action screenshot-window --id` work while locked, so that a script can
# keep watching a window, e.g. looking glass, behind the lock screen
{ inputs, lib, ... }:
_final: prev: {
  niri = prev.niri.overrideAttrs (old: {
    patches =
      (old.patches or [ ])
      ++ (
        lib.filesystem.listFilesRecursive "${inputs.niri-tablet}/pkg" |> lib.filter (lib.hasSuffix ".patch")
      )
      ++ [
        ./niri-virtual-keyboard-binds.patch
        ./niri-above-lock.patch
        ./niri-edge-swipe-when-locked.patch
        ./niri-inhibit-gestures.patch
        ./niri-ipc-shortcuts-inhibit.patch
        ./niri-screenshot-window-when-locked.patch
      ];
  });
}
