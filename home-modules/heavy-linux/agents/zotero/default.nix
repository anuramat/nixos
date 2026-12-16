# read-only access to the Zotero library for agents: the data dir is bound
# into the sandbox, and `zotero-db`, referenced by the zotero skill, queries it
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  inherit (inputs.self.consts.agent) sharedDir;
  dir = "${config.home.homeDirectory}/Zotero";
  zotero-db = pkgs.writeShellApplication {
    name = "zotero-db";
    runtimeInputs = [ pkgs.sqlite ];
    text = ''
      # Zotero holds an exclusive lock while it runs, and keeps its latest
      # writes in the WAL, if it has made one: query a copy
      shopt -s extglob
      tmp=$(mktemp -d)
      trap 'rm -r "$tmp"' EXIT
      cp ${dir}/zotero.sqlite?(-wal) "$tmp"
      db=$tmp/zotero.sqlite
      q() { sqlite3 -tabs "$db" "$1"; }
      usage() {
        echo 'usage: zotero-db tree | zotero-db ls PATH | zotero-db sql [QUERY...]' >&2
        exit 2
      }
      # collections outside the trash, as (id, path); the trash keeps them in
      # `collections`, and may leave a trashed collection's subcollections
      # unmarked
      tree="with recursive tree(id, path) as (
        select collectionID, collectionName from collections
        where parentCollectionID is null
          and collectionID not in (select collectionID from deletedCollections)
        union all
        select c.collectionID, tree.path || ' / ' || c.collectionName
        from collections c join tree on c.parentCollectionID = tree.id
        where c.collectionID not in (select collectionID from deletedCollections)
      )"
      case ''${1-} in
      tree)
        q "$tree select path from tree order by path"
        ;;
      ls)
        (($# == 2)) || usage
        c=''${2//\'/\'\'}
        q "$tree select tree.path, v.value,
          '${dir}/storage/' || ai.key || '/' || substr(a.path, 9)
        from tree
        join collectionItems ci on ci.collectionID = tree.id
        join itemData d on d.itemID = ci.itemID
        join fields f on f.fieldID = d.fieldID and f.fieldName = 'title'
        join itemDataValues v on v.valueID = d.valueID
        left join itemAttachments a on ci.itemID in (a.itemID, a.parentItemID)
          and a.contentType = 'application/pdf' and a.path like 'storage:%'
          and a.itemID not in (select itemID from deletedItems)
        left join items ai on ai.itemID = a.itemID
        where (tree.path = '$c' or substr(tree.path, 1, length('$c / ')) = '$c / ')
          and ci.itemID not in (select itemID from deletedItems)
        order by tree.path, v.value"
        ;;
      sql)
        shift
        sqlite3 -header -tabs "$db" "$@"
        ;;
      *) usage ;;
      esac
    '';
  };
in
{
  agents.sandbox.roDirs = [ dir ];

  # the sandbox shares the host's network, and Zotero's HTTP server (the
  # browser plugin's, which can save items) listens on localhost: keep it off
  # in every profile; a profile created after the switch gets it on the next
  home.activation.zoteroNoServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    profiles=${config.home.homeDirectory}/.zotero/zotero
    for profile in $(sed -n 's/^Path=//p' "$profiles/profiles.ini" 2>/dev/null); do
      run ln -sf ${pkgs.writeText "user.js" ''user_pref("extensions.zotero.httpServer.enabled", false);''} "$profiles/$profile/user.js"
    done
  '';

  agents.skills.zotero = {
    description = "read the user's Zotero library (collections, items and PDFs) and add items to it in bulk; use when the user mentions Zotero, their papers or their library";
    commands = [ zotero-db ];
    files."add.js" = ./add.js;
    text = ''
      The Zotero data directory `~/Zotero` is bound read-only: PDFs are in
      `~/Zotero/storage/KEY/`, everything else is in `~/Zotero/zotero.sqlite`.
      The database is per host (only `storage/` is synced between hosts),
      and is only as current as Zotero's last sync on this host.

      `zotero-db` reads it, leaving out the trash, with tab-separated
      output:

      - `zotero-db tree` prints the path of every collection, e.g.
        `papers / diffusion`, with ` / ` between the levels
      - `zotero-db ls PATH` prints `PATH, title, PDF` for every item in
        the collection with that path and in its subcollections, one line
        per stored PDF; the PDF is an absolute path, empty if the item has
        none
      - `zotero-db sql [QUERY...]` runs SQL, from stdin without a QUERY,
        for anything else

      ## SQL

      You MUST NOT open the database directly: Zotero holds an exclusive
      lock on it while it runs, and keeps its latest writes in
      `zotero.sqlite-wal`, so `zotero-db` queries a copy of both.

      - `collections(collectionID, parentCollectionID, collectionName)`:
        the tree, with NULL parents at the root;
        `collectionItems(collectionID, itemID)`: membership
      - `items(itemID, key)`; fields are `itemData(itemID, fieldID,
        valueID)` joined with `fields(fieldID, fieldName)` (`title`, `DOI`,
        `date`, ...) and `itemDataValues(valueID, value)`
      - `itemAttachments(itemID, parentItemID, contentType, path)`: a
        stored file has `path = 'storage:NAME'` and lives at
        `~/Zotero/storage/KEY/NAME`, where KEY is the attachment's own
        `items.key`, not the parent's

      Trashed collections and items stay in `collections`,
      `collectionItems` and `items`: the trash only adds their IDs to
      `deletedCollections(collectionID)` and `deletedItems(itemID)`. Unless
      the user asks about the trash, you MUST exclude them yourself: skip
      items listed in `deletedItems`, and collections listed in
      `deletedCollections` together with all their subcollections, whether
      or not those are listed too; `zotero-db` itself (`cat` it) does this
      with a recursive query.

      ## Adding items

      You can't write to the library: the data directory is read-only, and
      Zotero's HTTP server, which could, is turned off; if
      `localhost:23119` answers anyway, you MUST NOT use it. To add items
      in bulk, fill
      in a copy of `add.js` from this skill's directory and give it to the
      user, who selects the target collection in Zotero and pastes the
      script into Tools -> Developer -> Run JavaScript. It looks
      identifiers up the way "Add Item by Identifier" does, which is close
      to saving each paper through the browser plugin:

      - an arXiv ID gets the latest PDF and a snapshot of the abstract
        page; if arXiv records a published DOI, the item becomes a journal
        article
      - a DOI gets a local PDF, or else an open-access PDF if Zotero finds
        one
      - identifiers that failed are returned at the end; there is no
        duplicate check, so a rerun MUST list only those

      Before filling in the lists:

      - leave out what the library already has. The database on this host
        can be stale, while `storage/` is synced: files there that are
        newer than `select max(dateModified) from items` belong to items
        added on another host, so match titles against the
        `AUTHOR - YEAR - TITLE.pdf` names there too
      - check every identifier against its source (arXiv API, Crossref): a
        wrong one silently adds a different paper

      Local PDFs MUST be readable by the user on the host where they run
      the script: a path in their own files, or a directory you create
      under `${sharedDir}` on that host over ssh (see the `jobs`
      skill).

      The script calls Zotero internals, last checked against Zotero
      10.0.10. After a major upgrade, you MUST check that
      `addItemsFromIdentifier` in `chrome/content/zotero/lookup.js` still
      makes the same calls; the file is in `lib/app/omni.ja`, a zip, in
      the store path of the `zotero` command.
    '';
  };
}
