# Zotero prefs, in a user.js linked into every profile; a profile created after
# a switch gets it on the next one
{
  config,
  lib,
  pkgs,
  ...
}:
let
  profiles = "${config.home.homeDirectory}/.zotero/zotero";
  # each profile's directory, by profiles.ini
  forProfiles = body: ''
    while read -r profile; do
      ${body}
    done < <(sed -n 's/^Path=//p' ${profiles}/profiles.ini 2>/dev/null)
  '';
  mkUserJs =
    prefs:
    pkgs.writeText "user.js" (
      lib.concatMapAttrsStringSep "\n" (
        k: v: "user_pref(${builtins.toJSON k}, ${builtins.toJSON v});"
      ) prefs
    );
  prefs = {
    # agents share the host's network, and the HTTP server (the browser
    # plugin's, which can save items) listens on localhost
    "extensions.zotero.httpServer.enabled" = false;
    # attachments are synced by syncthing
    "extensions.zotero.sync.storage.enabled" = false;
    "extensions.zotero.sync.storage.groups.enabled" = false;
  };
  userJs = mkUserJs prefs;
  # for saving with the browser plugin: only this instance sees the other
  # user.js, so the next plain `zotero` has the server off again
  zotero-with-server = pkgs.writeShellApplication {
    name = "zotero-with-server";
    runtimeInputs = with pkgs; [
      bubblewrap
      zotero
    ];
    text = ''
      exec bwrap --dev-bind / / --ro-bind ${
        mkUserJs (prefs // { "extensions.zotero.httpServer.enabled" = true; })
      } ${userJs} zotero "$@"
    '';
  };
  # prefs.js also holds state under keys with a shipped default
  state = lib.concatStringsSep "|" [
    "dataDir"
    "export[.]lastTranslator"
    "firstRun"
    "pane[.]persist"
    "purge[.]"
    "reader[.]lastSidebarTab"
    "sync[.]server[.]username"
    "useDataDir"
  ];
in
{
  home.packages = [ zotero-with-server ];
  navi.cheats.tools = ''
    # start Zotero with its HTTP server on, to save papers with the browser plugin
    zotero-with-server
  '';
  home.activation.zotero = lib.hm.dag.entryAfter [ "writeBoundary" ] (
    forProfiles ''run ln -sf ${userJs} ${profiles}/"$profile"/user.js''
  );
  # Zotero's own prefs with a shipped default, i.e. the preferences
  drift.scripts.zotero = forProfiles ''
    ${lib.getExe pkgs.gawk} -F'"' -v state=${lib.escapeShellArg "^extensions[.]zotero[.](${state})"} '
      FILENAME == ARGV[1] { pinned[$2]; next }
      FILENAME == ARGV[2] { shipped[$2]; next }
      /^user_pref/ && $2 ~ /^extensions\.zotero\./ && $2 in shipped && !($2 in pinned) && $2 !~ state
    ' ${userJs} <(${lib.getExe pkgs.unzip} -p ${pkgs.zotero}/lib/app/omni.ja defaults/preferences/zotero.js) ${profiles}/"$profile"/prefs.js
  '';
}
