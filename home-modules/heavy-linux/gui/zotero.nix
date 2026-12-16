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
  userJs = pkgs.writeText "user.js" (
    lib.concatMapAttrsStringSep "\n" (k: v: "user_pref(${builtins.toJSON k}, ${builtins.toJSON v});") {
      # agents share the host's network, and the HTTP server (the browser
      # plugin's, which can save items) listens on localhost
      "extensions.zotero.httpServer.enabled" = false;
      # attachments are synced by syncthing
      "extensions.zotero.sync.storage.enabled" = false;
      "extensions.zotero.sync.storage.groups.enabled" = false;
    }
  );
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
