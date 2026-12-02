# Kagi Mail: aerc over JMAP, and a notification on new mail that opens it
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (inputs.self.consts.user) email name;
  inherit (config.wayland.systemd) target;
  host = "mail.kagimail.com";
  # every host shows its own, so notify-forward skips them by the desktop entry
  notify = pkgs.writeShellApplication {
    name = "mail-notify";
    runtimeInputs = [ pkgs.libnotify ];
    text = ''
      action=$(notify-send --app-name=aerc --hint=string:desktop-entry:aerc --action=default=Open 'New mail')
      # the login shell, for the session's PATH and EDITOR
      [ "$action" != default ] || exec ${config.home.sessionVariables.TERMCMD} +new-window -e bash -lc aerc
    '';
  };
in
{
  accounts.email.accounts.kagi = {
    primary = true;
    address = email;
    realName = name;
    userName = email;
    # an app-specific password: kagimail.com -> Settings -> External Clients
    passwordCommand = [
      (lib.getExe' pkgs.coreutils "cat")
      config.lib.secrets.kagimail.path
    ];
    # for imapnotify
    imap = {
      inherit host;
      port = 993;
    };
    imapnotify = {
      enable = true;
      boxes = [ "Inbox" ];
      # goimapnotify also runs it once on connecting, with no messages counted;
      # detached, since noctalia keeps a notification with an action open in
      # its history, and goimapnotify waits for the output
      onNotify = "{{if .ExistingEmail}}${lib.getExe notify} >/dev/null 2>&1 &{{end}}";
    };
    aerc = {
      enable = true;
      extraAccounts = {
        source = "jmap://${lib.escapeURL email}@${host}/.well-known/jmap";
        outgoing = "jmap://";
        use-labels = true;
        cache-state = true;
      };
    };
  };

  programs.aerc = {
    enable = true;
    extraConfig = {
      # the store's accounts.conf is world-readable, but holds no credentials
      general.unsafe-accounts-conf = true;
      # the stock ones, which a config of our own would otherwise lack
      filters = {
        "text/plain" = "colorize";
        "text/calendar" = "calendar";
        "message/delivery-status" = "colorize";
        "message/rfc822" = "colorize";
        "text/html" = "! html";
        ".headers" = "colorize";
      };
    };
  };

  services.imapnotify.enable = true;
  # with the graphical session, rather than with any login: without a
  # notification daemon notify-send never returns
  systemd.user.services.imapnotify-kagi = {
    Unit = {
      After = [ target ];
      PartOf = [ target ];
    };
    Install.WantedBy = lib.mkForce [ target ];
  };
}
