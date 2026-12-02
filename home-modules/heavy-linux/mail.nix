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
  # one notification per new message, with its sender and subject; a click
  # opens aerc; every host shows its own, so notify-forward skips them by the
  # desktop entry
  notify = pkgs.writers.writePython3Bin "mail-notify" { flakeIgnore = [ "E501" ]; } ''
    import email
    import email.policy
    import fcntl
    import imaplib
    import os
    import subprocess
    import threading


    def notify(headers):
        # the policy decodes the headers
        msg = email.message_from_bytes(headers, policy=email.policy.default)
        sender = msg["From"].addresses[0]
        action = subprocess.run(
            [
                "${lib.getExe' pkgs.libnotify "notify-send"}",
                "--app-name=aerc",
                "--hint=string:desktop-entry:aerc",
                "--action=default=Open",
                sender.display_name or sender.addr_spec,
                # notify-send expands backslash escapes in the body
                msg.get("Subject", "").replace("\\", "\\\\"),
            ],
            capture_output=True,
            text=True,
        ).stdout.strip()
        if action == "default":
            # the login shell, for the session's PATH and EDITOR
            subprocess.run(["${config.home.sessionVariables.TERMCMD}", "+new-window", "-e", "bash", "-lc", "aerc"])


    # holds the uid after the last message shown; the lock is for overlapping runs
    with open(os.environ["XDG_RUNTIME_DIR"] + "/mail-notify", "a+") as state:
        fcntl.flock(state, fcntl.LOCK_EX)
        state.seek(0)
        with imaplib.IMAP4_SSL("${host}") as imap:
            imap.login("${email}", open("${config.lib.secrets.kagimail.path}").read().strip())
            imap.select("Inbox", readonly=True)
            uidnext = int(imap.response("UIDNEXT")[1][0])
            # nothing to show on the first run of a session
            shown = int(state.read() or uidnext)
            data = imap.uid("FETCH", f"{shown}:{uidnext - 1}", "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT)])")[1] if shown < uidnext else []
        state.truncate(0)
        state.write(str(uidnext))
    # a message is an (envelope, headers) tuple
    for part in data:
        if isinstance(part, tuple):
            threading.Thread(target=notify, args=(part[1],)).start()
  '';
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
      # no debounce: the script already shows each message once
      extraArgs = [ "-wait 0" ];
      # goimapnotify also runs it on connecting, which starts the count of
      # shown messages, or catches up after a lost connection; detached, since
      # noctalia keeps a notification with an action open in its history, and
      # goimapnotify waits for the output, which goes to the journal instead
      onNotify = "${lib.getExe' pkgs.systemd "systemd-cat"} -t mail-notify ${lib.getExe notify} &";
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
