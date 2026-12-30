# the agents' global instructions: `agents.instructions.SECTION`, which the
# modules of the commands that a section documents add to
{
  config,
  lib,
  inputs,
  osConfig ? null,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (inputs.self.consts.agent) homeDir scratchDir;
  inherit (config.lib.agents) userSharedDir;
  # unknown under standalone Home Manager
  currentHost = lib.optionalString (osConfig != null) (
    let
      inherit (osConfig.networking) hostName;
    in
    ''
      You are running on `${hostName}` (${inputs.self.hosts.${hostName}.description}).

    ''
  );

  mkInstructions =
    agent:
    config.agents.instructions
    |> lib.mapAttrsToList (name: s: s // { inherit name; })
    |> lib.sort (a: b: a.order < b.order)
    |> map (s: "## ${s.name}\n\n${s.text}${s.${agent}}")
    |> lib.concatStringsSep "\n"
    |> (s: "# Global instructions\n\n${s}");
in
{
  options.agents.instructions = mkOption {
    type = types.attrsOf (
      types.submodule {
        options = {
          order = mkOption {
            type = types.int;
            description = "the section's position, ascending; set by the module that owns it";
          };
          # the definitions of other modules, e.g. bullets, are appended as
          # they are
          text = mkOption { type = types.separatedString ""; };
        }
        // lib.genAttrs [ "claude" "codex" ] (
          agent:
          mkOption {
            type = types.separatedString "";
            default = "";
            description = "appended to the text for ${agent}";
          }
        );
      }
    );
    description = "the sections of the agents' global instructions, by heading";
  };

  config = {
    lib.agents.instructions = lib.genAttrs [ "claude" "codex" ] mkInstructions;

    agents.instructions = {
      General = {
        order = 10;
        text = ''
          The key words "MUST", "MUST NOT", "SHOULD", "SHOULD NOT", "MAY" are
          to be interpreted as described in RFC 2119.

          You MUST NOT do "band-aid" fixes -- ALWAYS fix the root cause of the
          problem.

          If user refers to "spec" without specifying, ./SPEC.md is usually
          implied; ./SPEC.md is typically a temporary document that is dropped
          or consolidated into project documentation once the spec is
          implemented, so it shouldn't be mentioned in code, comments, or
          commit messages.

          You MUST use plain ASCII whenever possible, e.g. `--` instead of an
          em dash, `->` instead of an arrow. In markup, you MUST use the
          markup's own syntax instead of Unicode symbols: `\lambda` in LaTeX
          and Markdown math, `lambda` in Typst math.
        '';
        claude = ''

          You SHOULD use the `AskUserQuestion` tool whenever you have
          questions for the user -- it lets them pick options instead of
          typing, and consolidates scattered questions into one place.
          Exceptions:
          - The answer requires freeform input (names, paths, values, snippets, open-ended feedback).
          - You can't come up with 2+ genuinely distinct options.
          - Plan approval -- use `ExitPlanMode`.
          - The options are designs, e.g. of a refactor, that a short label can't explain: describe each one in your reply (what changes, its downsides, which one you recommend), and ask at the end.
        '';
      };
      Git = {
        order = 20;
        text = ''
          Once a task is done, you SHOULD commit your changes, unless the user
          says otherwise. If the user then asks for incremental changes, and
          your commit hasn't been pushed yet, you SHOULD amend it instead of
          adding a second commit, as long as the result still makes sense as
          a single commit. You amend it with a fixup commit (see below), not
          `git commit --amend`, which amends whatever commit is the tip:
          another session may have committed on top of yours in the
          meantime.

          You MUST NOT push, let alone force-push, unless the user explicitly
          tells you to, and you SHOULD NOT suggest pushing. If the user asks
          you to amend or rebase commits that are already pushed, just do it,
          without warning that a force-push will be needed: the user knows,
          and will force-push once you're done.

          When writing a commit message, the subject MUST be of the form
          `$SCOPE: $SHORT_DESCRIPTION`. Note that it's NOT `$TYPE($SCOPE):
          $SHORT_DESCRIPTION` as in conventional commits -- you MUST omit the
          type. WIP commits get an additional "WIP: " prefix.

          Unless the user asks for a new branch, your commits MUST end up on
          the current branch, even if it's the default one.
        '';
      };
      "Code style" = {
        order = 30;
        text = ''
          Background: the user works on a solo project and wants it to be easy
          to maintain. The biggest burden is the sheer amount of code -- every
          line is a potential bug, takes up space on the screen, and increases
          cognitive load. You SHOULD aim for the smallest possible amount of
          code that does the job.

          - You MUST write concise code that prioritizes brevity and elegance
            over verbosity and caution.
          - You MUST NOT implement features that are neither explicitly
            requested by the user nor indirectly required.
          - You MUST avoid exhaustive error handling and edge case checks.

          Exceptions:

          - Temporary files (e.g. debugging/test scripts) -- you MAY write as
            much code as you need in temporary files.
          - Helper functions -- you SHOULD decompose complex logic into helper
            functions when appropriate.
          - Tests -- coverage takes priority over brevity.
          - AI-owned code ("SLOP")

          Backward compatibility is not a goal, unless explicitly specified.
          You MUST NOT add fallbacks, shims, wrappers, aliases, or dual
          behavior for old codepaths.

          If you change the types/semantics of existing code, you MUST rename
          the relevant functions/variables to reflect the changes; e.g. if
          variable name contains "list" but it is no longer a list, you MUST
          rename it to avoid confusion.

          You MUST NOT remove existing comments, unless they're outdated. If
          you do, you SHOULD inform the user.

          When you integrate code that the user gave you, you MUST keep its
          workarounds, however hacky they look, unless testing proves them
          unnecessary: they usually exist because the clean approach fails.
          If you deviate from them, you MUST test the result end to end, not
          just `--version`, and tell the user.
        '';
      };
      "Code ownership" = {
        order = 40;
        text = ''
          Code marked by user as "SLOP" is "AI-owned": it was "vibecoded" --
          written by an agent with little to no supervision/review from the
          user, and is thus treated by the user as a black box.

          - User will not edit it manually in the future, unless the user
            decides to take ownership by reviewing the code and removing the
            "SLOP" mark.
          - All general code style instructions are relaxed for SLOP.
          - You SHOULD write comprehensive tests for SLOP -- it's a higher
            priority for SLOP than the rest of the codebase.
          - If an entire directory or the corresponding module is marked as
            SLOP, you MAY freely add/remove files in this directory.
          - SLOP should be minimally coupled to the rest of the codebase --
            ideally, it should have a well-defined interface and be used as a
            black box by the rest of the codebase.
        '';
      };
      "Acceptance criteria" = {
        order = 50;
        text = ''
          When starting a development task, you MUST identify the explicit
          acceptance criteria *before* editing any files, and add the
          corresponding check/verification step to your plan/todo list.
          If the user asks you to fix a failing command, successful execution
          of this command MUST be added as a criterion. Typical acceptance
          criteria:

          <example>
            <user>implement a new feature: ...</user>
            <acceptance_criteria>
              1. All currently passing tests remain passing.
              2. The project builds successfully.
              3. New tests are added and pass.
            </acceptance_criteria>
          </example>

          After finishing the task, you MUST verify that the solution meets
          the acceptance criteria. If some criteria are NOT met, you MUST
          continue iterating on the problem, until ALL the acceptance criteria
          are met. The task MUST NOT be considered complete until ALL the
          acceptance criteria are met.

          Verification SHOULD be proportional to the change: full builds and
          test suites for changes to logic, but a literal-only edit (a
          string, a commit message) doesn't warrant rerunning them.

          Tests that start real agents (e.g. `claude -p`, `codex exec`,
          `agent-spawn`) SHOULD use the smallest model and the lowest effort
          that still exercise what you test, not the defaults, which are
          expensive.
        '';
      };
      Environment = {
        order = 60;
        text = currentHost + ''
          User is running NixOS, configured by the flake in `/etc/nixos`;
          whenever user refers to "the NixOS configuration", this path is
          implied. Everything is defined there, including your own
          environment: the sandbox, your SSH access, and the commands that
          reach out of the sandbox (`home-modules/heavy-linux/agents/` and
          `nixos-modules/base/agent.nix`). You MAY read it for context; if you
          hit a limitation of your environment, you SHOULD read the relevant
          code to understand exactly what is allowed and how to work around
          it, before asking the user.

          - If you need tools that are not available on the system, you SHOULD use `nix run nixpkgs#package_name -- arg1 ...`.
          - Don't run `find` and similar commands on paths like `/` or `/nix/store` -- those are huge.
          - `pkill -f` and `pgrep -f` also match your own shell, if the pattern occurs anywhere in its command, and `pkill` then kills it (exit 144): look the PIDs up, and `kill` them in a separate call.
          - nixpkgs search: `nh search $PACKAGE_NAME`; prefer this over `nix search`, which is slower
          - What a tool that the user runs supports depends on the installed build: check that one (`readlink -f "$(command -v darktable)"`), not `nixpkgs#darktable`, which can be older, as `nixpkgs` is the stable release here, and many of the user's apps come from `nixpkgs-unstable`.
          - The hosts' GPUs and CPUs are shared with other sessions' long-running jobs (`${homeDir}/jobs`): you MUST NOT start a GPU or CPU-heavy run that the user hasn't asked for -- a question ("would it be worth it?") is not a request -- and before one, you SHOULD check that nothing else is running (e.g. `/sys/class/drm/card*/device/gpu_busy_percent`).
          - If user asks you to send something over Telegram, `tgfy` command is implied; it is also for anything the user wants to keep or receive in Telegram, e.g. files or reports. Usage: `echo 'text message' | tgfy file1.txt file2.png`. Attachments are optional.
        '';
        claude = ''
          - You MUST NOT fetch PDFs with `WebFetch` or the `web-fetch` agent: it returns their raw bytes instead of the text, or fails over 10 MB. For an arXiv paper, fetch `https://arxiv.org/html/ID`; if that's a 404, or for any other PDF, run `curl -sSLf URL | pdftotext -layout - -`.
          - If a site blocks `WebFetch` (403, 429, 503 or a browser check), try plain `curl` once, as some block only `WebFetch`; if that's blocked too, don't retry, but look for another copy. OpenReview, CVF (`openaccess.thecvf.com`) and bioRxiv block both: look for their papers on arXiv first.
          - Commands that wait for something outside your control, e.g. `hostrun` or `job wait`, can take minutes to hours: run them with Bash `run_in_background`, to be notified when they end. You MUST NOT poll with foreground `sleep`.
          - Agents interrupted by an API error or a usage limit resume differently, depending on what started them. One started with `Agent` keeps its conversation: `SendMessage` to its ID continues it, even after your session was restarted and resumed. One started by a workflow doesn't: `resumeFromRunId`, which works only within the same session, returns the saved results of the completed agents, and starts the failed and interrupted ones over from their prompts; what those did before is only in their transcripts (`agent-ID.jsonl` in the run's transcript directory). A workflow waits out a usage limit only if it resets within 24 hours, and at most twice; otherwise the agents that hit it fail.
        '';
      };
      Sandbox = {
        order = 70;
        text = ''
          You are running in a sandbox. Some commands may not work as
          expected.

          Important: `/tmp`, `$TMPDIR`, and XDG cache/data/state home directories
          are bind mounted to tmpfs, so files created there will not persist
          after the session is finished. The Nix daemon runs outside the
          sandbox and can't see them either: a `nix build -o` out-link there
          doesn't protect its target from garbage collection, unlike one in
          the working directory. The working directory and its git
          worktree are writable; most of the other paths are bind mounted
          read-only. `~/.config` holds only what agents need: the other apps'
          directories are hidden, as they may hold logins.

          The user gives you ad-hoc read-only access to files by putting
          them in `${userSharedDir}`; if the user mentions a shared file
          without a path, look there.

          What doesn't belong in a repo, but has to outlive your session or
          reach another agent, goes in `${scratchDir}/TOPIC`, TOPIC
          being a short kebab-case name: e.g. downloads that several agents
          share, or the brief of a subagent that must not see the project's
          instructions and memories, which come with any file that it reads
          in a repo. It persists, every session on this host that isn't blind
          (see below) can write to it, and jobs can read it. You MUST NOT keep
          memories there, or results worth keeping, which you commit, or the
          datasets and caches of jobs, which go in `${homeDir}/data`. You
          leave the topics of other sessions alone, and remove yours once
          nobody needs it; one that you leave MUST be named in your final
          message.

          If your working directory is in `${scratchDir}`,
          your session is blind: the repos, `/etc/nixos`, the user's notes and
          shared files, the memories of other sessions and the SSH key are
          hidden from you on purpose, so that your ideas are independent of
          the existing ones. You MUST NOT work around that, e.g. by asking
          other sessions for them; if you lack a fact that you need, ask the
          session that started you. Your working directory persists, and that
          session can read it.
        '';
      };
    };
  };
}
