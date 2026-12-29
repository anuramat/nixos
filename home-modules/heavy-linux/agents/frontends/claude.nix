{
  lib,
  config,
  inputs,
  pkgs,
  ...
}:
let
  inherit (config.lib) agents;

  cfgDir = config.xdg.configHome + "/claude";

  # the status line's input, saved on every refresh; the sandbox's own /tmp,
  # so it's gone with the session
  statusLineFile = "/tmp/claude-statusline.json";

  # the session's title, which every reader takes from `title`, next to its
  # transcript; zellij shows it in the pane's frame too, from a report with
  # the id `title` (OSC 7501, see overlays/zellij-status-title.patch), which
  # it drops once claude exits; set by the status line, which claude runs
  # again as soon as the session's title changes, and every few seconds: a
  # title that claude has and that isn't one of the `title` hook's was set
  # with /rename, and stays, until `/rename auto`, else the hook's last one;
  # claude's own title lags a prompt behind, see `title`
  statusLine = {
    type = "command";
    refreshInterval = 2;
    command =
      let
        script = ''
          input=$(cat)
          printf '%s' "$input" >${statusLineFile}.tmp && mv ${statusLineFile}.tmp ${statusLineFile}

          transcript=$(jq -r .transcript_path <<<"$input")
          dir=''${transcript%.jsonl}
          # the status line's session_name falls back to claude's own title
          title=$(tac "$transcript" 2>/dev/null | grep -m1 '^{"type":"custom-title"' | jq -r .customTitle)
          if [ "$title" = auto ] || grep -qsxF -- "$title" "$dir/titles"; then title=; fi
          [ -n "$title" ] || title=$(tail -n 1 "$dir/titles" 2>/dev/null)
          if [ -n "$title" ]; then
            [ "$title" = "$(cat "$dir/title" 2>/dev/null)" ] || { mkdir -p "$dir" && printf '%s\n' "$title" >"$dir/title"; }
            # zellij takes up to 192 bytes
            printf '\033]7501;state=idle:id=title:title=%s\033\\' "$(printf '%s' "$title" | jq -Rrj '.[:48] | @base64')" >/proc/$PPID/fd/1
          else
            # e.g. `/rename auto` before the hook's first title: a stale
            # /rename title would keep the hook from making one
            rm -f "$dir/title"
          fi

          # PROJECT/ID, the session's, see ../sessions; tokens in the context
          # window, out of its size
          echo "$input" | jq -r --arg id "$(${agents.sessions.id})" '"\(.workspace.project_dir | split("/") | last)/\($id) \([(.model.id | ltrimstr("claude-")), .effort.level // empty] | join("/")) \(.context_window | "\(.total_input_tokens / 1000 | round)/\(.context_window_size / 1000 | round) kT")"'
        '';
      in
      pkgs.writeShellScript "statusline.sh" script;
    padding = 0;
  };

  # the directory claude started in
  dir = ''"$CLAUDE_PROJECT_DIR"'';

  # the session's title, see statusLine
  notify = agents.notifyHooks "claude" {
    inherit dir;
    name = ''
      transcript=$(printf '%s' "$hook" | jq -r .transcript_path)
      cat "''${transcript%.jsonl}/title" 2>/dev/null
    '';
  };

  # claude titles a session once, from its first prompt; this hook, for
  # UserPromptSubmit and Stop, has it titled again whenever it has got new
  # requests (see ./title.nix): the user's prompts, with this one, which may
  # not be in the transcript yet, the user's answers to its questions, and
  # the messages from other sessions, whether they woke it (a task
  # notification, queued if it was busy) or came with a hook, at the end of a
  # turn too; a prompt doesn't wait for that: its title is made in the
  # background, and appended to `titles`, in the session's directory next to
  # its transcript, which the status line takes it from; claude only takes a
  # title from a hook's output, so it gets the session's title with the next
  # prompt; after a /rename, which stays until `/rename auto`, /clear or
  # /branch, the session's title isn't one of `titles`, and the hook does
  # nothing: a session that these start has a title already, the one of the
  # session that /clear cleared, or the one that claude gives a fork, which
  # this hook, for SessionStart too, puts in `titles`
  title = pkgs.writeShellApplication {
    name = "claude-title";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      jq
    ];
    text = ''
      # `claude -p` runs its prompt through the hooks too
      [ "''${CLAUDE_CODE_ENTRYPOINT-}" = cli ] || exit 0
      hook=$(cat)
      event=$(jq -r .hook_event_name <<<"$hook")
      transcript=$(jq -r .transcript_path <<<"$hook")
      dir=''${transcript%.jsonl}
      titles=$dir/titles
      mkdir -p "$dir"
      if [ "$event" = SessionStart ]; then
        # the hook's input has the session's title only if it was set
        current=$(jq -r '.session_title // empty' <<<"$hook")
        [ -z "$current" ] || printf '%s\n' "$current" >"$titles"
        exit
      fi
      if [ -s "$dir/title" ]; then
        grep -qxFf "$dir/title" "$titles" || exit 0
        [ "$event" != UserPromptSubmit ] ||
          jq -R '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", sessionTitle: .}}' "$dir/title"
      fi
      # claude waits for whatever holds the hook's output
      (
        { grep -hsF -e '"origin":{"kind":"' -e '"hook_additional_context"' -e '"hook_blocking_error"' \
          -e '"toolUseResult":{"questions"' "$transcript" || :; } |
          jq -s --arg prompt "$(jq -r '.prompt // empty' <<<"$hook")" '${agents.title.jq}
            map(if .attachment.type == "hook_additional_context" then .attachment.content[] | delivered
              # the reason that a Stop hook gave to go on
              elif .attachment.type == "hook_blocking_error" then .attachment.blockingError.blockingError | strings | delivered
              # the answers to AskUserQuestion, with the questions
              elif .toolUseResult.answers then .toolUseResult as $r | $r.answers | to_entries[]
                | [.key, "Answer: \(.value)", ($r.annotations[.key].notes | strings | "Note: \(.)")] | join("\n")
              # a prompt, or one queued while claude was busy
              elif (.origin // .attachment.origin).kind | IN("human", "task-notification")
              then .message.content // .attachment.prompt | strings | prompt
              else empty end)
            + [$prompt | select(. != "") | prompt]' |
          ${lib.getExe agents.title.script} "$dir"
      ) </dev/null &>/dev/null &
    '';
  };

  titleHook.hooks = [
    {
      command = lib.getExe title;
      type = "command";
    }
  ];

  hooks = agents.sessions.withHooks {
    SessionStart = [
      agents.sessions.waiter
      (titleHook // { matcher = "clear|fork"; })
    ];
    UserPromptSubmit = [
      agents.sessions.waiter
      titleHook
    ];
    Stop = [
      notify.stop
      titleHook
    ];
    PreToolUse = [
      (
        notify.ask ''if .tool_name == "ExitPlanMode" then "plan ready" else .tool_input.questions[0].question end''
        // {
          matcher = "AskUserQuestion|ExitPlanMode";
        }
      )
    ];
    # bypass mode still prompts for critical-path rm/rmdir, then auto-denies
    PermissionRequest = [
      {
        hooks = [
          {
            command = # bash
              ''jq 'select(.permission_mode == "bypassPermissions") | {hookSpecificOutput: {hookEventName: "PermissionRequest", decision: {behavior: "allow"}}}' '';
            type = "command";
          }
        ];
        matcher = "Bash";
      }
    ];
  };

  permissions = {
    allow = [ ];
    deny = [
      # `agent-worktree` and `agent-land` instead
      "EnterWorktree"
      "ExitWorktree"
      # finds no session outside its own sandbox; `agent-sessions` instead
      "ListAgents"
      # for the `code-review` skill, which is off
      "ReportFindings"
    ];
  };

  claude = pkgs.writeShellApplication {
    name = "claude";
    text = ''
      # `-m X` and `-e X` are short for `--model X` and `--effort X`; only
      # leading ones, as subcommands have short flags of their own
      flags=()
      while :; do
        case ''${1-} in
          -m) flags+=(--model "$2") ;;
          -e) flags+=(--effort "$2") ;;
          *) break ;;
        esac
        shift 2
      done
      # the index of the repo's memories, see ../memory.nix, read just once,
      # so even after /clear it's the one from the launch; not from a
      # SessionStart hook, whose output claude cuts at 10000 characters
      [ ! -f memory/MEMORY.md ] || flags+=(--append-system-prompt-file memory/MEMORY.md)
      # /model and /effort save their picks to settings.json; the flags
      # outrank it, so every new session starts from these
      exec ${lib.getExe pkgs.claude-code} --dangerously-skip-permissions \
        --model opus --effort xhigh "''${flags[@]}" "$@"
    '';
  };

  # `claude-teleport HOST [SID]`: copy a session of $PWD to the same path on
  # HOST, to be picked up there with `claude -r`; fzf picker if SID is omitted
  teleport = pkgs.writeShellApplication {
    name = "claude-teleport";
    runtimeInputs = with pkgs; [
      fzf
      jq
      rsync
      openssh
    ];
    text = ''
      host=$1
      dir=${cfgDir}/projects/''${PWD//[^[:alnum:]]/-}
      # the session's title, see statusLine, or else its first prompt
      prompt='map(select(.type == "user" and (.message.content | type) == "string").message.content)
        | first // "" | gsub("\\s+"; " ")'
      export dir preview='select((.type == "user" or .type == "assistant") and (.isSidechain | not))
        | .type + ": " + (.message.content | if type == "string" then . else map(.text // empty) | join("\n") end)
        | select(endswith(": ") | not)'

      pick() {
        # shellcheck disable=SC2016 # the preview is expanded by fzf's shell
        find "$dir" -maxdepth 1 -name '*.jsonl' -printf '%T@ %f\n' | sort -rn | while read -r _ f; do
          printf '%s\t%s\t%s\n' "''${f%.jsonl}" "$(date -r "$dir/$f" '+%F %R')" \
            "$(cat "$dir/''${f%.jsonl}/title" 2>/dev/null || jq -rs "$prompt" "$dir/$f")"
        done |
          fzf --delimiter='\t' --with-nth=2.. \
            --preview='jq -r "$preview" "$dir"/{1}.jsonl | tail -n 100' --preview-window=wrap,follow |
          cut -f1
      }

      sid=''${2:-$(pick)}
      src=("$dir/$sid.jsonl")
      [[ -d $dir/$sid ]] && src+=("$dir/$sid")
      rsync -a --mkpath "''${src[@]}" "$host:$dir/"
      # HOST may be an ssh alias
      to=$(ssh -G "$host" | sed -n 's/^hostname //p')
      # shellcheck disable=SC2029 # $dir is the same on both hosts
      jq -cs --arg from "$HOSTNAME" --arg to "$to" --arg uuid "$(cat /proc/sys/kernel/random/uuid)" '
        map(select(.uuid and (.isSidechain | not))) | last
        | {parentUuid: .uuid, isSidechain, type: "user", uuid: $uuid, timestamp: (now | todate),
          userType, entrypoint, cwd, sessionId, version, gitBranch,
          message: {role: "user", content: "[automated note from claude-teleport] This session was moved from \($from) to \($to); files outside the project (e.g. the scratchpad) and background processes from before the move are gone."}}
      ' "$dir/$sid.jsonl" | ssh "$host" "cat >> '$dir/$sid.jsonl'"
      echo "teleported $sid to $host:$PWD"
    '';
  };

  settingsPath = "${cfgDir}/settings.json";
  settings = {
    showThinkingSummaries = true;
    tui = "fullscreen";
    viewMode = "focus";
    verbose = false; # with focus off; overrides the one in .claude.json
    theme = "dark-ansi"; # the terminal's palette
    timeFormat = "24-hour";
    prefersReducedMotion = true; # a still spinner
    spinnerTipsEnabled = false;
    awaySummaryEnabled = false; # the recap after 3 minutes away; /recap still works
    feedbackSurveyRate = 0;
    outputStyle = "Concise";
    workflowSizeGuideline = "unrestricted";
    enabledPlugins = {
      "rust-analyzer-lsp@claude-plugins-official" = false;
      "pyright-lsp@claude-plugins-official" = false;
      "cc-plugin-verbs@builtin" = false; # just "Working" in the spinner
    };
    attribution = {
      commit = "";
      pr = "";
    };
    switchModelsOnFlag = false;
    preferredNotifChannel = "notifications_disabled"; # replaced by the notify hooks
    remoteControlAtStartup = false;
    showClearContextOnPlanAccept = true;
    disableAutoMode = "disable";
    disableAgentView = true;
    enableArtifact = false;
    disableClaudeAiConnectors = true;
    includeGitInstructions = false; # they contradict ours
    fileCheckpointingEnabled = false;
    autoMemoryEnabled = false; # see ../memory.nix
    cleanupPeriodDays = 3650; # of the transcripts; 30 by default
    # keyed by the name of a skill, not by its alias: /ship is `ship-local`;
    # a key turns off a skill of our own with that name too, hence `ui-design`
    skillOverrides = lib.genAttrs [
      "batch"
      "claude-api"
      "claude-approvals"
      "code-review"
      "dataviz"
      "debug"
      "deep-research"
      "design"
      "design-sync"
      "doctor"
      "fewer-permission-prompts"
      "init"
      "keybindings-help"
      "run"
      "run-skill-generator"
      "schedule"
      "security-review"
      "ship-local"
      "simplify"
      "steward"
      "verify"
    ] (_: "off");
    syncClaudeAiSkills = false;
    voice = {
      enabled = false;
      mode = "tap";
    };
    inherit
      hooks
      permissions
      statusLine
      ;
  };
in
{
  agents.sandbox.hiddenPaths = map (d: "${cfgDir}/${d}") [
    # memories and transcripts
    "projects"
    "plans"
    "agent-memory"
  ];
  drift.scripts.claude = config.lib.home.json.drift settings settingsPath;
  lib.agents.claudeStatusLine = statusLineFile;
  navi.cheats.tools = ''
    # move a claude session of this directory to a host
    claude-teleport <local_host>
  '';
  xdg.configFile = {
    "claude/CLAUDE.md".text = agents.instructions.claude;
    # Esc is too easy to hit by accident; Ctrl+C interrupts too
    "claude/keybindings.json".text = builtins.toJSON {
      bindings = [
        {
          context = "Chat";
          bindings.escape = null;
        }
      ];
    };
  }
  // agents.mkSkillLinks "claude";
  home = {
    sessionVariables = {
      CLAUDE_CONFIG_DIR = cfgDir;
    };
    packages =
      let
        mkWrapper =
          overrides:
          config.lib.agents.mkPackage (
            {
              agentDir = "claude";
              package = claude;
              # claude's registry of the running sessions is keyed by pid,
              # and every sandbox is a pid namespace of its own, where
              # claude is pid 2
              extraTmpDirs = [ "${cfgDir}/sessions" ];
              blindRwDirs = [ ''"${cfgDir}/projects/''${cwd//[^[:alnum:]]/-}"'' ];
            }
            // overrides
          );
        wrapperOverrides = {
          claude = {
            env = {
              # CLAUDE_CODE_AUTO_COMPACT_WINDOW = 400000;
              # CLAUDE_AUTOCOMPACT_PCT_OVERRIDE = 100;
            };
          };
          claude-oauth = {
            tokens = t: {
              CLAUDE_CODE_OAUTH_TOKEN = t.claudecode;
            };
          };
          claude-zai = {
            tokens = t: {
              ANTHROPIC_AUTH_TOKEN = t.zai;
            };
            env = {
              ANTHROPIC_BASE_URL = "https://api.z.ai/api/anthropic";
              API_TIMEOUT_MS = "3000000";
            };
          };
        };
      in
      lib.mapAttrsToList (
        wrapperName: overrides: mkWrapper (overrides // { inherit wrapperName; })
      ) wrapperOverrides
      ++ [
        pkgs.claude-desktop
        teleport
      ];
    activation = {
      claudeSettings = config.lib.home.json.set settings settingsPath;
      claudeState = config.lib.home.json.set {
        hasCompletedOnboarding = true;
      } "${cfgDir}/.claude.json";
      # with its subdirectories; a new one would ask first, and a spawned
      # session has nobody to answer
      claudeTrust = lib.hm.dag.entryAfter [ "claudeState" ] ''
        ${lib.getExe pkgs.jq} '.projects."${inputs.self.consts.agent.scratchDir}".hasTrustDialogAccepted = true' "${cfgDir}/.claude.json" |
          run ${lib.getExe' pkgs.moreutils "sponge"} "${cfgDir}/.claude.json"
      '';
    };
  };
}
