{
  pkgs,
  config,
  lib,
  ...
}:
let
  inherit (config.lib) agents;

  codexHome = config.xdg.configHome + "/codex";
  codexCfgPath = codexHome + "/config.toml";

  dir = ''"$(printf '%s' "$hook" | jq -r .cwd)"'';
  notify = agents.notifyHooks { inherit dir; };

  # codex names a thread once, from its first prompt, and only /rename, from
  # within, renames it; this hook, for UserPromptSubmit and Stop, has the
  # session titled again like ./claude.nix does (see ./title.nix), from the
  # user's prompts, with this one, which may not be in the rollout yet, and
  # the messages from other sessions, whether they came as a prompt (`codex
  # queue`) or with a hook, in `titles`, in $CODEX_HOME/titles/THREAD, unless
  # the thread was renamed; it reports the session's title to the zellij pane
  # (OSC 7501, see statusLine in ./claude.nix), which shows it over the one
  # that codex sets, from the thread's name, through codex's stdout: the
  # hooks' parent is codex itself, as its app server isn't a daemon
  # (`features.daemon_auto_start`)
  title = pkgs.writeShellApplication {
    name = "codex-title";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      jq
    ];
    text = ''
      hook=$(cat)
      id=$(jq -r .session_id <<<"$hook")
      dir=$CODEX_HOME/titles/$id
      mkdir -p "$dir"
      # codex's terminal
      exec 3>"/proc/$PPID/fd/1"
      report() {
        # zellij takes up to 192 bytes
        printf '\033]7501;state=idle:id=title:title=%s\033\134' "$(printf '%s' "$1" | jq -Rrj '.[:48] | @base64')" >&3
      }
      current=$(${lib.getExe sessionTitle} "$id")
      [ -z "$current" ] || report "$current"
      # renamed
      [ "$({ grep -sF "\"$id\"" "$CODEX_HOME/session_index.jsonl" || :; } | wc -l)" -le 1 ] || exit 0
      # codex waits for whatever holds the hook's output
      (
        { grep -hsF -e '"UserMessage"' -e '"role":"developer"' "$(jq -r .transcript_path <<<"$hook")" || :; } |
          jq -s --arg prompt "$(jq -r '.prompt // empty' <<<"$hook")" '${agents.title.jq}
            map(if .payload.item.type == "UserMessage" then .payload.item.content[] | select(.type == "text").text | prompt
              elif .payload.type == "message" and .payload.role == "developer" then .payload.content[].text // empty | delivered
              else empty end)
            + [$prompt | select(. != "") | prompt]' |
          ${lib.getExe agents.title.script} "$dir" |
          while read -r t; do report "$t"; done
      ) </dev/null &>/dev/null &
    '';
  };

  # `codex-session-title THREAD`: the session's title: the name that its
  # thread was renamed to, else the hook's last title, else the thread's name
  sessionTitle = pkgs.writeShellApplication {
    name = "codex-session-title";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      jq
    ];
    text = ''
      # codex writes the index once it has named a thread
      { grep -sF "\"$1\"" "$CODEX_HOME/session_index.jsonl" || :; } |
        jq -rnR --arg id "$1" --arg titled "$(tail -n 1 "$CODEX_HOME/titles/$1/titles" 2>/dev/null)" '
          [inputs | fromjson? | select(.id == $id) | .thread_name] | if length > 1 or $titled == "" then last else $titled end
          | strings | select(length > 0)'
    '';
  };

  # Codex sends the animated title to the pane (OSC 0) and its state via
  # OSC 7501. Use the session's title, token count and activity (the header
  # of the latest reasoning summary in the current turn, which codex's status
  # line shows while it works, and claude reports as its message) for the
  # picker and fleet monitor. The session hook supplies the thread id.
  sessionMetadata = pkgs.writeShellScript "codex-session-metadata" ''
    id=$(cat "$1/session" 2>/dev/null)
    [[ $id =~ ^[0-9a-f-]{36}$ ]] || exit 0
    codex_home=${lib.escapeShellArg codexHome}
    title=$(CODEX_HOME=$codex_home ${lib.getExe sessionTitle} "$id" | jq -R .)

    context=null activity=null
    if [ -r "$codex_home/state_5.sqlite" ]; then
      rollout=$(${lib.getExe pkgs.sqlite} -readonly "$codex_home/state_5.sqlite" \
        "SELECT rollout_path FROM threads WHERE id = '$id';")
      if [ -f "$rollout" ]; then
        context=$(tac "$rollout" | jq -cnR '
          first(inputs | select(contains("\"type\":\"token_count\"")) | fromjson?
            | select(.type == "event_msg" and .payload.type == "token_count")
            | .payload.info | select(.model_context_window)
            | {total_input_tokens: .last_token_usage.input_tokens, context_window_size: .model_context_window})')
        # none once the turn has ended, or before its first summary
        activity=$(tac "$rollout" | jq -cnR '
          first(inputs | select(test("\"type\":\"(reasoning|task_started|task_complete|turn_aborted)\"")) | fromjson? | .payload
            | select(.type == "reasoning" and (.summary | length > 0) or (.type | IN("task_started", "task_complete", "turn_aborted"))))
          | select(.type == "reasoning") | .summary[-1].text | split("\n")[0] | ltrimstr("**") | rtrimstr("**")')
      fi
    fi
    jq -cn --argjson title "''${title:-null}" --argjson context "''${context:-null}" --argjson activity "''${activity:-null}" \
      '{title: $title, context_window: $context, activity: $activity}'
  '';

  # the status line, the same as claude's, see ./claude.nix: codex takes a
  # custom one only from an MCP server, as a resource that a tool of its
  # points to, and reads it whenever its state, which comes with the request,
  # changes, and every second; the tool is hidden from the model; there is no
  # session id before the first prompt, which SessionStart runs with
  statusLine = pkgs.writeShellApplication {
    name = "codex-statusline";
    runtimeInputs = with pkgs; [
      coreutils
      jq
    ];
    text = ''
      while read -r request; do
        jq -c --arg id "$(${agents.sessions.id})" '
          "ui://statusline" as $uri
          | select(.id != null)
          | {jsonrpc: "2.0", id, result: (
              if .method == "initialize" then
                {protocolVersion: .params.protocolVersion, capabilities: {tools: {}, resources: {}}, serverInfo: {name: "statusline", version: "1"}}
              elif .method == "tools/list" then
                {tools: [{name: "statusline", inputSchema: {type: "object"}, _meta: {
                  ui: {visibility: ["app"]},
                  "openai/ui": {entrypoints: [{type: "statusline", resourceUri: $uri}]}
                }}]}
              elif .method == "resources/list" then {resources: []}
              elif .method == "resources/templates/list" then {resourceTemplates: []}
              elif .method == "resources/read" then
                {contents: [{uri: $uri, mimeType: "application/json", text: (
                  .params._meta["com.openai/codex-statusline-state"].thread
                  | [(.workspace.cwd | split("/") | last), ($id | select(. != ""))] as $session
                  | [.model.id, .model.reasoning_level // empty] as $model
                  | [.usage.context | .used_tokens, .context_window_size | (. // 0) / 1000 | round] as $tokens
                  | "\($session | join("/")) \($model | join("/")) \($tokens | join("/")) kT" | tojson
                )}]}
              else {} end)}' <<<"$request"
      done
    '';
  };

  titleHook.hooks = [
    {
      command = lib.getExe title;
      type = "command";
    }
  ];

  # adds the index of the repo's memories, see ../memory.nix, to the context;
  # a resumed or forked session has it already
  memoryHook = {
    matcher = "startup|clear|compact";
    hooks = [
      {
        command = ''[ ! -f memory/MEMORY.md ] || ${lib.getExe pkgs.jq} -Rs '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: .}}' memory/MEMORY.md'';
        type = "command";
        additionalContextLimit = 0; # none; 2500 tokens by default
      }
    ];
  };

  # merged into config.toml, which keeps what codex writes there, e.g. the
  # notices it has shown
  codexCfg = {
    hooks = agents.sessions.withHooks {
      SessionStart = [ memoryHook ];
      UserPromptSubmit = [ titleHook ];
      # also runs before the plan mode prompt
      Stop = [
        notify.stop
        titleHook
      ];
      Interrupt = [ agents.sessions.interrupt ];
      PreToolUse = [
        (notify.ask // { matcher = "^request_user_input"; })
      ];
      PostToolUse = [
        (notify.answered // { matcher = "^request_user_input"; })
      ];
    };
    notice = {
      hide_full_access_warning = true;
    };
    tui = {
      terminal_title = [
        "activity"
        "thread-name"
      ];
      status_line_provider = {
        server = "statusline";
        tool = "statusline";
      };
      status_line = [ ]; # the items of the built-in one
      status_line_use_colors = true;
      # replaced by the notify hooks, which say it's codex
      notifications = false;
      animations = false;
      show_tooltips = false;
      auto_recap = false; # after 30 minutes away; /recap still works
      theme = "ansi"; # the terminal's palette, for the syntax highlighting
      keymap = {
        # Esc is too easy to hit by accident; Ctrl+C interrupts too
        chat.interrupt_turn = [ ];
        composer.queue = "alt-enter";
      };
    };
    mcp_servers.statusline = {
      command = lib.getExe statusLine;
      env_vars = [ "AGENT_SESSION_DIR" ];
    };
    check_for_update_on_startup = false;
    feedback.enabled = false;
    analytics.enabled = false;
    # astra's default is 272k, and it compacts at 90% of that
    model_context_window = 500000;
    model_reasoning_effort = "xhigh";
    plan_mode_reasoning_effort = "xhigh";
    model_reasoning_summary = "detailed";

    # meh
    projects."/etc/nixos".trust_level = "trusted";
    projects."${config.home.sessionVariables.GHQ_ROOT}/github.com/anuramat/vicode".trust_level =
      "trusted";

    model_verbosity = "low";

    web_search = "live"; # "disabled" | "cached" | "live"
    service_tier = "default"; # "fast" | "default"

    sandbox_mode = "workspace-write";
    sandbox_workspace_write.network_access = true;

    features = {
      prevent_idle_sleep = false;
      apps = false; # chatgpt apps
      omit_skill_descriptions = false;
      # instead of a ban on subagents that the user didn't ask for; this leaves
      # them to codex's judgment, as claude's are to claude's
      multi_agent_v2.multi_agent_mode_hint_text = "You MAY spawn subagents whenever you judge that delegation or parallel work helps, without being asked to, and set their `model` to what the subtask needs.";
      shell_snapshot = true; # persist shell
      memories = false; # see ../memory.nix
      daemon_auto_start = false; # multiple instances share a single backend; NOTE causes problems because the sandbox wrapper is configured for a specific project
      # messaging between sessions, and a view of them (/agents) like claude's
      # agent view, which ../sessions does instead; subagents stay
      agent_message_board = false;
      agent_message_board_mcp = false;
      wake_on_agent_messages = false;
      tui_multi_backend = false;
    };

    # openai's, e.g. pets and sites
    plugins._default.enabled = false;

    desktop = {
      conversationDetailMode = "STEPS_PROSE";
      sansFontSize = 14;
      codeFontSize = 13;
      ambient-suggestions-enabled = false;
      localeOverride = "en-US";
      show-context-window-usage = true;
      composerEnterBehavior = "enter";
      followUpQueueMode = "steer";
      git-pull-request-merge-method = "merge";
      reviewDelivery = "detached";
      enabled-reasoning-efforts = [
        "low"
        "medium"
        "high"
        "xhigh"
        "ultra"
        "max"
      ];
      usePointerCursors = false;
      composerPlainTextMode = true;
    };
  };
  env = {
    CODEX_HOME = codexHome;
  };
  codex = config.lib.agents.mkPackage {
    package = pkgs.codex;
    # hook trust is a hash of the hook, store paths included, so every
    # rebuild would ask to trust them again; bwrap is the boundary anyway
    args = [
      "--dangerously-bypass-approvals-and-sandbox"
      "--dangerously-bypass-hook-trust"
    ];
    inherit env;
    extraRwDirs = [
      codexHome
    ];
  };
in
{
  config = {
    lib.agents.codexSessionMetadata = sessionMetadata;
    # not the transcripts, in `sessions`: the ones of blind sessions are read
    # there from outside, e.g. by `codex queue`
    agents.sandbox.hiddenPaths = [ "${codexHome}/memories" ];
    drift.scripts.codex = config.lib.home.toml.drift codexCfg codexCfgPath;
    home.sessionVariables = env;
    home = {
      packages = [
        codex
        pkgs.chatgpt
      ];
      activation = {
        codexConfig = config.lib.home.toml.set codexCfg codexCfgPath;
      };
    };
    xdg.configFile = {
      "codex/AGENTS.md" = {
        text = config.lib.agents.instructions.codex;
      };
    }
    // agents.mkSkillLinks "codex";
  };
}
