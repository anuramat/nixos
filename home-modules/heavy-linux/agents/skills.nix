{
  config,
  lib,
  inputs,
  ...
}:
let
  inherit (inputs.self.consts.agent) username sharedDir;
  agentHosts =
    inputs.self.hosts
    |> lib.filterAttrs (_: v: v.agent)
    |> lib.mapAttrsToList (n: v: "- `${n}` -- ${v.description}")
    |> lib.concatStringsSep "\n";
  decisionUrl = with inputs.self.consts.llama; "http://${host}:${toString decisionPort}";
  # skills run their commands by store path, so a skill can't refer to a
  # command that is missing from PATH
  standsFor = pkg: ''
    In this skill, `${pkg.meta.mainProgram}` stands for `${lib.getExe pkg}`:
    you MUST run it by that path.
  '';

  mkSkills =
    agent:
    let
      for = agents: lib.optionalString (lib.elem agent agents);
    in
    {
      explain-diff = {
        description = "explain a diff in a human-friendly way, so that the user can easily review it";
        text = ''
          Help me review this diff by providing a review guide:

          I will open it side by side with code, go through the review
          instructions top to bottom, and read mentioned files.

          Review instructions must be structured as a list of bullet points: each
          point must mention a few files and a short explanation of the changes.

          Order should be such that I can comfortably learn what changed in this
          diff, and incrementally build a mental model of the changes.


          After the bullet points, provide a concise summary of the changes.

          You must omit the changes to tests from the review guide. If there are
          files that only had tests changed/added/removed, you must list them in a
          separate list after the summary -- it should be a bullet point list of
          file names, with no explanations.
        '';
      };
      iterate-spec = {
        description = "refine feature specification/implementation plan/design document/SPEC.md/PLAN.md";
        text = ''
          Specification describes a feature that was not yet implemented. Your
          task is to review the specification and report to user. Do not edit the
          files.

          Identify and report:

          - ambiguities and contradictions in described feature behaviour
          - missing important edge cases
          - implicit contradictions with existing code behaviour or assumptions
          - behaviour that appears difficult to implement without major refactoring
          - inconsistent naming or terminology
          - anything else that is likely to cause problems in the future: bugs, maintainability issues, etc.

          Properties of a good spec:

          - internal consistency: spec should not contradict itself
          - consistency with existing code: spec should not make incorrect assumptions about existing behaviour
          - completeness of decription/deterministic result: there should be one obvious way to implement the spec
          - quality of the end result: resulting implementation should be maintainable and correct
        '';
      };
      rust = {
        description = "conventions for writing, testing and building Rust code; use whenever editing or creating a Rust project";
        files.template = inputs.self.templates.rust.path;
        text = ''
          ## code

          - in binary crates, instead of `pub(crate)`, you MUST use `pub`: nothing
            is exported from a binary, so the two are equivalent (`dead_code` still
            fires on unused `pub` items), and `(crate)` is just noise

          ## crates

          You SHOULD prefer these general-purpose crates over hand-written
          equivalents:

          - errors: `anyhow` for propagating errors with `.context()`; `thiserror`
            only for error enums that callers match on
          - derives: `derive_more` (`From`, `Display`, `Deref`, `Constructor`,
            ...), `derive-getters`, `smart-default` (`#[default = ...]` on fields),
            `strum` (enum <-> string, iteration over variants)
          - delegation and trait objects: `ambassador` (delegate trait impls to a
            field/variant), `dyn-clone` (`Clone` for `Box<dyn Trait>`), `typetag`
            (serde for trait objects), `inventory` (distributed static
            registration)
          - serde: `serde`, `serde_json`, `toml`, `serde_plain` (enum <-> plain
            string via serde), `schemars` (JSON schema from types)
          - async: `tokio`, `futures`, `tokio-stream`, `async-trait` (only for
            `dyn`-compatible async traits)
          - tests: `insta`, `similar-asserts` (see `## tests`)

          ## tests

          - you SHOULD try using snapshot tests using `insta` instead of manual assertions
            - if some parts of the snapshot are unstable (e.g. timestamps), use redactions
            - prefer `assert_yaml_snapshot!` over `assert_json_snapshot!`, unless you're specifically testing serialization to JSON
            - prefer inline snapshots over snapshot files
          - if snapshots are a bad fit, instead of the built-in `assert_eq!()` macro you MUST
            use `similar_asserts::assert_eq!()`; when possible, you MUST compare the
            entire struct at once, instead of checking field by field
          - test-only files MUST start with an inner `#![cfg(test)]`; the `mod`
            declaration in the parent stays unconditional
          - a normal file MUST contain at most one `#[cfg(test)]` item: a `mod tests`
            block at the end of the file
            - exception: test-only enum variants and their match arms are gated in place

          ## lints

          - the baseline is strict: most clippy groups, including `pedantic` and
            `nursery`, are enabled (groups need `priority = -1` so that individual
            lints can override them); lints that don't fit the project are
            allowed individually in `Cargo.toml`
          - the baseline is in `template/Cargo.toml`
          - you MUST fix warnings instead of silencing them; if a lint is wrong
            for the whole project, you SHOULD propose allowing it in `Cargo.toml`
            instead of adding local `#[allow]`s

          ## build

          - when building/testing, you MUST use `cargo ...` directly; if it's not
            available, you MUST fall back to the project's dev shell: `nix
            develop -c cargo ...` for a flake, `nix-shell --run 'cargo ...'` for
            a `shell.nix`; a crate inside a bigger project may have a shell of
            its own (`nix develop FLAKE#NAME`), named in the project's
            instructions

          ## new projects

          When creating a new Rust project, you SHOULD start from `template/` in
          this skill's directory: copy it (the files are read-only, so `chmod -R
          u+w` the copy), rename the package in `Cargo.toml`, and run `cargo
          generate-lockfile`. It contains:

          - `flake.nix`: crane build with dependencies cached separately, fenix
            stable toolchain, dev shell with `cargo-insta`, treefmt (`nix fmt`)
            run as a pre-commit hook
          - `Cargo.toml` and `clippy.toml` with the lint baseline, plus the test
            dev-dependencies
        '';
      };
      web = {
        description = "conventions for building websites and web apps, and for demoing them to the user; use whenever implementing or changing something with a web interface";
        text = ''
          ## stack

          - pages are rendered on the server, one page per URL: you SHOULD NOT
            build an SPA, or use a client-side framework or client-side routing
          - the default stack is Rust (see the `rust` skill): `axum` + `tokio`,
            `tower-http`, and `maud` for HTML, instead of template files
          - there is no frontend build step: no npm, bundler, TypeScript or CSS
            preprocessor; CSS and JS are written by hand and served as they are
          - third-party assets are pinned with Nix, e.g. npm tarballs as flake
            inputs, and served from the site's own origin; pages MUST NOT load
            anything from a third party: no CDNs, web fonts or analytics
          - you SHOULD use a library only for what is genuinely hard, e.g. a
            lightbox; anything smaller is a few lines of vanilla code

          ## urls and navigation

          - URLs are lowercase, with no extensions and no trailing slash: a path
            with one redirects (308) to the path without it
          - status codes say what happened: an error page is never a 200, and
            every 404 gets the same page, added by one middleware
          - the path mirrors the breadcrumbs, which are the navigation: a link
            to every ancestor of the page, then the page itself
          - titles are the site's name, the first crumb and the last one

          ## html, css and js

          - native elements and behaviour come first: real links (so that "save
            link as" and middle click work), real forms, and attributes such as
            `loading="lazy"`, `autofocus`, `required` and `download`, instead of
            scripted equivalents
          - you SHOULD prefer CSS over JS
          - JS is vanilla ES modules on native APIs (`fetch`, dynamic `import()`
            for heavy code), with no helper libraries
          - for the look of the pages, see the `ui-design` skill

          ## docs and tests

          - the site's behaviour (routes, auth, caching, redirects) is listed in
            the agent-oriented documentation checked into the repo, e.g. a
            "Behaviour" section of `AGENTS.md`: every item has a test, and you
            MUST update the list together with the code
          - the Nix build runs the tests, so a failing test blocks the deploy

          ## demos

          After implementing something with a web interface, you SHOULD
          start a demo for the user to try, unless that takes a lot of
          extra work. A demo MUST listen on port ${toString inputs.self.consts.demoPort}: the firewall
          opens it for this purpose, and only to the tailnet, so the demo
          has to be reachable on the host's Tailscale address, not just on
          localhost. If a demo needs a password, it MUST be `password`.
        '';
      };
      ui-design = {
        description = "visual design conventions for user interfaces (labels, fonts, colours); use whenever creating or restyling a web page or any other interface";
        text = ''
          - text-first and minimal: terse lowercase labels (`login`, `zip`,
            `wrong`) in the system's monospace font; no cards, shadows,
            gradients, icons or emoji
          - colours follow the system's light or dark theme (on the web,
            `prefers-color-scheme`), from a small grey palette plus one accent
          - the platform's defaults are used wherever they are good enough,
            e.g. on the web, the browser's own styles and system colours such
            as `LinkText`
        '';
      };
      hostrun = {
        description = "run a command outside the sandbox, as the user or as root, on this or another host, after the user approves it; use when a command can't work in the sandbox, e.g. it needs the user's SSH keys or user services, or writes outside the bound paths";
        text =
          standsFor config.lib.agents.hostrun
          + ''

            If a command can't work in the sandbox (e.g. it needs the user's SSH
            keys or user services, or writes outside the bound paths), you MAY
            ask the user to approve running it outside the sandbox with `hostrun
            -d DESC [-r] -c CMD`, where CMD is a single argument, run with `bash
            -c`, or `hostrun -d DESC -f FILE`, which runs FILE's content the same
            way; FILE is read inside the sandbox, so it can be in your
            scratchpad, or `/dev/stdin` with a heredoc. DESC is a short one-line
            description of what the command does, e.g. `list the files in X's
            wine prefix`: the user's notification shows only DESC, and the review
            shows it next to the command. hostrun blocks until the user answers,
            then runs the command as the user on this host, in the current
            directory, or, with `-h HOST`, over ssh as the user on HOST, in the
            user's home there (unlike your own `ssh HOST`, which logs in as
            `agent`); with `-r`, as root, through sudo, which the user
            authenticates in the review, so don't use `sudo` in CMD itself.
            stdout, stderr and the exit status are passed through, stdin is
            `/dev/null`, and exit status 77 means the user denied it. Paths that
            only exist in the sandbox, such as anything under `/tmp`, don't exist
            outside it.
          ''
          + (for [ "claude" ] ''
            Approval can take minutes: run `hostrun` with Bash `run_in_background`.
          '')
          + ''

            The user reviews every `hostrun` command (with `-f`, the file's
            content) before approving it, and sees nothing else, so you MUST NOT
            make it run files you wrote (e.g. `hostrun -c 'bash x.sh'`), and you
            SHOULD write it for readability: e.g. use `-h HOST` instead of `ssh
            HOST` in the command, and organize long commands as `-f` scripts with
            comments and descriptive names instead of huge one-liners or layers
            of quoting.
          '';
      };
      jobs = {
        description = "SSH access to the user's machines, and long-running jobs on them; read before using ssh, and before running anything that takes longer than ~10 minutes or should outlive your session";
        text =
          standsFor config.lib.agents.job
          + ''

            You have SSH access to the following machines as the unprivileged `${username}` user:

            ${agentHosts}

            Its home directory persists across sessions. Anything you start over
            ssh is killed when the ssh command returns.

            Anything that should outlive your session, or runs longer than ~10
            minutes, MUST be run as a job:

            - `job run HOST:NAME -d DESC [-e WHEN] -- CMD...` runs CMD as
              `${username}` on HOST, in `D=${sharedDir}/jobs/NAME/work` on HOST;
              output goes to `D/../log`, next to job's own files. NAME is
              `[a-z0-9-]+` and can't be reused.
            - DESC and the ETA are shown to the user next to the job. DESC is
              required: about 40 characters, what is run on what, e.g.
              `smoke test of A on B` or `full training run of C with D`.
            - `-e WHEN` sets the ETA, in `date -d` syntax: `'90 min'`, `'2 hours'`,
              `'1 hour 30 min'`. You SHOULD always set it, estimated from a smoke
              test's throughput times the total work, or a previous run's duration.
            - `job eta HOST:NAME WHEN` updates the ETA; like `-e`, WHEN is the time
              left from now, not the total duration since the job started. When
              the job's progress shows that the estimate is off by more than ~20%,
              you SHOULD update it.
            - `job wait [-f] HOST:NAME` blocks until the job ends and prints
              `job NAME: RESULT`. Exit 0 = success, 1 = failed or cancelled,
              2 = no such job, 3 = lost (e.g. reboot), 4 = ssh failed (retry).
              `-f` also streams new log lines.
            - `job stop HOST:NAME` cancels it.
            - `D/../owner` names the session that ran the job, as
              `HOST:PROJECT:ID`: one on this host can be asked about a job that
              is in your way, with `agent-send --project=PROJECT ID`.

            `${username}` can't read the user's home, so you MUST stage everything the
            job needs in D first. The sandbox can read `${sharedDir}` but
            not write it: write to D only through ssh, using `HOST:` paths even
            for this host (`$HOSTNAME`). Example, from the root of a flake repo:

            ```sh
            H=$HOSTNAME # or another host from the list above
            D=${sharedDir}/jobs/NAME/work
            # just the flake files, so that nix doesn't copy the repo into the store
            rsync -t --mkpath flake.nix flake.lock "$H:$D/flake/"
            git ls-files -z -co --exclude-standard |
              rsync -rlpt --from0 --files-from=- --mkpath ./ "$H:$D/src/"
            job run "$H:NAME" -d 'full training run of C with D' -e '2 hours' -- \
              sh -c "cd src && nix develop path:$D/flake -c python train.py"
            ```

            - If the flake reads other repo files (e.g. `src = ./.`), copy those to `D/flake` too.
            - Big data (datasets, caches) SHOULD live in `${sharedDir}/data/PROJECT` on the host, symlinked into D: `ssh $H ln -s ${sharedDir}/data/PROJECT/cache $D/src/cache`.
            - Results: read D directly on this host; on another host, use `ssh $H tail $D/../log` or `rsync -rlpt "$H:$D/src/out/" out/`.
            - Record `HOST:NAME` wherever the run is documented, so a later session can re-attach with `job wait`.
          ''
          + (for [ "claude" ] ''
            - Right after launching, run `job wait HOST:NAME` with Bash `run_in_background` -- you get notified when it ends. For progress, run `job wait -f HOST:NAME | grep --line-buffered -E 'PATTERN|^job '` in the Monitor tool, filtered to lines you'd act on, e.g. errors and progress (to update the ETA). You MUST NOT poll with foreground `sleep`.
          '');
      };
      uc3 = {
        description = "bwUniCluster 3.0 (`uc3`), a Slurm cluster; running commands on it, moving files, and waiting for jobs; read before using it";
        text =
          standsFor config.lib.agents.uc3wait
          + ''

            `ssh uc3 COMMAND` runs COMMAND on a login node of bwUniCluster 3.0,
            under the user's account, and exits with its status. COMMAND is
            parsed by the shell there, so quote it to control what expands
            where: `ssh uc3 'echo $HOME'` expands on the cluster. stdin and
            stdout are passed through byte for byte. Every command is logged,
            and so is the session that it comes from.

            - There is no interactive shell: a command is required, and it gets
              no terminal. For a script, `ssh uc3 'bash -s' <script.sh`.
            - A command is cut off after an hour, and only 8 run at once, for
              all sessions together (`busy`, status 75: try again later). Anything long
              MUST be a batch job (`sbatch`), not a command that you wait on.
            - `sinfo` isn't allowed on this cluster; `sinfo_t_idle` prints the
              idle nodes per partition.
            - Files: `rsync -a DIR/ uc3:PATH/` and `ssh uc3 'cat FILE' >FILE`
              work, at about 1 MB/s. For anything big, use `uc3cp`, which
              bypasses that route with croc (~40 MB/s) and verifies what it
              copied: `uc3cp uc3:PATH DIR` downloads a file or a directory,
              and `uc3cp PATH uc3:DIR` uploads one. The path on the cluster is
              absolute or relative to the home there; the source has no
              trailing slash, and lands inside DIR under its own name. It
              brings its own croc to the cluster, so there's none to install
              there.

            A call that fails says why on stderr:

            - `uc3: ERROR: cluster unreachable` (status 255): the hub can't
              log in, usually because its VPN is down. It keeps trying by
              itself, so try again in a few minutes.
            - `uc3: ERROR: ... logins disabled ...` (255): the cluster refused
              the hub's login, and only the user can turn logins back on. You
              MUST stop using uc3 and tell the user.
            - 255 with nothing but ssh's own message: the connection broke,
              to the hub or from the hub to the cluster (its VPN session ends
              once a day). The command may have run all the same, so check
              what it did before you repeat it.
            - 124: the command was cut off after its hour.

            The cluster forbids polling its scheduler: you MUST NOT run
            `squeue`, `sacct`, `scontrol` or the like in a loop, and never more
            often than every 30 seconds. To wait for jobs:

            - `uc3wait JOBID...` returns once none of the jobs is in the queue
              any more, and prints `JOBID|STATE|EXITCODE` for each; exit 0 means
              that all of them completed. It asks the hub that every session
              goes through, which follows the queue anyway, so it costs the
              cluster nothing.
            - The user sees the queue too, with your session next to the jobs
              that you submitted.
          ''
          + (for [ "claude" ] ''
            - Right after submitting, run `uc3wait JOBID...` with Bash `run_in_background` -- you get notified when the jobs are done. You MUST NOT poll with foreground `sleep`.
          '');
      };
      profiling = {
        description = "sandbox limits on debuggers, tracers and profilers; read before attaching to a process (py-spy, gdb, strace) or recording call graphs with perf";
        text = ''
          A process can only trace its own descendants (`kernel.yama.ptrace_scope=1`,
          in and outside the sandbox), so attaching to a running process
          (`py-spy dump --pid`, `gdb -p`, `strace -p`) fails: start it under
          the tool instead, e.g. `py-spy record -- python ...`.

          Kernel callchains need `kernel.perf_event_paranoid` <= 1 (it's 2,
          in and outside the sandbox), so `perf record -g` and
          `--call-graph dwarf` fail: add `--user-callchains`.
        '';
      };
      sandbox-gui-testing = {
        description = "run, drive and screenshot GUI and terminal apps headless in the sandbox (xvfb, nested niri, zellij, tmux); read before testing an interactive app, e.g. nvim, darktable, zellij keybinds, agent hooks, aerc or Zotero";
        files.apps = ./sandbox-gui-testing;
        text = ''
          The sandbox has no display, and can't reach the user's compositor,
          zellij or tmux, but nested ones work:

          - GUI apps: `nix shell nixpkgs#xvfb-run nixpkgs#xdotool
            nixpkgs#imagemagick -c xvfb-run -a -s "-screen 0 WxHx24" SCRIPT`,
            with `unset WAYLAND_DISPLAY; GDK_BACKEND=x11
            LIBGL_ALWAYS_SOFTWARE=1`; screenshot with `import -window root
            shot.png`, then read the PNG. There is no window manager:
            `xdotool windowfocus` a window before sending keys.
          - Run `xvfb-run -a` jobs one at a time: parallel ones can land on
            the same display, and every screenshot then shows the same window.
          - Terminal apps: `tmux -L NAME new-session -d -x 200 -y 50 CMD`,
            `tmux -L NAME send-keys`, `tmux -L NAME capture-pane -p` (`-e` for
            colours). Unset `TMUX` and `ZELLIJ*` in the app's environment
            first: the user's `FZF_DEFAULT_OPTS` and some plugins change
            behaviour inside them.
          - Never `pkill -f` a pattern that your own shell's command line
            contains: it kills the shell.

          Notes per app, in `apps/` in this skill's directory, read the one
          you need:

          - `nvim.md`: screenshots of nvim and image previews (kitty,
            ghostty), the nixvim build to test
          - `darktable.md`: benchmarks and behaviour under X11, and GDK
            Wayland bugs under a nested niri, with gdb
          - `zellij.md`: keybinds and plugins in a nested zellij
          - `agent-tuis.md`: hook and settings changes in the real claude and
            codex TUIs
          - `aerc.md`: aerc against a local Stalwart JMAP server
          - `zotero.md`: headless Zotero with a throwaway profile
        '';
      };
      zotero = {
        description = "read the user's Zotero library (collections, items and PDFs) and add items to it in bulk; use when the user mentions Zotero, their papers or their library";
        files."add.js" = ./zotero-add.js;
        text = standsFor config.lib.agents.zotero + ''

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

          You can't write to the library: the data directory is read-only and
          Zotero isn't reachable from the sandbox. To add items in bulk, fill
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
          under `/home/agent/shared` on that host over ssh (see the `jobs`
          skill).

          The script calls Zotero internals, last checked against Zotero
          10.0.10. After a major upgrade, you MUST check that
          `addItemsFromIdentifier` in `chrome/content/zotero/lookup.js` still
          makes the same calls; the file is in `lib/app/omni.ja`, a zip, in
          the store path of the `zotero` command.
        '';
      };
      decision-model = {
        description = "the user's decision model, which answers yes/no, multiple-choice and scale questions about text and images with probabilities; it's much cheaper than reading the text or image yourself, but much dumber, so use it for simple judgments made many times or unattended, e.g. watching a GUI app until a download finishes or a game is ready, classifying chat messages in a bot, screening commands for danger, or triaging logs; read before using it";
        text = ''
          The decision model doesn't generate text: given a state (text, JSON
          and images) and questions about it, it returns the probability of
          each answer. It's one of Base Labs' decision models, served by qev at
          `${decisionUrl}/v1/systemone`, reachable from the sandbox and from
          every host; `GET ${decisionUrl}/v1/models` names the one that is
          served (`decision` in `nixos-configurations/anuramat-bgm5/llama.nix`).

          For a single yes/no question about text, `decide QUESTION... < STATE`
          prints the probability of yes, where `decide` is
          `${lib.getExe config.lib.agents.decide}`.

          ## requests

          `POST /v1/systemone` with a JSON body:

          ```json
          {
            "state": "text, or any JSON value, which the model sees as indented JSON",
            "images": ["data:image/jpeg;base64,...", "https://..."],
            "questions": {
              "retry": {"type": "noul", "instructions": "Should the job be retried unchanged?"},
              "cause": {
                "type": "choice",
                "instructions": "What is the most likely cause?",
                "criteria": {"memory": "not enough RAM", "bug": "a bug in the code", "hardware": "a hardware fault"}
              },
              "severity": {"type": "score", "instructions": "How severe is this?", "criteria": ["harmless", "minor", "major", "critical"]}
            }
          }
          ```

          Each question's answer is in `.answers.NAME`:

          - `noul` (yes/no): `{"noul": P(yes)}`; an optional
            `"criteria": {"true": ..., "false": ...}` describes what each answer
            means.
          - `choice` (one of up to 255 options): `{"choice": BEST,
            "probabilities": {OPTION: P, ...}, "confidence": C}`, where C is the
            top probability rescaled from uniform (0) to certain (1).
          - `score` (a scale of up to 10 levels): `{"score": S, "probabilities":
            {"0": P, ...}, "legend": {"0": LEVEL, ...}, "confidence": C}`, where
            S is the expected level index, from 0.

          ## images

          Top-level `images` (data URLs or URLs) go before the state. To place
          images inside the state, pass `"media": [{"type": "image", "data":
          DATA_URL}, ...]` (or `"url"` instead of `"data"`), and write
          `<image:N>` where each belongs, numbered from 1 in order of appearance
          (see `nixos-configurations/anuramat-bgm5/decision-bot.py`).

          Images over 4096 tokens of 32x32 px (about 4.2 MP) are refused, and a
          whole request must fit in 16384 tokens: shrink images first, e.g.
          `magick IN -resize '4000000@>' OUT.jpg`. A base64 image is too long
          for a command-line argument, so pipe it:

          ```sh
          base64 -w0 shot.jpg |
            jq -Rs '{state: "a screenshot of the screen", images: ["data:image/jpeg;base64," + .],
              questions: {q: {type: "noul", instructions: "Is the game ready to run?"}}}' |
            curl -sSf --json @- ${decisionUrl}/v1/systemone | jq .answers.q.noul
          ```

          ## usage

          - Requests are served one at a time, and the model is shared with
            hostrun's reviews, the agents' Stop hooks and the user's bots: a
            text request takes about a second, one with a 2-4 MP image about
            8 s. You SHOULD ask all the questions about a state in one request,
            since the state is only processed once, and you MUST NOT flood it
            with parallel requests.
          - The questions and criteria are all the model knows about the task:
            make the instructions self-contained, say what counts as each answer,
            keep the options mutually exclusive, and add an `unknown` option when
            the state may not be enough to decide (see
            `home-modules/heavy-linux/agents/hostrun/questions.json`).
          - Before relying on a threshold, check it against labeled cases; e.g.
            `home-modules/heavy-linux/agents/hostrun/eval/eval.py` evaluates
            hostrun's questions.

          ## watching a GUI app

          To wait for something that only shows in a GUI, e.g. a download
          finishing or a game becoming ready to run, poll screenshots of it and
          notify the user once the model says yes. The screenshots need the
          user's niri session (`NIRI_SOCKET` for `niri msg`, `WAYLAND_DISPLAY`
          for `grim`), so write the script and ask the user to start it from a
          terminal there. For example, for a game in the Windows VM, shown by
          looking glass:

          ```sh
          #!/usr/bin/env bash
          # every 15 s, asks the decision model whether the game in the looking
          # glass window is ready to run; once it says yes, sends the screenshot
          # over tgfy and exits
          q='Is the game ready to run?'
          id=$(niri msg -j windows | jq '.[] | select(.app_id == "looking-glass-client") | .id')
          d=$(mktemp -d)
          trap 'rm -r "$d"' EXIT
          while :; do
          	rm -f "$d/shot.png"
          	niri msg action screenshot-window --id "$id" --path "$d/shot.png"
          	# niri writes the file after the command returns
          	until [ -s "$d/shot.png" ]; do sleep 0.2; done
          	magick "$d/shot.png" -resize '4000000@>' "$d/shot.jpg"
          	p=$(base64 -w0 "$d/shot.jpg" |
          		jq -Rs --arg q "$q" '{state: "a screenshot of a window", images: ["data:image/jpeg;base64," + .],
          			questions: {q: {type: "noul", instructions: $q}}}' |
          		curl -sSf --json @- ${decisionUrl}/v1/systemone | jq .answers.q.noul)
          	echo "$(date +%T) P(yes) = $p"
          	jq -en "$p > 0.5" >/dev/null && break
          	sleep 15
          done
          echo "$q yes, P = $p" | tgfy "$d/shot.jpg"
          ```

          - `niri msg windows` lists the windows' app IDs and titles; the ID
            changes when the app restarts.
          - `screenshot-window` works while the session is locked
            (`overlays/niri/niri-screenshot-window-when-locked.patch`), and a
            hidden window, e.g. on another workspace or behind the lock screen,
            still gets a frame callback every second, so it keeps redrawing.
          - For the whole screen, use `grim - | magick - -resize '4000000@>'
            "$d/shot.jpg"` instead; while the session is locked, grim captures
            the lock screen, so the model never says yes.
          - Each check takes about 8 s on top of the sleep. Before leaving it
            running, check the question on screenshots of both states, e.g.
            downloading and ready.
        '';
      };
    };
in
{
  lib.agents.skills = lib.genAttrs [ "claude" "codex" ] mkSkills;
}
