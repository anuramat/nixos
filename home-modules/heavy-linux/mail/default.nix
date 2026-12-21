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
  # every host follows the inbox, and only the fleet's active host shows the
  # new mail (overlays/fleet), so it's shown once, where the user is, and not
  # at all while they're away from every host: the phone has its own client
  notify = pkgs.writers.writePython3Bin "mail-notify" {
    flakeIgnore = [ "E501" ];
    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [
        pkgs.fleet
        pkgs.libnotify
        config.programs.ghostty.package
      ])
    ];
  } (builtins.readFile ./notify.py);
  pick = pkgs.writers.writePython3Bin "mail-pick" {
    flakeIgnore = [ "E501" ];
    makeWrapperArgs = [
      "--prefix"
      "PATH"
      ":"
      (lib.makeBinPath [ pkgs.fzf ])
    ];
  } (builtins.readFile ./pick.py);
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
      onNotify = "${lib.getExe' pkgs.systemd "systemd-cat"} -t mail-notify ${lib.getExe notify} ${host} ${email} ${config.lib.secrets.kagimail.path} kagi &";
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
    # the first seven are aerc bugs, the eighth works around a kagi one; each
    # patch says what is wrong, for sending it upstream or reporting it
    # upstream takes a folder's messages from a single query, which the server
    # caps (kagi: 5000 results), cutting the newest off a bigger folder
    # upstream starts from the cache without asking the server what changed
    # since, and kagi doesn't push its state on connecting, so cache-state
    # showed the folders as they were at the end of the last run
    # upstream leaves a mailbox created on the server out of the cached list,
    # so the next start doesn't list it
    # upstream looks for a failed Email/queryChanges under the method's name,
    # where the response is named "error", so the folder is never flushed
    # upstream keeps a cache that the server can no longer tell the changes
    # to, which is then never updated again
    # upstream asks for every message missing from the cache in one
    # Email/get, which the server refuses past its maxObjectsInGet (kagi: 500)
    # upstream shares the cache without cache-state, a bare map, between the
    # worker and the listener for changes, with no lock
    # upstream trusts the server's changes to a folder's messages, which kagi
    # only reports among those first 5000, so new mail never showed up
    # the ninth is a feature: upstream leaves searches and filters to the
    # server, which matches whole words in any case, where aerc-search(1)
    # promises substrings in smart case
    # the tenth fetches the headers that those searches need when a folder is
    # listed, so that the first search doesn't wait for them
    package = pkgs.aerc.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        ./aerc-jmap-query-paging.patch
        ./aerc-jmap-refresh-on-start.patch
        ./aerc-jmap-cache-created-mailbox.patch
        ./aerc-jmap-query-changes-error.patch
        ./aerc-jmap-purge-stale-cache.patch
        ./aerc-jmap-get-batches.patch
        ./aerc-jmap-cache-lock.patch
        ./aerc-jmap-listing-total.patch
        ./aerc-jmap-local-search.patch
        ./aerc-jmap-eager-headers.patch
      ];
    });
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

  # the stock ones, which a file of our own replaces, plus a fuzzy finder for
  # the messages of the folder
  xdg.configFile."aerc/binds.conf" = {
    # aerc installs the stock ones itself when it finds none
    force = true;
    source =
      pkgs.runCommand "aerc-binds.conf"
        {
          find = "f = :menu -c '${lib.getExe pick} https://${host}/.well-known/jmap ${email} ${config.lib.secrets.kagimail.path} \"{{.Folder}}\"' :search -H<Enter>";
        }
        ''
          sed "/^\[messages\]$/a $find" ${config.programs.aerc.package}/share/aerc/binds.conf > $out
        '';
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
