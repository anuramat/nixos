# Zotero, headless

`env -u DISPLAY -u WAYLAND_DISPLAY MOZ_HEADLESS=1 zotero -profile DIR/profile -datadir DIR/data
-ZoteroDebugText >log 2>&1 &` (Zotero 10). It takes ~30 s to settle and ~300 MB.

- The `zotero` launcher doesn't `exec`: `$!` and `timeout` only kill the script, so kill
  `zotero-bin` (`pgrep -f "zotero-bin.*DIR/profile"`), or it stays behind.
- The sync account is in the real profile (`~/.zotero`, not bound), so sync can't be tested.
- The sandbox shares the host's network: port 23119 belongs to the user's own Zotero when it
  runs.
- The sources are in `lib/app/omni.ja` (a zip) of the store path: flags in
  `chrome/content/zotero/xpcom/commandLineHandler.js`, the database in `xpcom/db.js`.
