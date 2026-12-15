{
  pkgs,
  lib,
  config,
  ...
}:
let
  chooser = pkgs.xdg-desktop-portal-termfilechooser;
  # The portals are D-Bus activated by whichever client asks first, also between niri sessions
  # (right after niri quits, before the next one exports WAYLAND_DISPLAY), and then run without
  # a display: the file chooser's terminal can't open. Requisite= fails an activation outside
  # the session; After= makes one during niri's start wait until niri has exported its
  # environment.
  inSession = ''
    [Unit]
    After=${config.wayland.systemd.target}
    Requisite=${config.wayland.systemd.target}
  '';
in
{
  xdg.configFile =
    lib.genAttrs
      (
        [ pkgs.xdg-desktop-portal ] ++ config.xdg.portal.extraPortals
        |> map (p: "systemd/user/${p.pname}.service.d/session.conf")
      )
      (_: {
        text = inSession;
      })
    // {
      "xdg-desktop-portal-termfilechooser/config" = {
        # the chooser reads its config once, at startup, and would keep launching the terminal of
        # an old generation; there is no user manager to talk to when activating at boot
        onChange = "${config.systemd.user.systemctlPath} --user try-restart ${chooser.pname}.service || :";
        text =
          let
            wrapper = pkgs.writeShellApplication {
              name = "yazi-wrapper";
              runtimeInputs = with pkgs; [
                yazi
                gnused
                bash
              ];
              # run, not read: reading it would build the package to evaluate a host
              text = ''exec ${chooser}/share/xdg-desktop-portal-termfilechooser/yazi-wrapper.sh "$@"'';
            };
            # no single instance: the wrapper blocks until the terminal exits
            term = "${config.home.sessionVariables.TERMCMD} --gtk-single-instance=false -e";
          in
          # ini
          ''
            [filechooser]
            cmd=${lib.getExe wrapper}
            default_dir=$HOME/Downloads
            env=TERMCMD=${term}
          '';
      };
    };

  # Qt apps (e.g. Telegram) draw their own file dialogs unless the platform theme hands them to
  # the portal
  stylix.targets.qt.standardDialogs = "xdgdesktopportal";
  # GTK 4 uses the portal whenever there is one, GTK 3 only when told to
  home.sessionVariables.GTK_USE_PORTAL = "1";

  xdg = {
    portal = {
      enable = true;
      extraPortals = [
        chooser
        pkgs.xdg-desktop-portal-wlr
        pkgs.xdg-desktop-portal-gtk
        # TODO read and verify that all needs are covered with no overlap <https://wiki.archlinux.org/title/XDG_Desktop_Portal>
      ];
      config.common = {
        "org.freedesktop.impl.portal.FileChooser" = "termfilechooser";
        "org.freedesktop.impl.portal.ScreenCast" = "wlr";
        "org.freedesktop.impl.portal.Screenshot" = "wlr";
        default = "gtk";
      };
    };
  };
}
